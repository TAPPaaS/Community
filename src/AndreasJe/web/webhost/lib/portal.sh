#!/usr/bin/env bash
#
# lib/portal.sh — the mothership's side of the site portal, run by
# `webhost-manager portal sync` (a user timer, every minute). The portal in the
# webhost container only writes requests; this validates them, creates and
# deletes sites through the manager, and gives the portal what it shows: its
# settings, the gate's key and the list of sites.
# Source from webhost-manager (needs its declaration helpers).
#
# shellcheck disable=SC2148

readonly PORTAL_GROUPS='["webhost","installer"]'
readonly PORTAL_ADMIN_GROUPS='["installer"]'
readonly PORTAL_SITE_LIMIT=10
readonly PORTAL_MAX_UPLOAD_MB=100

# portal_domain — the portal's public name: the webhost instance's proxyDomain.
portal_domain() {
    local cfg="${WEBHOST_CONFIG_DIR}/${INSTANCE}.json" d base
    d="$(jq -r '.proxyDomain // .config["network:proxy"].proxyDomain // empty' "${cfg}")"
    if [[ -z "${d}" ]]; then
        base="$(jq -r '.tappaas.domain // empty' "${WEBHOST_CONFIG_DIR}/configuration.json")"
        d="$(jq -r '.vmname' "${cfg}").${base}"
    fi
    printf '%s\n' "${d}"
}

# portal_gate_key — the gate's provider (client id, secret, application slug)
# from Authentik, found by the portal's external host, as the console does.
portal_gate_key() {
    local cred="${HOME}/.authentik-credentials.txt" url token host pk
    [[ -r "${cred}" ]] || { warn "portal: no ${cred}; the portal cannot verify logins"; return 1; }
    url="$(sed -n 's/^url=//p' "${cred}" | sed 's#/*$##')"
    token="$(sed -n 's/^token=//p' "${cred}")"
    host="https://$(portal_domain)"
    pk="$(curl -fsS --max-time 15 -H "Authorization: Bearer ${token}" "${url}/api/v3/providers/proxy/?page_size=500" \
        | jq -r --arg h "${host}" '.results[] | select((.external_host | rtrimstr("/") | ascii_downcase) == $h) | .pk' | head -1)" || return 1
    [[ -n "${pk}" ]] || { warn "portal: no Authentik gate for ${host} yet (identity:accessControl)"; return 1; }
    curl -fsS --max-time 15 -H "Authorization: Bearer ${token}" "${url}/api/v3/providers/oauth2/${pk}/" \
        | jq -c '{client_id, secret: .client_secret, slug: .assigned_application_slug}
                 | select(.client_id and .secret and .slug)'
}

# portal_settings — what the portal shows and enforces.
portal_settings() {
    local fw base tj
    fw="$(jq -r '.dmz.ip // empty' "${WEBHOST_CONFIG_DIR}/zones.json" | sed 's#\.[0-9]*/.*#.1#')"
    base="$(jq -r '.tappaas.domain // empty' "${WEBHOST_CONFIG_DIR}/configuration.json")"
    for tj in "${WEBHOST_ROOT}"/templates/*/template.json "${CUSTOM_TEMPLATE_DIR}"/*/template.json; do
        [[ -f "${tj}" ]] || continue; jq -c '{name: .template, runtime, summary, group, label, guide: (.guide // []), hint: (.hint // null), database: (.database // "none"), app: (.app // null)}' "${tj}"
    done | jq -sc --arg fw "${fw}" --arg base "${base}" --arg addr "$(portal_domain)" --argjson g "${PORTAL_GROUPS}" --argjson a "${PORTAL_ADMIN_GROUPS}" \
        --argjson lim "${PORTAL_SITE_LIMIT}" --argjson mb "${PORTAL_MAX_UPLOAD_MB}" \
        '{listen: "0.0.0.0:8080", firewall: $fw, base_domain: $base, address: ("https://" + $addr), groups: $g, admin_groups: $a,
          site_limit: $lim, max_upload_mb: $mb, templates: .}'
}

