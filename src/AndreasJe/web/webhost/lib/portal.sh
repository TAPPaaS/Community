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
        base="$(webhost_base_domain "$(jq -r '.environment // empty' "${cfg}")")"
        [[ -n "${base}" ]] || { warn "portal: no proxyDomain and no environment with a public domain" >&2; return 1; }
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
    host="$(portal_domain)" || return 1
    host="https://${host}"
    pk="$(curl -fsS --max-time 15 -H "Authorization: Bearer ${token}" "${url}/api/v3/providers/proxy/?page_size=500" \
        | jq -r --arg h "${host}" '.results[] | select((.external_host | rtrimstr("/") | ascii_downcase) == $h) | .pk' | head -1)" || return 1
    [[ -n "${pk}" ]] || { warn "portal: no Authentik gate for ${host} yet (identity:accessControl)"; return 1; }
    curl -fsS --max-time 15 -H "Authorization: Bearer ${token}" "${url}/api/v3/providers/oauth2/${pk}/" \
        | jq -c '{client_id, secret: .client_secret, slug: .assigned_application_slug}
                 | select(.client_id and .secret and .slug)'
}

# portal_user_groups <user> — the user's groups as Authentik holds them: a request's own "groups" is never believed.
# Prints a JSON array; exits 2 when Authentik has no such active user, 1 when it cannot be asked.
# WEBHOST_TEST_IDENTITIES (the end-to-end suites) names a file of {user: [groups]} to use instead.
portal_user_groups() {
    local cred="${HOME}/.authentik-credentials.txt" url token out
    [[ "$1" =~ ^[A-Za-z0-9@._+-]{1,150}$ ]] || return 2
    if [[ -n "${WEBHOST_TEST_IDENTITIES:-}" ]]; then
        jq -ce --arg u "$1" '.[$u] // empty' "${WEBHOST_TEST_IDENTITIES}" || return 2
        return 0
    fi
    [[ -r "${cred}" ]] || return 1
    url="$(sed -n 's/^url=//p' "${cred}" | sed 's#/*$##')"
    token="$(sed -n 's/^token=//p' "${cred}")"
    out="$(curl -fsS --max-time 15 -G -H "Authorization: Bearer ${token}" --data-urlencode "username=$1" "${url}/api/v3/core/users/")" || return 1
    jq -ce --arg u "$1" '[.results[]? | select(.username == $u and .is_active == true)]
        | if length == 1 then [.[0].groups_obj[]?.name] else empty end' <<<"${out}" || return 2
}

# portal_site_limit, portal_max_upload — the declaration's portal limits; the constants are the fallbacks.
portal_site_limit() { jq -r --argjson d "${PORTAL_SITE_LIMIT}" '.portal.siteLimit // $d' "${HM_DECL}"; }
portal_max_upload() { jq -r --argjson d "${PORTAL_MAX_UPLOAD_MB}" '.portal.maxUploadMb // $d' "${HM_DECL}"; }

# portal_retention_get <key> <default> — a retention value of the declaration.
portal_retention_get() { jq -r --arg k "$1" --arg d "$2" '.retention[$k] // $d' "${HM_DECL}"; }

# portal_default_environment — site.json's defaultEnvironment, else the only environment with a public domain.
portal_default_environment() {
    local d n
    d="$(jq -r '.defaultEnvironment // empty' "${WEBHOST_CONFIG_DIR}/site.json" 2>/dev/null || true)"
    if [[ -z "${d}" ]]; then
        n="$(portal_environments | jq -r 'if length == 1 then .[0].name else empty end')"
        d="${n}"
    fi
    printf '%s\n' "${d}"
}