# portal_sites — every declared site, as the portal lists it.
portal_sites() {
    local s state cfg out="[]"
    for s in $(declared_sites); do
        cfg="${WEBHOST_CONFIG_DIR}/${s}.json"
        state="$(site_entry "${s}" | jq -r '.state // "active"')"
        if [[ "${state}" == active ]]; then
            if [[ ! -f "${cfg}" ]]; then state=pending
            elif [[ "$(jq -r '.suspended // false' "${cfg}")" == true ]]; then state=suspended
            else state=live; fi
        fi
        out="$(jq --argjson e "$(site_entry "${s}")" --arg st "${state}" \
            '. + [{name: $e.name, owner: ($e.owner // null), template: $e.template, runtime: $e.runtime,
                   domain: $e.public.domain, public: (($e.public.zones // []) | index("internet") != null),
                   source: ($e.source // {}), analytics: ($e.options.analytics // false), crawlers: ($e.options.crawlers // "allow"), dbInit: ($e.options.dbInit // null), state: $st}]' <<<"${out}")"
    done
    printf '%s\n' "${out}"
}

# req_set <id> <status> [message] — record a request's progress for the portal.
req_set() {
    webhost_sh "$1" "$2" "${3:-}" <<'EOF'
f="/srv/webhost/portal/requests/$1.json"
[[ -f "${f}" ]] || exit 0
jq --arg s "$2" --arg m "$3" --arg t "$(date -u +%FT%TZ)" '.status = $s | .message = $m | .updated = $t' "${f}" > "${f}.new" \
    && chmod 0664 "${f}.new" && chown --reference="${f}" "${f}.new" && mv "${f}.new" "${f}"
EOF
}

# log_clean <file> — the last lines of a log, fit for a site owner: no colour
# codes, values after secret-sounding names hidden.
log_clean() {
    [[ -f "$1" ]] || return 0
    tail -n 150 "$1" | sed -E 's/\x1b\[[0-9;]*m//g; s/((pass(word)?|secret|token|api[_-]?key|private[_-]?key)["'"'"']?[[:space:]]*[=:][[:space:]]*["'"'"']?)[^[:space:],"'"'"']+/\1[hidden]/Ig'
}

# log_error <file> <fallback> — the log's last error line, else the fallback.
log_error() {
    local e
    e="$(log_clean "$1" | grep -E '\[Error\]' | tail -n 1 | sed -E 's/^.*\[Error\][[:space:]]*//')"
    printf '%s' "${e:-$2}"
}

# portal_log <id> <file> — the request's log, for the portal to show.
portal_log() {
    local tmp
    tmp="$(mktemp)"
    log_clean "$2" >"${tmp}"
    pct_push "${WEBHOST_NODE}" "${WEBHOST_VMID}" "${tmp}" "/srv/webhost/portal/logs/$1.log" 0644 || true
    rm -f "${tmp}"
}

# portal_reject <id> <site> <message> — and forget anything it uploaded.
portal_reject() {
    req_set "$1" rejected "$3"
    webhost_sh "$2" "$1" <<'EOF'
[[ "$1" =~ ^[a-z][a-z0-9-]{0,30}$ ]] && rm -rf "/srv/webhost/portal/uploads/$1"
rm -f "/srv/webhost/portal/tokens/$2"
EOF
}

# portal_take_token <id> <site> — the token the portal saved with request <id>
# moves to the mothership's store; the portal keeps no copy.
portal_take_token() {
    webhost_sh "$1" <<'EOF' | token_set "$2"
f="/srv/webhost/portal/tokens/$1"; cat "${f}" 2>/dev/null; rm -f "${f}"
EOF
}

# portal_analytics — turn a site's visitor analytics on or off; the service
# starts with the first site and stops with the last (D25).
portal_analytics() {
    local id="$1" req="$2" site user owner want before log ok=1
    site="$(jq -r .site <<<"${req}")"; user="$(jq -r .user <<<"${req}")"; want="$(jq -r '.enabled == true' <<<"${req}")"
    owner="$(site_entry "${site}" | jq -r '.owner // empty')"
    if [[ -z "$(site_entry "${site}")" ]] || { [[ "${owner}" != "${user}" ]] && ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; }; then
        req_set "${id}" rejected "${site} is not yours."; return
    fi
    [[ -f "${WEBHOST_CONFIG_DIR}/${site}.json" ]] || { req_set "${id}" rejected "${site} is not running yet."; return; }
    before="$(site_entry "${site}" | jq -r '.options.analytics // false')"
    req_set "${id}" applying "$([[ "${want}" == true ]] && echo "Turning analytics on" || echo "Turning analytics off") for ${site}."
    log="/home/tappaas/logs/webhost-${site}-analytics.log"
    : >"${log}"
    # Only the site's web server changes: its Caddyfile is rendered again and
    # reloaded gracefully. No update, no restart, no visitor interrupted.
    if set_entry "${site}" ".options.analytics = ${want}" >>"${log}" 2>&1 \
        && website_decl "${site}" >"$(decl_path "${site}")" \
        && site_caddy "${site}" >>"${log}" 2>&1 \
        && analytics_sync >>"${log}" 2>&1 \
        && site_analytics_pages "${site}" >>"${log}" 2>&1; then ok=0; fi
    portal_log "${id}" "${log}"
    if [[ "${ok}" -eq 0 ]]; then
        if [[ "${want}" == true && "$(decl_get "${site}" .runtime)" =~ ^(static|php)$ ]]; then req_set "${id}" "done" "Analytics are on. webhost adds the analytics line to your pages."
        elif [[ "${want}" == true ]]; then req_set "${id}" "done" "Analytics are on. Open the site's analytics page for the one line to add to your app."
        else req_set "${id}" "done" "Analytics are off. The numbers collected so far are kept."; fi
        return
    fi
    set_entry "${site}" ".options.analytics = ${before}" >/dev/null 2>&1 || true
    website_decl "${site}" >"$(decl_path "${site}")" || true
    site_caddy "${site}" >/dev/null 2>&1 || true
    site_analytics_pages "${site}" >/dev/null 2>&1 || true
    req_set "${id}" failed "$(log_error "${log}" "Changing analytics for ${site} failed; nothing was changed.")"
}

# site_analytics_pages <site> — the line in the site's pages: a static site's
# agent adds it to every page (ANALYTICS_TAG), PHP sites through PHP-FPM;
# Node and Python apps take it from their owner.
site_analytics_pages() {
    local vmid node
    vmid="$(jq -r .vmid "${WEBHOST_CONFIG_DIR}/$1.json")"
    node="$(resolve_lxc_node "${vmid}")" || return 1
    case "$(decl_get "$1" .runtime)" in
        php) php_analytics "${node}" "${vmid}" "$(analytics_line "$1")" ;;
        static)
            pct_exec_script "${node}" "${vmid}" "$(analytics_tag "$1")" <<'EOF'
set -euo pipefail
[[ -f /etc/site-agent.conf ]] || exit 0
sed -i '/^ANALYTICS_TAG=/d' /etc/site-agent.conf
printf 'ANALYTICS_TAG=%q\n' "$1" >>/etc/site-agent.conf
systemctl start tappaas-site-agent.service || true
EOF
            ;;
    esac
}

# portal_crawlers — set a site's crawler policy (D27): the web server's rules
# and the robots.txt block change; nothing restarts.
portal_crawlers() {
    local id="$1" req="$2" site user owner policy before log ok=1
    site="$(jq -r .site <<<"${req}")"; user="$(jq -r .user <<<"${req}")"; policy="$(jq -r '.policy // ""' <<<"${req}")"
    owner="$(site_entry "${site}" | jq -r '.owner // empty')"
    if [[ -z "$(site_entry "${site}")" ]] || { [[ "${owner}" != "${user}" ]] && ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; }; then
        req_set "${id}" rejected "${site} is not yours."; return
    fi
    crawlers_policy_blocks "${policy}" >/dev/null 2>&1 || { req_set "${id}" rejected "Unknown crawler policy."; return; }
    [[ -f "${WEBHOST_CONFIG_DIR}/${site}.json" ]] || { req_set "${id}" rejected "${site} is not running yet."; return; }
    before="$(site_entry "${site}" | jq -r '.options.crawlers // "allow"')"
    req_set "${id}" applying "Changing the crawler policy of ${site}."
    log="/home/tappaas/logs/webhost-${site}-crawlers.log"
    : >"${log}"
    if _crawlers_set_entry "${site}" "${policy}" >>"${log}" 2>&1 \
        && website_decl "${site}" >"$(decl_path "${site}")" \
        && site_caddy "${site}" >>"${log}" 2>&1 \
        && site_robots "${site}" >>"${log}" 2>&1; then ok=0; fi
    portal_log "${id}" "${log}"
    if [[ "${ok}" -eq 0 ]]; then
        case "${policy}" in
            allow) req_set "${id}" "done" "Every crawler is let in again. The site's robots.txt no longer mentions AI crawlers." ;;
            no-training) req_set "${id}" "done" "AI training crawlers are kept out; search engines still come in." ;;
            *) req_set "${id}" "done" "All AI crawlers are kept out; search engines still come in." ;;
        esac
        portal_crawler_stats force || true
        return
    fi
    _crawlers_set_entry "${site}" "${before}" >/dev/null 2>&1 || true
    website_decl "${site}" >"$(decl_path "${site}")" || true
    site_caddy "${site}" >/dev/null 2>&1 || true
    site_robots "${site}" >/dev/null 2>&1 || true
    req_set "${id}" failed "$(log_error "${log}" "Changing the crawler policy of ${site} failed; nothing was changed.")"
}

# _crawlers_set_entry <site> <policy> — the declaration entry keeps no key for allow.
_crawlers_set_entry() {
    if [[ "$2" == allow ]]; then set_entry "$1" 'del(.options.crawlers)'
    else set_entry "$1" '.options.crawlers = $p' --arg p "$2"; fi
}

# site_robots <site> — the policy's robots.txt block, handed to the site's agent
# (ROBOTS_BLOCK), which adds it to the site's robots.txt.
site_robots() {
    local vmid node block
    vmid="$(jq -r .vmid "${WEBHOST_CONFIG_DIR}/$1.json")"
    node="$(resolve_lxc_node "${vmid}")" || return 1
    block="$(crawlers_robots "$(site_entry "$1" | jq -r '.options.crawlers // "allow"')")" || return 1
    pct_exec_script "${node}" "${vmid}" "${block}" <<'EOF'
set -euo pipefail
[[ -f /etc/site-agent.conf ]] || exit 0
sed -i '/^ROBOTS_BLOCK=/d' /etc/site-agent.conf
printf 'ROBOTS_BLOCK=%q\n' "$1" >>/etc/site-agent.conf
systemctl start tappaas-site-agent.service || true
EOF
}

# portal_crawler_stats [force] — which crawlers each live site saw in the last
# 7 days, for the portal; refreshed every 30 minutes or on demand.
portal_crawler_stats() {
    local age s v node st prog out tmp
    if [[ -z "${1:-}" ]]; then
        age="$(webhost_sh <<<'f=/srv/webhost/portal/crawlers.json; [[ -s $f ]] && echo $(( ($(date +%s) - $(stat -c %Y $f)) / 60 )) || echo 9999')"
        [[ "${age}" -ge 30 ]] || return 0
    fi
    prog="$(crawlers_stats_program)"
    out="$(jq -n -c --argjson t "$(date +%s)" --argjson c "$(crawlers_catalog)" '{updated: $t, catalog: $c, sites: {}}')"
    for s in $(declared_sites); do
        [[ -f "${WEBHOST_CONFIG_DIR}/${s}.json" ]] || continue
        [[ "$(jq -r '.suspended // false' "${WEBHOST_CONFIG_DIR}/${s}.json")" != true ]] || continue
        v="$(jq -r '.vmid // empty' "${WEBHOST_CONFIG_DIR}/${s}.json" 2>/dev/null || true)"
        [[ -n "${v}" ]] || continue
        node="$(resolve_lxc_node "${v}")" || continue
        st="$(pct_exec_script "${node}" "${v}" "${prog}" <<'EOF' 2>/dev/null || true
journalctl -u caddy -o cat --since -7d | jq -n -R -c "$1"
EOF
)"
        jq -e 'type == "object"' <<<"${st}" >/dev/null 2>&1 || continue
        out="$(jq -c --arg s "${s}" --argjson st "${st}" '.sites[$s] = $st' <<<"${out}")"
    done
    tmp="$(mktemp)"
    printf '%s\n' "${out}" >"${tmp}"
    pct_push "${WEBHOST_NODE}" "${WEBHOST_VMID}" "${tmp}" /srv/webhost/portal/crawlers.json 0644 || true
    rm -f "${tmp}"
}