# portal_environments — the TAPPaaS environments with a public domain (others are internal), each with the
# groups the declaration allows to create sites there (none listed: everyone).
portal_environments() {
    local -a files=("${WEBHOST_CONFIG_DIR}"/environments/*.json)
    [[ -f "${files[0]}" ]] || { echo '[]'; return 0; }
    jq -sc --slurpfile d "${HM_DECL}" --arg def "$(jq -r '.defaultEnvironment // empty' "${WEBHOST_CONFIG_DIR}/site.json" 2>/dev/null || true)" '
        [.[] | select((.domains.primary // "") != "")
         | {name, displayName: (.displayName // .name), primary: .domains.primary, aliases: (.domains.aliases // []),
            dnsMode: (.domains.dnsMode // "per-service"), groups: ($d[0].environments[.name].groups // []), default: (.name == $def)}]
        | sort_by([(.default | not), .name])
        | if (map(.default) | any) then . elif length == 1 then map(.default = true) else . end' "${files[@]}"
}

# portal_address <request> — the environment a create request lands in, as {environment} or {error}: the
# environment exists and has domains, the requester's groups may use it (installers always), and the domain is
# one name under the environment's domains (or the domain itself), or an own domain outside every environment's.
portal_address() {
    jq -c --argjson envs "$(portal_environments)" --arg def "$(portal_default_environment)" --argjson adm "${PORTAL_ADMIN_GROUPS}" '
        def under($d): . == $d or endswith("." + $d);
        def doms: [.primary] + .aliases;
        def hit($dom): any(doms[]; . as $d | $dom | under($d));
        (.domain // "") as $dom | (.groups // []) as $g
        | (if (.environment // "") != "" then .environment else ([$envs[] | select(hit($dom)) | .name] | first // $def) end) as $en
        | ($envs | map(select(.name == $en)) | first) as $e
        | if $e == null then {error: (if $en == "" then "No environment is available for sites." else "Unknown environment \($en | .[:40])." end)}
          elif (($g - ($g - $adm)) | length) == 0 and ($e.groups | length) > 0 and (($e.groups - ($e.groups - $g)) | length) == 0
            then {error: "You may not create sites in \($e.displayName)."}
          else ([$envs[] | select(hit($dom))]) as $in
            | if ($in | length) == 0 then {environment: $en}
              elif ($in | map(.name) | index($en)) == null then {error: "\($dom) belongs to \($in[0].displayName); choose that environment."}
              elif ($e | any(doms[]; . as $d | $dom == $d or ($dom | test("^[a-z0-9]([a-z0-9-]*[a-z0-9])?\\." + ($d | gsub("\\."; "\\.")) + "$"))))
                then {environment: $en}
              else {error: "\($dom) must be one name directly under \($e.primary) or its aliases, or a domain of your own."} end
          end' <<<"$1"
}

# portal_settings — what the portal shows and enforces. retention_enforced.siteBackups follows retention.prune:
# webhost deletes backups past their retention itself (lib/backups.sh); off, the datastore's own prune job decides.
portal_settings() {
    local fw base tj decl
    fw="$(jq -r '.dmz.ip // empty' "${WEBHOST_CONFIG_DIR}/zones.json" | sed 's#\.[0-9]*/.*#.1#')"
    base="$(webhost_base_domain "$(jq -r '.environment // empty' "${WEBHOST_CONFIG_DIR}/${INSTANCE}.json" 2>/dev/null)")"
    decl="$(jq -c --argjson lim "$(portal_site_limit)" --argjson mb "$(portal_max_upload)" \
        '{site_limit: $lim, max_upload_mb: $mb, snapshot_refresh: (.snapshotRefresh // 20),
          defaults: {analytics: (.siteDefaults.options.analytics // false), crawlers: (.siteDefaults.options.crawlers // "allow")},
          archive_unlisted: (.archiveUnlisted // false), vmid_range: (.siteVmidRange // null), runtimes: (.runtimes // []),
          retention: {siteBackups: (.retention.siteBackups // ""), deletedSiteBackups: (.retention.deletedSiteBackups // 30),
                      analyticsMonths: (.retention.analyticsMonths // 0), siteLogDays: (.retention.siteLogDays // 7),
                      prune: ((.retention // {}) | if has("prune") then .prune else true end)},
          security: {scan_every: (.security.scanEvery // "daily")},
          retention_enforced: {siteBackups: ((.retention // {}) | if has("prune") then .prune else true end)},
          template_sources: [(.templateSources // [])[] | {name, commit}]}' "${HM_DECL}")"
    for tj in "${WEBHOST_ROOT}"/templates/*/template.json "${CUSTOM_TEMPLATE_DIR}"/*/template.json; do
        [[ -f "${tj}" ]] || continue; jq -c '{name: .template, runtime, summary, group, label, guide: (.guide // []), hint: (.hint // null), database: (.database // "none"), app: (.app // null)}' "${tj}"
    done | jq -sc --arg fw "${fw}" --arg base "${base}" --arg addr "$(portal_domain)" --argjson g "${PORTAL_GROUPS}" --argjson a "${PORTAL_ADMIN_GROUPS}" --argjson d "${decl}" \
        --argjson envs "$(portal_environments)" \
        '{listen: "0.0.0.0:8080", firewall: $fw, base_domain: $base, environments: $envs, default_environment: ($envs | map(select(.default)) | first | .name // ""), address: ("https://" + $addr), groups: $g, admin_groups: $a, templates: .} + $d'
}

# portal_push_conf — hand the portal its settings now, ahead of the next sync.
portal_push_conf() {
    webhost_sh "$(portal_settings)" <<'EOF'
install -d -m 0755 /etc/webhost
printf '%s\n' "$1" > /etc/webhost/portal.json.new && mv /etc/webhost/portal.json.new /etc/webhost/portal.json
EOF
}

# portal_guest_status — {vmid: "running"|"stopped"|…} for every guest, from the first node that answers; {} when none does.
portal_guest_status() {
    local n out
    for n in $(webhost_nodes); do
        out="$(ssh -n "${WEBHOST_SSH_OPTS[@]}" "root@${n}.mgmt.internal" "pvesh get /cluster/resources --type vm --output-format json" 2>/dev/null)" || continue
        jq -c 'map({key: (.vmid | tostring), value: .status}) | from_entries' <<<"${out}" 2>/dev/null && return 0
    done
    echo '{}'
}

# portal_guest_nodes — {vmid: node name} for every guest, from the first node that answers; {} when none does.
portal_guest_nodes() {
    local n out
    for n in $(webhost_nodes); do
        out="$(ssh -n "${WEBHOST_SSH_OPTS[@]}" "root@${n}.mgmt.internal" "pvesh get /cluster/resources --type vm --output-format json" 2>/dev/null)" || continue
        jq -c 'map(select(.status == "running") | {key: (.vmid | tostring), value: .node}) | from_entries' <<<"${out}" 2>/dev/null && return 0
    done
    echo '{}'
}

# portal_sites — every declared site, as the portal lists it. The state is the guest's real one: a site started
# outside the platform's resume still carries the platform's suspended mark, which the portal reports (marked).
portal_sites() {
    local s state cfg out="[]" defenv status flag real marked
    defenv="$(portal_default_environment)"
    status="$(portal_guest_status)"
    for s in $(declared_sites); do
        cfg="${WEBHOST_CONFIG_DIR}/${s}.json"
        state="$(site_entry "${s}" | jq -r '.state // "active"')"
        marked=false
        if [[ "${state}" == active ]]; then
            if [[ ! -f "${cfg}" ]]; then state=pending
            else
                flag="$(jq -r '.suspended // false' "${cfg}")"
                real="$(jq -r --arg id "$(jq -r '.vmid // empty' "${cfg}")" '.[$id] // empty' <<<"${status}")"
                case "${flag}:${real}" in
                    true:running) state=live; marked=true ;;
                    true:*) state=suspended ;;
                    false:stopped) state=stopped ;;
                    *) state=live ;;
                esac
            fi
        fi
        out="$(jq --argjson e "$(site_entry "${s}")" --arg st "${state}" --arg env "${defenv}" --argjson m "${marked}" \
            '. + [{name: $e.name, owner: ($e.owner // null), environment: ($e.environment // $env), template: $e.template, runtime: $e.runtime,
                   domain: $e.public.domain, public: (($e.public.zones // []) | index("internet") != null),
                   source: ($e.source // {}), analytics: ($e.options.analytics // false), crawlers: ($e.options.crawlers // "allow"), dbInit: ($e.options.dbInit // null), state: $st}
                  + (if $m then {recorded_suspended: true} else {} end)]' <<<"${out}")"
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

# _crawlers_set_entry <site> <policy> — the declaration entry keeps no key for allow, unless the defaults say otherwise.
_crawlers_set_entry() {
    if [[ "$2" == allow && "$(hm_get '.siteDefaults.options.crawlers // "allow"')" == allow ]]; then set_entry "$1" 'del(.options.crawlers)'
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

# portal_baseline [force] — every running site checked against the platform standard of its template
# (runtimes/_guest/site-baseline.sh, read-only), at most every 6 hours, for the site and Security pages.
portal_baseline() {
    local age s cfg v rt node res out nodes tmp
    if [[ -z "${1:-}" ]]; then
        age="$(webhost_sh <<<'f=/srv/webhost/portal/baseline.json; [[ -s $f ]] && echo $(( ($(date +%s) - $(stat -c %Y $f)) / 60 )) || echo 9999')"
        [[ "${age}" -ge 360 ]] || return 0
    fi
    nodes="$(portal_guest_nodes)"
    out="$(jq -n -c --argjson t "$(date +%s)" '{checked: $t, sites: {}}')"
    for s in $(declared_sites); do
        cfg="${WEBHOST_CONFIG_DIR}/${s}.json"
        [[ -f "${cfg}" ]] || continue
        v="$(jq -r '.vmid // empty' "${cfg}")"
        node="$(jq -r --arg id "${v}" '.[$id] // empty' <<<"${nodes}")"
        [[ -n "${v}" && -n "${node}" ]] || continue
        rt="$(site_entry "${s}" | jq -r '.runtime // "static"')"
        res="$(pct_exec_script "${node}.mgmt.internal" "${v}" "${rt}" <"${WEBHOST_ROOT}/runtimes/_guest/site-baseline.sh" 2>/dev/null || true)"
        jq -e 'type == "array"' <<<"${res}" >/dev/null 2>&1 || continue
        out="$(jq -c --arg s "${s}" --argjson r "${res}" --argjson t "$(date +%s)" '.sites[$s] = {checked: $t, checks: $r}' <<<"${out}")"
    done
    tmp="$(mktemp)"
    printf '%s\n' "${out}" >"${tmp}"
    pct_push "${WEBHOST_NODE}" "${WEBHOST_VMID}" "${tmp}" /srv/webhost/portal/baseline.json 0644 || true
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
    local id="$1" req="$2" site user tpl tj rt domain entry n lim tmp insp rules msg line v log pid addr env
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
    [[ "${domain}" =~ ${V_DOMAIN_RE} ]] || { portal_reject "${id}" "${site}" "${domain:0:80} is not a valid address."; return; }
    if jq -e --arg d "${domain,,}" '[.sites[] | (.public.domain // empty), (.public.aliases // [])[] | ascii_downcase] | index($d)' "${HM_DECL}" >/dev/null; then
        portal_reject "${id}" "${site}" "${domain} is used by another site."; return
    fi
    addr="$(portal_address "${req}")"
    msg="$(jq -r '.error // empty' <<<"${addr}")"
    [[ -z "${msg}" ]] || { portal_reject "${id}" "${site}" "${msg}"; return; }
    env="$(jq -r '.environment' <<<"${addr}")"
    if ! jq -e '.groups | index("installer")' <<<"${req}" >/dev/null; then
        n="$(jq --arg u "${user}" '[.sites[] | select(.owner == $u)] | length' "${HM_DECL}")"
        lim="$(portal_site_limit)"
        (( n < lim )) || { portal_reject "${id}" "${site}" "The limit of ${lim} sites is reached."; return; }
    fi
    entry="$(jq -c --arg n "${site}" --arg u "${user}" --arg t "${tpl}" --arg rt "${rt}" --arg d "${domain}" \
        --arg env "$([[ "${env}" == "$(portal_default_environment)" ]] || printf '%s' "${env}")" \
        '{name: $n, owner: $u, template: $t, runtime: $rt, public: ({domain: $d} + (if .public then {zones: ["internet"]} else {} end))}
         + (if .source.repo then {source: {repo: .source.repo, ref: (.source.ref // "main")}}
            elif .source.upload then {source: {upload: true}} else {} end)
         + (if (.dbInit // "") != "" then {options: {dbInit: .dbInit}} else {} end)
         + (if $env != "" then {environment: $env} else {} end)' <<<"${req}")"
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
        *": created") portal_retention_apply "${site}" >/dev/null 2>&1 || true; req_set "${id}" live "Your site is live." ;;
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
    local keep; keep="$(portal_retention_get deletedSiteBackups 30)"
    for rec in "${WEBHOST_DELETED}"/*.json; do
        [[ -f "${rec}" ]] || continue
        jq -e --argjson d "${keep}" '(.deleted | fromdateiso8601) > (now - $d * 86400)' "${rec}" >/dev/null 2>&1 || continue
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
    if [[ -z "$(site_entry "${site}")" ]] && ! jq -e --argjson d "$(portal_retention_get deletedSiteBackups 30)" '(.deleted | fromdateiso8601) > (now - $d * 86400)' "${WEBHOST_DELETED}/${site}.json" >/dev/null 2>&1; then
        req_set "${id}" rejected "${site} was deleted more than $(portal_retention_get deletedSiteBackups 30) days ago; the portal no longer offers it."; return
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

# portal_backup_delete — an installer deletes one restore point of a site; checked again here, then deleted like a clean-up does.
portal_backup_delete() {
    local id="$1" req="$2" site volid vmid pos log
    if ! jq -e --argjson a "${PORTAL_ADMIN_GROUPS}" '[.groups[]?] | any(. as $g | $a | index($g) != null)' <<<"${req}" >/dev/null; then
        req_set "${id}" rejected "Only an installer may delete a backup."; return
    fi
    site="$(jq -r '.site // empty' <<<"${req}")"; volid="$(jq -r '.volid // empty' <<<"${req}")"
    if ! validate_site_name "${site}" 2>/dev/null || [[ -z "$(site_entry "${site}")" ]]; then req_set "${id}" rejected "No site ${site}."; return; fi
    vmid="$(jq -r '.vmid // empty' "${WEBHOST_CONFIG_DIR}/${site}.json" 2>/dev/null || true)"
    if ! backups_vmid_in_range "${vmid}" || [[ ! "${volid}" =~ ^[A-Za-z0-9_.-]+:backup/ct/${vmid}/[0-9TZ:-]+$ ]]; then
        req_set "${id}" rejected "Unknown backup."; return
    fi
    pos="$(site_backups "${vmid}" | jq -r --arg v "${volid}" 'map(.volid) | index($v) // empty')"
    if [[ -z "${pos}" ]]; then req_set "${id}" rejected "Unknown backup."; return; fi
    if [[ "${pos}" -lt "${BACKUPS_MIN_KEEP}" ]]; then req_set "${id}" rejected "The newest backup of ${site} is always kept."; return; fi
    req_set "${id}" deleting "Deleting the backup."
    log="/home/tappaas/logs/webhost-${site}-backup-delete.log"; : >"${log}"
    if BACKUPS_LOG="${log}" backups_apply "$(jq -c -n --arg s "${site}" --argjson v "${vmid}" --arg o "${volid}" '[{action: "delete", site: $s, vmid: $v, volid: $o}]')" >/dev/null 2>&1; then
        portal_log "${id}" "${log}"
        req_set "${id}" "done" "The backup is deleted."
    else
        portal_log "${id}" "${log}"; req_set "${id}" failed "The backup could not be deleted; an administrator has been told."
    fi
}

# portal_defaults_apply <analytics 0|1> <crawlers 0|1> — render again the sites that follow a changed default; prints the sites that could not be updated.
portal_defaults_apply() {
    local s cfg
    for s in $(declared_sites); do
        cfg="${WEBHOST_CONFIG_DIR}/${s}.json"
        [[ -f "${cfg}" && "$(jq -r '.suspended // false' "${cfg}")" != true ]] || continue
        local own_a own_c a=0 c=0
        own_a="$(jq -r --arg n "${s}" '.sites[] | select(.name == $n) | .options.analytics // empty' "${HM_DECL}")"
        own_c="$(jq -r --arg n "${s}" '.sites[] | select(.name == $n) | .options.crawlers // empty' "${HM_DECL}")"
        [[ "$1" -eq 1 && -z "${own_a}" ]] && a=1
        [[ "$2" -eq 1 && -z "${own_c}" ]] && c=1
        [[ $((a + c)) -gt 0 ]] || continue
        if ! { website_decl "${s}" >"$(decl_path "${s}")" && site_caddy "${s}" \
            && { [[ "${a}" -eq 0 ]] || site_analytics_pages "${s}"; } \
            && { [[ "${c}" -eq 0 ]] || site_robots "${s}"; }; } >>"${PORTAL_APPLY_LOG:-/dev/null}" 2>&1; then
            printf '%s ' "${s}"
        fi
    done
}

# portal_retention_apply [site] — put retention.siteBackups on the sites' backup policy (backup-manager modify);
# prints the sites that could not take it. The backup server records it; per-guest pruning is not wired yet.
portal_retention_apply() {
    local want s
    want="$(portal_retention_get siteBackups "")"
    [[ -n "${want}" ]] || return 0
    for s in ${1:-$(declared_sites)}; do
        [[ -f "${WEBHOST_CONFIG_DIR}/${s}.json" ]] || continue
        backup-manager modify "${s}" --retention "${want}" >>"${PORTAL_APPLY_LOG:-/dev/null}" 2>&1 || printf '%s ' "${s}"
    done
}

# portal_webhost_settings — an installer's change to the settings: the manager declaration is rewritten
# (checked like any other write to it), the portal gets its settings at once, and sites that follow a
# changed default are rendered again. Web servers reload; nothing restarts.
portal_webhost_settings() {
    local id="$1" req="$2" s bad key tmp backup line log oa oc na nc failed="" msg
    if ! jq -e --argjson a "${PORTAL_ADMIN_GROUPS}" '[.groups[]?] | any(. as $g | $a | index($g) != null)' <<<"${req}" >/dev/null; then
        req_set "${id}" rejected "Only an installer may change the settings."; return
    fi
    s="$(jq -c '.settings // {}' <<<"${req}")"
    jq -e 'type == "object" and length > 0' <<<"${s}" >/dev/null || { req_set "${id}" rejected "The request does not validate: no setting was given."; return; }
    key="$(jq -r '[keys[] | select(. as $k | ["siteLimit", "maxUploadMb", "snapshotRefresh", "analytics", "crawlers", "archiveUnlisted", "backupPrune", "siteBackups", "deletedSiteBackups", "analyticsMonths", "siteLogDays", "environments", "scanEvery"] | index($k) | not)] | first // empty' <<<"${s}")"
    [[ -z "${key}" ]] || { req_set "${id}" rejected "Unknown setting ${key:0:40}."; return; }
    bad="$(jq -r --argjson envs "$(portal_environments)" '
        def whole($k; $lo; $hi; $n): if has($k) and ((.[$k] | type) != "number" or .[$k] != (.[$k] | floor) or .[$k] < $lo or .[$k] > $hi)
            then "\($n) must be a whole number from \($lo) to \($hi)." else empty end;
        def period: type == "string" and test("^[0-9]{1,4}[dwmy]$") and (((.[:-1] | tonumber) * ({d: 1, w: 7, m: 30, y: 365}[.[-1:]])) | . >= 7 and . <= 3650);
        (if has("siteBackups") and (.siteBackups | (. == "" or period) | not) then "Backup retention must be a period such as 5w, 3m or 1y, from 1w to 10y." else empty end),
        whole("deletedSiteBackups"; 1; 365; "Deleted-site restore window"), whole("analyticsMonths"; 0; 60; "Analytics retention"), whole("siteLogDays"; 1; 30; "Site log retention"),
        whole("siteLimit"; 1; 100; "Sites per owner"), whole("maxUploadMb"; 10; 2000; "Largest upload"), whole("snapshotRefresh"; 1; 720; "Package snapshot refresh"),
        (if has("analytics") and (.analytics | type) != "boolean" then "Analytics default must be on or off." else empty end),
        (if has("crawlers") and ((.crawlers | type) != "string" or (.crawlers as $v | ["allow", "no-training", "no-ai"] | index($v)) == null) then "Crawler policy must be allow, no-training or no-ai." else empty end),
        (if has("environments") and ((.environments | type) != "object" or any(.environments | to_entries[];
            . as $e | ($envs | map(.name) | index($e.key)) == null or ($e.value | type) != "array" or ($e.value | length) > 50
            or any($e.value[]; type != "string" or (test("^[A-Za-z0-9_.-]{1,64}$") | not))))
            then "Environment access is a list of group names per environment that has a domain." else empty end),
        (if has("archiveUnlisted") and (.archiveUnlisted | type) != "boolean" then "Archiving unlisted sites must be on or off." else empty end),
        (if has("backupPrune") and (.backupPrune | type) != "boolean" then "Deleting backups past their retention must be on or off." else empty end),
        (if has("scanEvery") and ((.scanEvery | type) != "string" or (.scanEvery as $v | ["6h", "12h", "daily", "weekly"] | index($v)) == null) then "The vulnerability scan runs every 6h, 12h, daily or weekly." else empty end)' <<<"${s}" | head -n 1)"
    [[ -z "${bad}" ]] || { req_set "${id}" rejected "${bad}"; return; }

    req_set "${id}" applying "Checking and writing the settings."
    log="/home/tappaas/logs/webhost-settings-${id}.log"
    : >"${log}"
    oa="$(hm_get '.siteDefaults.options.analytics // false')"; oc="$(hm_get '.siteDefaults.options.crawlers // "allow"')"
    backup="$(mktemp)"; tmp="$(mktemp)"
    cp -p "${HM_DECL}" "${backup}"
    jq --argjson s "${s}" '
        (if $s | has("siteLimit") then .portal.siteLimit = $s.siteLimit else . end)
        | (if $s | has("maxUploadMb") then .portal.maxUploadMb = $s.maxUploadMb else . end)
        | (if $s | has("snapshotRefresh") then .snapshotRefresh = $s.snapshotRefresh else . end)
        | (if $s | has("archiveUnlisted") then .archiveUnlisted = $s.archiveUnlisted else . end)
        | (if $s | has("backupPrune") then .retention.prune = $s.backupPrune else . end)
        | (if $s | has("analytics") then (if $s.analytics then .siteDefaults.options.analytics = true else del(.siteDefaults.options.analytics) end) else . end)
        | (if $s | has("crawlers") then (if $s.crawlers == "allow" then del(.siteDefaults.options.crawlers) else .siteDefaults.options.crawlers = $s.crawlers end) else . end)
        | (if $s | has("siteBackups") then (if $s.siteBackups == "" then del(.retention.siteBackups) else .retention.siteBackups = $s.siteBackups end) else . end)
        | (if $s | has("deletedSiteBackups") then .retention.deletedSiteBackups = $s.deletedSiteBackups else . end)
        | (if $s | has("analyticsMonths") then .retention.analyticsMonths = $s.analyticsMonths else . end)
        | (if $s | has("siteLogDays") then .retention.siteLogDays = $s.siteLogDays else . end)
        | (if $s | has("scanEvery") then (if $s.scanEvery == "daily" then del(.security.scanEvery) else .security.scanEvery = $s.scanEvery end) else . end)
        | (if ((.security // {}) == {}) then del(.security) else . end)
        | (if $s | has("environments") then reduce ($s.environments | to_entries[]) as $e (.; if ($e.value | length) == 0 then del(.environments[$e.key]) else .environments[$e.key].groups = ($e.value | unique) end) else . end)
        | (if ((.environments // {}) == {}) then del(.environments) else . end)
        | (if ((.siteDefaults.options // {}) == {}) then del(.siteDefaults.options) else . end)' "${HM_DECL}" >"${tmp}"
    if ! line="$(hm_write "${tmp}" 2>&1)"; then
        [[ -f "${HM_DECL}" ]] && cmp -s "${backup}" "${HM_DECL}" || install -m 0644 "${backup}" "${HM_DECL}"
        printf '[Error] %s\n' "${line}" >>"${log}"; portal_log "${id}" "${log}"
        rm -f "${tmp}" "${backup}"
        req_set "${id}" rejected "The settings do not validate: ${line//$'\n'/; }"; return
    fi
    jq -r -n --argjson s "${s}" --slurpfile a "${backup}" --slurpfile b "${HM_DECL}" '
        def v($d): {siteLimit: ($d.portal.siteLimit // 10), maxUploadMb: ($d.portal.maxUploadMb // 100), snapshotRefresh: ($d.snapshotRefresh // 20),
                    analytics: ($d.siteDefaults.options.analytics // false), crawlers: ($d.siteDefaults.options.crawlers // "allow"), archiveUnlisted: ($d.archiveUnlisted // false),
                    backupPrune: (($d.retention // {}) | if has("prune") then .prune else true end),
                    siteBackups: ($d.retention.siteBackups // ""), deletedSiteBackups: ($d.retention.deletedSiteBackups // 30),
                    analyticsMonths: ($d.retention.analyticsMonths // 0), siteLogDays: ($d.retention.siteLogDays // 7),
                    scanEvery: ($d.security.scanEvery // "daily"),
                    environments: (($d.environments // {}) | map_values(.groups // []))};
        v($a[0]) as $x | v($b[0]) as $y | $s | keys[] | "[Info] \(.): \($x[.]) -> \($y[.])"' >>"${log}"
    rm -f "${tmp}" "${backup}"
    na="$(hm_get '.siteDefaults.options.analytics // false')"; nc="$(hm_get '.siteDefaults.options.crawlers // "allow"')"
    portal_push_conf >>"${log}" 2>&1 || printf '[Warn] the portal will take the settings with the next sync\n' >>"${log}"
    if [[ "${oa}" != "${na}" || "${oc}" != "${nc}" ]]; then
        PORTAL_APPLY_LOG="${log}"
        failed="$(portal_defaults_apply "$([[ "${oa}" != "${na}" ]] && echo 1 || echo 0)" "$([[ "${oc}" != "${nc}" ]] && echo 1 || echo 0)")"
        [[ "${oa}" == "${na}" ]] || analytics_sync >>"${log}" 2>&1 || true
        [[ "${oc}" == "${nc}" ]] || portal_crawler_stats force >>"${log}" 2>&1 || true
    fi
    if jq -e 'has("scanEvery")' <<<"${s}" >/dev/null; then
        webhost_scan_schedule "$(hm_get '.security.scanEvery // "daily"')" >>"${log}" 2>&1 \
            || printf '[Warn] the scan schedule is applied at the next webhost update\n' >>"${log}"
    fi
    if jq -e 'has("siteBackups") and .siteBackups != ""' <<<"${s}" >/dev/null; then
        failed+="$(PORTAL_APPLY_LOG="${log}" portal_retention_apply)"
    fi
    portal_log "${id}" "${log}"
    if [[ -n "${failed// /}" ]]; then
        req_set "${id}" failed "The settings are saved, but these sites could not take the new default now: ${failed% }. They take it with their next update."; return
    fi
    msg="$(jq -r -n --argjson s "${s}" '$s | to_entries | map(
        (if .key == "siteLimit" then "sites per owner \(.value)" elif .key == "maxUploadMb" then "largest upload \(.value) MB"
         elif .key == "snapshotRefresh" then "snapshot refresh \(.value) h" elif .key == "analytics" then "analytics default \(if .value then "on" else "off" end)"
         elif .key == "crawlers" then "crawler default \(.value)" elif .key == "siteBackups" then "backups kept \(if .value == "" then "per site" else .value end)"
         elif .key == "deletedSiteBackups" then "deleted sites restorable \(.value) days" elif .key == "analyticsMonths" then "analytics \(if .value == 0 then "kept forever" else "kept \(.value) months" end)"
         elif .key == "siteLogDays" then "site logs \(.value) days" elif .key == "environments" then "environment access updated" elif .key == "backupPrune" then "delete backups past their retention \(if .value then "on" else "off" end)" else "remove unlisted sites \(if .value then "on" else "off" end)" end)) | join(", ")')"
    req_set "${id}" "done" "Saved: ${msg}."
}

# portal_health — write the health report the portal's Health page shows; the slow part (journal) is kept for 10 minutes.
portal_health() {
    local now old slow rts wanted fast out ranges mt ops pr
    now="$(date +%s)"
    old="$(webhost_sh <<<'cat /srv/webhost/portal/health.json 2>/dev/null || true')"
    slow="$(jq -c --argjson now "${now}" 'select(.slow_checked != null and ($now - .slow_checked) < 600) | {slow_checked, snapshots}' <<<"${old:-null}" 2>/dev/null || true)"
    if [[ -z "${slow}" ]]; then
        rts="$(jq -r '. as $d | [$d.sites[].runtime] | unique | map(select(. as $r | ($d.runtimes // []) | index($r))) | join(" ")' "${HM_DECL}")"
        slow="$(webhost_sh "${rts}" <<'EOF' | jq -sc --argjson now "${now}" '{slow_checked: $now, snapshots: .}' || true
D=/srv/webhost/www/snapshots
ev="$(journalctl -t tappaas-webhost --since -7d -o short-unix --no-pager 2>/dev/null | grep -E 'canary-failed|snapshot-promoted' || true)"
for rt in $1; do
    f="${D}/${rt}.lock"; lock=""; age=""
    if [[ -f "${f}" ]]; then lock="$(sed -n 's/^SNAPSHOT=//p' "${f}")"; age=$(( ($(date +%s) - $(stat -Lc %Y "${f}")) / 3600 )); fi
    prev="$(ls -1t "${D}/${rt}-"*.lock 2>/dev/null | sed -n '2s/.*-\([0-9TZ]*\)\.lock$/\1/p')"
    halt="$(cat "${D}/${rt}.halt" 2>/dev/null || true)"
    last="$(grep -E "(canary-failed|snapshot-promoted) runtime=${rt}( |\$)" <<<"${ev}" | tail -n 1 || true)"
    jq -n -c --arg rt "${rt}" --arg lock "${lock}" --arg age "${age}" --arg prev "${prev}" --arg halt "${halt}" --arg last "${last}" '
        {runtime: $rt, lock: $lock, age_hours: ($age | tonumber? // null), previous: $prev,
         halted: (if $halt == "" then null else ($halt | split(" ")) as $h | {snapshot: $h[0], site: ($h[1] // "")} end),
         canary: (if $last == "" then {state: "none"} else {state: (if ($last | test("canary-failed")) then "failed" else "promoted" end),
                  snapshot: ($last | capture("snapshot=(?<s>[0-9TZ]+)").s? // ""), at: (($last | split(" ")[0] | tonumber? // 0) | floor)} end)}'
done
EOF
)" || slow=""
        [[ -n "${slow}" ]] || slow='{"slow_checked": null, "snapshots": []}'
    fi
    wanted="$(jq '.siteDefaults as $d | [.sites[] | ($d * .) | .options.analytics // false] | any' "${HM_DECL}")"
    fast="$(webhost_sh "${wanted}" <<'EOF' || true
timer="$(systemctl is-active tappaas-webhost-mirror.timer 2>/dev/null || true)"
sv="$(systemctl show tappaas-webhost-mirror.service -p Result -p ExecMainExitTimestamp 2>/dev/null || true)"
result="$(sed -n 's/^Result=//p' <<<"${sv}")"; ts="$(sed -n 's/^ExecMainExitTimestamp=//p' <<<"${sv}")"
last=""; [[ -n "${ts}" ]] && last="$(date -d "${ts}" +%s 2>/dev/null || true)"
sources="$(grep -c . /etc/webhost/mirrors.list 2>/dev/null || true)"
blocked="$(ls /srv/webhost/inspect/*.json >/dev/null 2>&1 && jq -rs '[.[] | select(.verdict == "block")] | length' /srv/webhost/inspect/*.json 2>/dev/null || echo 0)"
svc="$(systemctl is-active webhost-analytics.service 2>/dev/null || true)"
hb=false; curl -fsS --max-time 3 -o /dev/null http://127.0.0.1:3000/api/heartbeat 2>/dev/null && hb=true
reqs="$(find /srv/webhost/portal/requests -maxdepth 1 -name '*.json' -mtime -7 -print0 2>/dev/null | xargs -0 -r jq -c '{s: .status, c: .created}' 2>/dev/null \
    | jq -sc '{waiting: [.[] | select(.s == "new")] | length, failed: [.[] | select(.s == "failed")] | length, waiting_oldest: ([.[] | select(.s == "new") | .c] | min)}')"
up="$(du -sk /srv/webhost/portal/uploads 2>/dev/null | cut -f1 || true)"
read -r dt da < <(df -Pk / | awk 'NR == 2 {print $2, $4}')
jq -n -c --arg timer "${timer}" --arg result "${result}" --arg last "${last}" --arg sources "${sources:-0}" --arg blocked "${blocked:-0}" \
    --arg svc "${svc}" --argjson hb "${hb}" --argjson wanted "$1" --argjson reqs "${reqs:-null}" --arg up "${up:-0}" --arg dt "${dt:-0}" --arg da "${da:-0}" '
    {mirror: {timer: $timer, result: (if $result == "" then null else $result end), last_run: ($last | tonumber? // null), sources: ($sources | tonumber? // 0), blocked: ($blocked | tonumber? // 0)},
     analytics: {wanted: $wanted, service: $svc, heartbeat: $hb},
     portal: (($reqs // {waiting: 0, failed: 0, waiting_oldest: null}) + {uploads_kb: ($up | tonumber? // 0), disk: {total_kb: ($dt | tonumber? // 0), avail_kb: ($da | tonumber? // 0)}})}'
EOF
)"
    [[ -n "${fast}" ]] || fast='{}'
    ranges="${CRAWLER_RANGES:-}"
    mt=null; ops=0
    if [[ -f "${ranges}" ]]; then
        mt="$(stat -c %Y "${ranges}")"
        ops="$(jq '[(.ranges // {}) | to_entries[] | select(.value | length > 0)] | length' "${ranges}" 2>/dev/null || echo 0)"
    fi
    pr="$(backups_prune_summary 2>/dev/null || true)"; [[ -n "${pr}" ]] || pr=null
    out="$(jq -c -n --argjson now "${now}" --argjson slow "${slow}" --argjson fast "${fast}" --argjson mt "${mt}" --argjson ops "${ops}" \
        --argjson refresh "$(hm_get '.snapshotRefresh // 20')" --argjson pr "${pr}" \
        '$slow + $fast + {checked: $now, refresh_hours: $refresh, crawlers: {file_mtime: $mt, operators: $ops}, prune: $pr}')"
    webhost_sh "${out}" <<'EOF'
f=/srv/webhost/portal/health.json
printf '%s\n' "$1" > "${f}.new" && chmod 0644 "${f}.new" && mv "${f}.new" "${f}"
EOF
}

# portal_checks — the slow reads for the portal, apart from its requests (webhost-portal-checks.timer):
# crawler statistics from every site's log and the platform settings checklist of every running site.
portal_checks() {
    exec 9>"${XDG_RUNTIME_DIR:-/tmp}/webhost-portal-checks.lock"
    flock -n 9 || return 0
    portal_crawler_stats
    portal_baseline
}

portal_sync() {
    exec 8>"${XDG_RUNTIME_DIR:-/tmp}/webhost-portal-sync.lock"
    flock -n 8 || return 0
    local key settings reqs id req kind user groups rc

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
        user="$(jq -r '.user // ""' <<<"${req}")"
        groups="$(portal_user_groups "${user}")"; rc=$?
        case "${rc}" in
            0) req="$(jq -c --argjson g "${groups}" '.groups = $g' <<<"${req}")" ;;
            2) req_set "${id}" rejected "Unknown user."; continue ;;
            *) warn "portal: Authentik could not be asked who ${user} is; request ${id} waits for the next sync"; continue ;;
        esac
        # In a subshell: a request that fails unexpectedly is marked failed and the others go on.
        (
            case "${kind}" in
                create) portal_create "${id}" "${req}" ;;
                delete) portal_delete "${id}" "${req}" ;;
                token)  portal_token "${id}" "${req}" ;;
                analytics) portal_analytics "${id}" "${req}" ;;
                crawlers) portal_crawlers "${id}" "${req}" ;;
                dbinit) portal_dbinit "${id}" "${req}" ;;
                restore) portal_restore "${id}" "${req}" ;;
                webhost-settings) portal_webhost_settings "${id}" "${req}" ;;
                backup-delete) portal_backup_delete "${id}" "${req}" ;;
                *) req_set "${id}" rejected "Unknown request." ;;
            esac
        ) || req_set "${id}" failed "The request could not be processed. Nothing else is affected; an installer can see why in the sync's log (journalctl --user -u webhost-portal-sync)."
    done <<<"${reqs}"

    if [[ -n "${reqs}" ]]; then portal_backups force; else portal_backups; fi
    [[ -z "${reqs}" ]] || webhost_sh "$(portal_sites)" <<'EOF'
printf '%s\n' "$1" > /srv/webhost/portal/sites.json.new && chmod 0644 /srv/webhost/portal/sites.json.new \
    && mv /srv/webhost/portal/sites.json.new /srv/webhost/portal/sites.json
EOF
    portal_health || warn "portal: the health report could not be written"
}