# portal_dbinit — set the file a site's first schema is loaded from, and load
# it now when the database is still empty.
portal_dbinit() {
    local id="$1" req="$2" site user owner file vmid node st msg
    site="$(jq -r .site <<<"${req}")"; user="$(jq -r .user <<<"${req}")"; file="$(jq -r '.file // ""' <<<"${req}")"
    owner="$(site_entry "${site}" | jq -r '.owner // empty')"
    if [[ -z "$(site_entry "${site}")" ]] || { [[ "${owner}" != "${user}" ]] && ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; }; then
        req_set "${id}" rejected "${site} is not yours."; return
    fi
    [[ -f "${WEBHOST_CONFIG_DIR}/${site}.json" ]] || { req_set "${id}" rejected "${site} is not running yet."; return; }
    if [[ -n "${file}" ]] && ! { validate_subdir "${file}" 2>/dev/null && [[ "${file}" =~ \.(sql|js)$ ]]; }; then
        req_set "${id}" rejected "Give a .sql file of your site, such as schema.sql or db/schema.sql."; return
    fi
    req_set "${id}" applying "Loading the database of ${site}."
    if [[ -n "${file}" ]]; then set_entry "${site}" '.options.dbInit = $f' --arg f "${file}" >/dev/null
    else set_entry "${site}" 'del(.options.dbInit)' >/dev/null; fi
    website_decl "${site}" >"$(decl_path "${site}")"
    vmid="$(jq -r .vmid "${WEBHOST_CONFIG_DIR}/${site}.json")"
    node="$(resolve_lxc_node "${vmid}")" || { req_set "${id}" failed "The site's container cannot be reached."; return; }
    st="$(pct_exec_script "${node}" "${vmid}" "${file}" "$(jq -r '.database // "none"' "$(resolve_template "${site}")")" <<'EOF'
set -euo pipefail
[[ -f /etc/site-agent.conf ]] || exit 0
sed -i '/^DB_INIT=/d; /^DB_ENGINE=/d' /etc/site-agent.conf
printf 'DB_INIT=%q\nDB_ENGINE=%q\n' "$1" "$2" >>/etc/site-agent.conf
systemctl start tappaas-site-agent.service || true
cat /srv/site/data/.db-init 2>/dev/null || echo '{}'
EOF
)" || st='{}'
    [[ -n "${file}" ]] || { req_set "${id}" "done" "No schema file is set any more."; return; }
    case "$(jq -r '.result // ""' <<<"${st}")" in
        loaded)    req_set "${id}" "done" "Loaded ${file} into the empty database." ;;
        not-empty) req_set "${id}" "done" "The database already has tables, so ${file} was not loaded. Nothing was changed." ;;
        missing)   req_set "${id}" failed "There is no ${file} in the live release. Push or upload it, then set it again." ;;
        refused)   req_set "${id}" rejected "The file must be inside your site." ;;
        failed)    msg="$(jq -r '.error' <<<"${st}" | head -n 3 | tr '\n' ' ')"; req_set "${id}" failed "The database refused ${file}: ${msg}" ;;
        *)         req_set "${id}" "done" "Saved. ${file} is loaded with the next release while the database is empty." ;;
    esac
}

# site_caddy <site> — render the site's Caddyfile again and reload Caddy.
site_caddy() {
    local vmid node
    vmid="$(jq -r .vmid "${WEBHOST_CONFIG_DIR}/$1.json")"
    node="$(resolve_lxc_node "${vmid}")" || { echo "[Error] cannot find the container of $1" >&2; return 1; }
    push_caddyfile "${node}" "${vmid}" "$(decl_get "$1" .runtime)" "$(resolve_template "$1")" "$(decl_path "$1")"
}

portal_token() {
    local id="$1" req="$2" site user owner
    site="$(jq -r .site <<<"${req}")"; user="$(jq -r .user <<<"${req}")"
    owner="$(site_entry "${site}" | jq -r '.owner // empty')"
    if [[ -z "$(site_entry "${site}")" ]] || { [[ "${owner}" != "${user}" ]] && ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; }; then
        webhost_sh "${id}" <<<'rm -f "/srv/webhost/portal/tokens/$1"'
        req_set "${id}" rejected "${site} is not yours."; return
    fi
    if ! portal_take_token "${id}" "${site}"; then req_set "${id}" rejected "The token is not valid."; return; fi
    mirrors_sync "${site}"
    if [[ -f "${WEBHOST_TOKENS}/${site}" ]]; then req_set "${id}" "done" "The access token is saved; the next fetch uses it."
    else req_set "${id}" "done" "The access token is removed."; fi
}

portal_create() {
    local id="$1" req="$2" site user tpl tj rt domain entry n tmp insp rules msg line v log pid
    site="$(jq -r .site <<<"${req}")"; user="$(jq -r .user <<<"${req}")"
    tpl="$(jq -r .template <<<"${req}")"; domain="$(jq -r .domain <<<"${req}")"
    req_set "${id}" checking "Checking the request."

    validate_site_name "${site}" 2>/dev/null || { portal_reject "${id}" "${site}" "Invalid site name."; return; }
    [[ "${site}" != canary-* && -z "$(site_entry "${site}")" && ! -f "${WEBHOST_CONFIG_DIR}/${site}.json" ]] \
        || { portal_reject "${id}" "${site}" "A site named ${site} exists."; return; }
    [[ "${user}" =~ ^[A-Za-z0-9._@-]{1,64}$ ]] || { portal_reject "${id}" "${site}" "Unknown user."; return; }
    tj="${WEBHOST_ROOT}/templates/${tpl}/template.json"
    [[ -f "${tj}" ]] || tj="${CUSTOM_TEMPLATE_DIR}/${tpl}/template.json"
    [[ "${tpl}" =~ ^[a-z][a-z0-9-]*$ && -f "${tj}" ]] || { portal_reject "${id}" "${site}" "Unknown template ${tpl}."; return; }
    rt="$(jq -r .runtime "${tj}")"
    if jq -e --arg d "${domain}" '[.sites[] | .public.domain] | index($d)' "${HM_DECL}" >/dev/null; then
        portal_reject "${id}" "${site}" "${domain} is used by another site."; return
    fi
    if ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; then
        n="$(jq --arg u "${user}" '[.sites[] | select(.owner == $u)] | length' "${HM_DECL}")"
        (( n < PORTAL_SITE_LIMIT )) || { portal_reject "${id}" "${site}" "The limit of ${PORTAL_SITE_LIMIT} sites is reached."; return; }
    fi
    entry="$(jq -c --arg n "${site}" --arg u "${user}" --arg t "${tpl}" --arg rt "${rt}" --arg d "${domain}" \
        '{name: $n, owner: $u, template: $t, runtime: $rt, public: ({domain: $d} + (if .public then {zones: ["internet"]} else {} end))}
         + (if .source.repo then {source: {repo: .source.repo, ref: (.source.ref // "main")}}
            elif .source.upload then {source: {upload: true}} else {} end)
         + (if (.dbInit // "") != "" then {options: {dbInit: .dbInit}} else {} end)' <<<"${req}")"
    tmp="$(mktemp)"
    jq --argjson e "${entry}" '.sites += [$e]' "${HM_DECL}" >"${tmp}"
    if ! line="$(hm_write "${tmp}" 2>&1)"; then
        rm -f "${tmp}"; portal_reject "${id}" "${site}" "The request does not validate: ${line//$'\n'/; }"; return
    fi
    rm -f "${tmp}"
    install -d -m 0755 "$(dirname "$(decl_path "${site}")")"
    website_decl "${site}" >"$(decl_path "${site}")"
    if jq -e '.token' <<<"${req}" >/dev/null; then
        portal_take_token "${id}" "${site}" || { set_entry_remove "${site}"; portal_reject "${id}" "${site}" "The access token is not valid."; return; }
    fi

    if jq -e '.source' <<<"${entry}" >/dev/null; then
        req_set "${id}" inspecting "Fetching and inspecting the content."
        mirrors_sync "${site}"
        insp="$(inspection_of "${site}")"
        if [[ "$(jq -r '.verdict // empty' <<<"${insp}")" != pass ]]; then
            rules="$(jq -r '[.findings[]? | select(.level == "block") | "\(.rule) (\(.file))"] | join(", ")' <<<"${insp}")"
            set_entry_remove "${site}"
            if [[ -n "${rules}" ]]; then msg="The inspection blocked the content: ${rules}."; else msg="No content could be fetched from the source."; fi
            portal_reject "${id}" "${site}" "${msg}"
            return
        fi
    fi
    req_set "${id}" creating "Creating the site; this takes two to three minutes."
    log="/home/tappaas/logs/webhost-${site}-create.log"
    rm -f "${log}"
    (while sleep 10; do portal_log "${id}" "${log}"; done) &
    pid=$!
    line="$(reconcile_site "${site}" 1)"
    kill "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
    portal_log "${id}" "${log}"
    case "${line}" in
        *": created") req_set "${id}" live "Your site is live." ;;
        *)  # no container came of it: forget the site, so the name is free again
            v="$(jq -r '.vmid // empty' "${WEBHOST_CONFIG_DIR}/${site}.json" 2>/dev/null || true)"
            if [[ -z "${v}" ]] || ! resolve_lxc_node "${v}" >/dev/null 2>&1; then
                set_entry_remove "${site}"
                rm -f "${WEBHOST_CONFIG_DIR}/${site}.json" "${WEBHOST_CONFIG_DIR}/${site}.json.orig"
            fi
            req_set "${id}" failed "$(log_error "${log}" "${line#*: }")" ;;
    esac
}

# set_entry_remove <site> — forget a site that never got a container.
set_entry_remove() {
    local tmp
    tmp="$(mktemp)"
    jq --arg n "$1" '.sites |= map(select(.name != $n))' "${HM_DECL}" >"${tmp}" && install -m 0644 "${tmp}" "${HM_DECL}"
    rm -f "${tmp}"
    rm -rf "${WEBHOST_DECL_DIR:?}/$1"
    rm -f "${WEBHOST_TOKENS:?}/$1"
    mirrors_sync
}

portal_delete() {
    local id="$1" req="$2" site user owner
    site="$(jq -r .site <<<"${req}")"; user="$(jq -r .user <<<"${req}")"
    owner="$(site_entry "${site}" | jq -r '.owner // empty')"
    if [[ -z "$(site_entry "${site}")" ]]; then req_set "${id}" rejected "No site ${site}."; return; fi
    if [[ "${owner}" != "${user}" ]] && ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; then
        req_set "${id}" rejected "${site} is not yours."; return
    fi
    req_set "${id}" deleting "Deleting ${site}."
    if (cmd_site_delete "${site}") >/dev/null 2>&1; then req_set "${id}" "done" "${site} is deleted. Its backups are kept: restore it under Deleted sites."
    else req_set "${id}" failed "Deleting ${site} failed; an administrator has been told."; fi
}

# portal_backups [force] — each site's restore points and the deleted sites
# that can come back, for the portal; refreshed every 30 minutes or on demand.
portal_backups() {
    local age s v out='{"sites": {}, "deleted": []}' rec tmp
    if [[ -z "${1:-}" ]]; then
        age="$(webhost_sh <<<'f=/srv/webhost/portal/backups.json; [[ -s $f ]] && echo $(( ($(date +%s) - $(stat -c %Y $f)) / 60 )) || echo 9999')"
        [[ "${age}" -ge 30 ]] || return 0
    fi
    for s in $(declared_sites); do
        v="$(jq -r '.vmid // empty' "${WEBHOST_CONFIG_DIR}/${s}.json" 2>/dev/null || true)"
        [[ -n "${v}" ]] || continue
        out="$(jq --arg s "${s}" --argjson b "$(site_backups "${v}" | jq -c '.[:10]')" '.sites[$s] = $b' <<<"${out}")"
    done
    for rec in "${WEBHOST_DELETED}"/*.json; do
        [[ -f "${rec}" ]] || continue
        out="$(jq --slurpfile r "${rec}" --argjson b "$(site_backups "$(jq -r .vmid "${rec}")" | jq -c '.[:10]')" \
            '.deleted += [$r[0] | {name: .entry.name, owner: (.entry.owner // null), template: .entry.template,
                                   domain: .entry.public.domain, deleted, backups: $b}]' <<<"${out}")"
    done
    tmp="$(mktemp)"
    printf '%s\n' "${out}" >"${tmp}"
    pct_push "${WEBHOST_NODE}" "${WEBHOST_VMID}" "${tmp}" /srv/webhost/portal/backups.json 0644 || true
    rm -f "${tmp}"
}

portal_restore() {
    local id="$1" req="$2" site user owner backup log pid out
    site="$(jq -r .site <<<"${req}")"; user="$(jq -r .user <<<"${req}")"; backup="$(jq -r '.backup // empty' <<<"${req}")"
    owner="$(site_entry "${site}" | jq -r '.owner // empty')"
    [[ -n "${owner}" ]] || owner="$(jq -r '.entry.owner // empty' "${WEBHOST_DELETED}/${site}.json" 2>/dev/null || true)"
    if ! validate_site_name "${site}" 2>/dev/null || { [[ -z "$(site_entry "${site}")" ]] && [[ ! -f "${WEBHOST_DELETED}/${site}.json" ]]; }; then
        req_set "${id}" rejected "No site ${site} to restore."; return
    fi
    if [[ "${owner}" != "${user}" ]] && ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; then
        req_set "${id}" rejected "${site} is not yours."; return
    fi
    if [[ -n "${backup}" && ! "${backup}" =~ ^[A-Za-z0-9_.-]+:backup/ct/[0-9]+/[0-9TZ:-]+$ ]]; then
        req_set "${id}" rejected "Unknown backup."; return
    fi
    req_set "${id}" restoring "Restoring ${site}; this takes a few minutes. Changes made after the backup are lost."
    log="/home/tappaas/logs/webhost-${site}-restore.log"
    (while sleep 10; do portal_log "${id}" "${log}"; done) &
    pid=$!
    # shellcheck disable=SC2034  # read by cmd_site_restore
    if out="$( (OPT_BACKUP="${backup}"; cmd_site_restore "${site}") 2>&1)"; then
        req_set "${id}" live "${site} is restored ($(tail -n 1 <<<"${out}" | sed -E 's/.*\((.*)\)$/\1/'))."
    else
        req_set "${id}" failed "$(tail -n 1 <<<"${out}" | sed -E 's/\x1b\[[0-9;]*m//g; s/^.*\[Error\][[:space:]]*//')"
    fi
    kill "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
    portal_log "${id}" "${log}"
}

portal_sync() {
    exec 8>"${XDG_RUNTIME_DIR:-/tmp}/webhost-portal-sync.lock"
    flock -n 8 || return 0
    local key settings reqs id req kind

    settings="$(portal_settings)"
    key=""
    if [[ "$(webhost_sh <<<'f=/etc/webhost/portal-gate.json; [[ -s $f ]] && echo $(( ($(date +%s) - $(stat -c %Y $f)) / 60 )) || echo 9999')" -ge 60 ]]; then
        key="$(portal_gate_key)" || key=""
    fi
    webhost_sh "${settings}" "${key}" "$(portal_sites)" <<'EOF'
set -euo pipefail
install -d -m 0755 /etc/webhost
printf '%s\n' "$1" > /etc/webhost/portal.json.new && mv /etc/webhost/portal.json.new /etc/webhost/portal.json
if [[ -n "$2" ]]; then
    install -m 0640 -g webhost-portal /dev/null /etc/webhost/portal-gate.json.new
    printf '%s\n' "$2" > /etc/webhost/portal-gate.json.new && mv /etc/webhost/portal-gate.json.new /etc/webhost/portal-gate.json
fi
printf '%s\n' "$3" > /srv/webhost/portal/sites.json.new && chmod 0644 /srv/webhost/portal/sites.json.new \
    && mv /srv/webhost/portal/sites.json.new /srv/webhost/portal/sites.json
EOF

    reqs="$(webhost_sh <<'EOF'
for f in /srv/webhost/portal/requests/*.json; do
    [[ -f "${f}" ]] && jq -c 'select(.status == "new")' "${f}" 2>/dev/null
done
exit 0
EOF
)"
    while read -r req; do
        [[ -n "${req}" ]] || continue
        id="$(jq -r .id <<<"${req}")"
        [[ "${id}" =~ ^[0-9TZ]+-[0-9a-f]{6}$ ]] || continue
        kind="$(jq -r .kind <<<"${req}")"
        case "${kind}" in
            create) portal_create "${id}" "${req}" ;;
            delete) portal_delete "${id}" "${req}" ;;
            token)  portal_token "${id}" "${req}" ;;
            analytics) portal_analytics "${id}" "${req}" ;;
            crawlers) portal_crawlers "${id}" "${req}" ;;
            dbinit) portal_dbinit "${id}" "${req}" ;;
            restore) portal_restore "${id}" "${req}" ;;
            *) req_set "${id}" rejected "Unknown request." ;;
        esac
    done <<<"${reqs}"

    if [[ -n "${reqs}" ]]; then portal_backups force; else portal_backups; fi
    portal_crawler_stats
    [[ -z "${reqs}" ]] || webhost_sh "$(portal_sites)" <<'EOF'
printf '%s\n' "$1" > /srv/webhost/portal/sites.json.new && chmod 0644 /srv/webhost/portal/sites.json.new \
    && mv /srv/webhost/portal/sites.json.new /srv/webhost/portal/sites.json
EOF
}
