#!/usr/bin/env bash
#
# lib/backups.sh — clean-up of the webhost sites' backups by retention (SPEC D28).
# `backups_plan` says what would go; `backups_apply` does it. Only backups of
# webhost guests (declared sites, canaries, deleted-site records) inside
# siteVmidRange are ever touched, and the newest MIN_KEEP of each stay (canaries,
# whose backups are off, keep none).
# Source from webhost-manager after lib/webhost.sh (needs site_backups, backup_store).
#
# shellcheck disable=SC2148

readonly BACKUPS_MIN_KEEP=1
readonly BACKUPS_PLAN_TTL=$((6 * 3600))
BACKUPS_CACHE="${BACKUPS_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/webhost/backups-plan.json}"

# backups_period_days <period> — days of a period such as 5w, 3m or 1y (m = 30 d, y = 365 d); fails on anything else.
backups_period_days() {
    [[ "$1" =~ ^([0-9]{1,4})([dwmy])$ ]] || return 1
    local n="${BASH_REMATCH[1]}" u="${BASH_REMATCH[2]}"
    [[ $((10#${n})) -gt 0 ]] || return 1
    case "${u}" in d) echo $((10#${n})) ;; w) echo $((10#${n} * 7)) ;; m) echo $((10#${n} * 30)) ;; y) echo $((10#${n} * 365)) ;; esac
}

# backups_prune_enabled — retention.prune of the declaration (default true).
backups_prune_enabled() {
    jq -r '(.retention // {}) | if has("prune") then (.prune | tostring) else "true" end' "${HM_DECL}"
}

# backups_vmid_in_range <vmid>
backups_vmid_in_range() {
    [[ "$1" =~ ^[0-9]+$ ]] && [[ "$1" -ge "${WEBHOST_VMID_MIN}" && "$1" -le "${WEBHOST_VMID_MAX}" ]]
}

# backups_live_sites — "<name> <vmid> <site|canary>" for each declared site and canary with a guest in the VMID range.
backups_live_sites() {
    local s v f
    for s in $(declared_sites); do
        v="$(jq -r '.vmid // empty' "${WEBHOST_CONFIG_DIR}/${s}.json" 2>/dev/null || true)"
        backups_vmid_in_range "${v}" && echo "${s} ${v} site"
    done
    for f in "${WEBHOST_CONFIG_DIR}"/canary-*.json; do
        [[ -f "${f}" ]] || continue
        v="$(jq -r '.vmid // empty' "${f}" 2>/dev/null || true)"
        backups_vmid_in_range "${v}" && echo "$(basename "${f}" .json) ${v} canary"
    done
    return 0
}

# backups_keep <site> — restore points that always stay: none for a canary whose backups are off, else MIN_KEEP.
backups_keep() {
    if [[ "$1" == canary-* ]] && [[ "$(jq -r '.backup.enabled != false' "${WEBHOST_CONFIG_DIR}/$1.json" 2>/dev/null)" == false ]]; then
        echo 0
    else
        echo "${BACKUPS_MIN_KEEP}"
    fi
}

# backups_site_retention <site> — the period that applies: the declaration's, else the backup policy's.
backups_site_retention() {
    local r
    r="$(jq -r '.retention.siteBackups // empty' "${HM_DECL}")"
    [[ -n "${r}" ]] || r="$(backup-manager resolve "$1" 2>/dev/null | jq -r '.retention // empty' 2>/dev/null || true)"
    printf '%s' "${r}"
}

# backups_cluster_has_vmid <vmid> — a guest with that VMID exists now; an unreadable cluster counts as yes.
backups_cluster_has_vmid() {
    local ids
    if [[ -z "${BACKUPS_CLUSTER_IDS:-}" ]]; then
        ids="$(ssh -n "${WEBHOST_SSH_OPTS[@]}" "root@${WEBHOST_NODE}" "pvesh get /cluster/resources --type vm --output-format json" 2>/dev/null \
            | jq -c '[.[].vmid]' 2>/dev/null)" || ids=""
        [[ -n "${ids}" ]] || return 0
        BACKUPS_CLUSTER_IDS="${ids}"
    fi
    jq -e --argjson v "$1" 'index($v) != null' <<<"${BACKUPS_CLUSTER_IDS}" >/dev/null
}

# backups_owned_vmid <vmid> — the VMID belongs to a declared site, a canary or a deleted-site record.
backups_owned_vmid() {
    local f
    backups_vmid_in_range "$1" || return 1
    backups_live_sites | awk -v v="$1" '$2 == v {f = 1} END {exit !f}' && return 0
    for f in "${WEBHOST_DELETED}"/*.json; do
        [[ -f "${f}" ]] && jq -e --argjson v "$1" '.vmid == $v' "${f}" >/dev/null 2>&1 && return 0
    done
    return 1
}

# backups_plan — JSON list of what clean-up would do: {action: delete, site, kind, vmid, volid, time, size, age_days, retention, reason}
# per expired backup, {action: purge, site, vmid, deleted, age_days, backups, size, reason} per deleted site past its window.
backups_plan() {
    local now="${BACKUPS_NOW:-$(date +%s)}" out='[]' s v kind ret days win rec name dv dt age taken live_ids
    BACKUPS_CLUSTER_IDS=""
    live_ids="$(backups_live_sites)"
    while read -r s v kind; do
        [[ -n "${s}" ]] || continue
        if [[ "$(backups_keep "${s}")" == 0 ]]; then
            out="$(jq -c --argjson b "$(site_backups "${v}")" --arg s "${s}" --argjson v "${v}" --argjson now "${now}" '
                . + ($b | map({action: "delete", site: $s, kind: "canary", vmid: $v, volid, time, size, age_days: ((($now - .time) / 86400) | floor),
                               retention: "none", reason: "canaries are not backed up"}))' <<<"${out}")"
            continue
        fi
        ret="$(backups_site_retention "${s}")"
        if ! days="$(backups_period_days "${ret}")"; then warn "backups: no usable retention for ${s} (${ret:-none}); nothing planned"; continue; fi
        out="$(jq -c --argjson b "$(site_backups "${v}")" --arg s "${s}" --argjson v "${v}" --arg kind "${kind}" --arg ret "${ret}" \
            --argjson days "${days}" --argjson now "${now}" --argjson keep "${BACKUPS_MIN_KEEP}" '
            . + ($b | sort_by(-.time) | .[$keep:] | map(select(($now - .time) > $days * 86400))
                 | map({action: "delete", site: $s, kind: $kind, vmid: $v, volid, time, size, age_days: ((($now - .time) / 86400) | floor),
                        retention: $ret, reason: "older than \($ret)"}))' <<<"${out}")"
    done <<<"${live_ids}"

    win="$(jq -r '.retention.deletedSiteBackups // 30' "${HM_DECL}")"
    for rec in "${WEBHOST_DELETED}"/*.json; do
        [[ -f "${rec}" ]] || continue
        name="$(basename "${rec}" .json)"
        dv="$(jq -r '.vmid // empty' "${rec}")"; dt="$(jq -r '.deleted // empty' "${rec}")"
        backups_vmid_in_range "${dv}" || continue
        taken="$(date -d "${dt}" +%s 2>/dev/null)" || continue
        age=$(((now - taken) / 86400))
        [[ $((now - taken)) -gt $((win * 86400)) ]] || continue
        awk -v v="${dv}" '$2 == v {f = 1} END {exit f}' <<<"${live_ids}" || continue
        [[ -z "$(declared_sites | grep -Fx "${name}" || true)" ]] || continue
        ! backups_cluster_has_vmid "${dv}" || continue
        out="$(jq -c --argjson b "$(site_backups "${dv}")" --arg s "${name}" --argjson v "${dv}" --arg d "${dt}" --argjson age "${age}" --argjson win "${win}" '
            . + [{action: "purge", site: $s, vmid: $v, deleted: $d, age_days: $age, backups: ($b | length), size: ([$b[].size // 0] | add // 0),
                  reason: "deleted \($age) days ago; restorable for \($win)"}]' <<<"${out}")"
    done
    printf '%s\n' "${out}"
}

# backups_totals — the plan on stdin: {backups, size, sites, purges}.
backups_totals() {
    jq -c '{backups: ([.[] | select(.action == "delete")] | length), size: ([.[] | select(.action == "delete") | .size // 0] | add // 0),
            sites: ([.[] | select(.action == "delete") | .site] | unique | length), purges: ([.[] | select(.action == "purge")] | length)}'
}

# backups_log <line> — the system journal, and BACKUPS_LOG when set.
backups_log() {
    logger -t tappaas-webhost -p user.notice "$1" 2>/dev/null || true
    [[ -z "${BACKUPS_LOG:-}" ]] || printf '%s\n' "$1" >>"${BACKUPS_LOG}"
}

# backups_delete_one <site> <vmid> <volid> — one restore point, after checking it is a webhost guest's and not among the newest.
backups_delete_one() {
    local site="$1" vmid="$2" volid="$3" list pos t age
    if [[ ! "${volid}" =~ ^([A-Za-z0-9_.-]+):backup/ct/([0-9]+)/[0-9TZ:-]+$ ]] || [[ "${BASH_REMATCH[2]}" != "${vmid}" || "${BASH_REMATCH[1]}" != "$(backup_store)" ]]; then
        warn "backups: refused ${volid} (not a container backup of ${vmid} on the backup storage)"; return 1
    fi
    if ! backups_owned_vmid "${vmid}"; then warn "backups: refused ${volid} (VMID ${vmid} is not a webhost guest)"; return 1; fi
    list="$(site_backups "${vmid}")"
    pos="$(jq -r --arg v "${volid}" 'map(.volid) | index($v) // empty' <<<"${list}")"
    if [[ -z "${pos}" || "${pos}" -lt "$(backups_keep "${site}")" ]]; then warn "backups: refused ${volid} (unknown or among the newest kept)"; return 1; fi
    t="$(jq -r --arg v "${volid}" '.[] | select(.volid == $v) | .time' <<<"${list}")"
    age=$(((${BACKUPS_NOW:-$(date +%s)} - t) / 86400))
    ssh -n "${WEBHOST_SSH_OPTS[@]}" "root@${WEBHOST_NODE}" "pvesm free '${volid}'" >/dev/null 2>&1 || { warn "backups: could not delete ${volid}"; return 1; }
    backups_log "backup-pruned site=${site} vmid=${vmid} volid=${volid} age=${age}d"
}

# backups_purge_one <site> <vmid> — a deleted site's restore points, when its window is over and the VMID is free.
backups_purge_one() {
    local site="$1" vmid="$2" rec="${WEBHOST_DELETED}/$1.json" win dt
    [[ -f "${rec}" ]] && [[ "$(jq -r '.vmid // empty' "${rec}")" == "${vmid}" ]] && backups_vmid_in_range "${vmid}" || { warn "backups: refused purge of ${vmid} (no record of ${site})"; return 1; }
    win="$(jq -r '.retention.deletedSiteBackups // 30' "${HM_DECL}")"; dt="$(jq -r '.deleted // empty' "${rec}")"
    if ! date -d "${dt}" +%s >/dev/null 2>&1 || [[ $((${BACKUPS_NOW:-$(date +%s)} - $(date -d "${dt}" +%s))) -le $((win * 86400)) ]]; then
        warn "backups: refused purge of ${vmid} (still inside its window)"; return 1
    fi
    if backups_live_sites | awk -v v="${vmid}" '$2 == v {f = 1} END {exit !f}' || declared_sites | grep -Fqx "${site}" || BACKUPS_CLUSTER_IDS="" backups_cluster_has_vmid "${vmid}"; then
        warn "backups: refused purge of ${vmid} (a guest or a declared site uses it)"; return 1
    fi
    backup-manager purge "${vmid}" --yes >/dev/null 2>&1 || { warn "backups: purge of ${vmid} failed"; return 1; }
    rm -f "${rec}"
    declare -F mirrors_sync >/dev/null && mirrors_sync >/dev/null 2>&1 || true
    backups_log "backup-purged site=${site} vmid=${vmid} deleted=${dt}"
}

# backups_apply <plan> — carry out the plan's actions; prints "<done> <failed>". Every action is checked again.
backups_apply() {
    local a ok=0 bad=0 act site vmid
    while read -r a; do
        [[ -n "${a}" ]] || continue
        act="$(jq -r .action <<<"${a}")"; site="$(jq -r .site <<<"${a}")"; vmid="$(jq -r .vmid <<<"${a}")"
        case "${act}" in
            delete) if backups_delete_one "${site}" "${vmid}" "$(jq -r .volid <<<"${a}")"; then ok=$((ok + 1)); else bad=$((bad + 1)); fi ;;
            purge)  if backups_purge_one "${site}" "${vmid}"; then ok=$((ok + 1)); else bad=$((bad + 1)); fi ;;
            *) bad=$((bad + 1)) ;;
        esac
    done < <(jq -c '.[]' <<<"$1")
    rm -f "${BACKUPS_CACHE}"
    echo "${ok} ${bad}"
    [[ "${bad}" -eq 0 ]]
}

# backups_prune_summary — what the next clean-up would do, for the health report; the plan is kept for 6 hours.
backups_prune_summary() {
    local plan now enabled
    now="$(date +%s)"
    if [[ -f "${BACKUPS_CACHE}" && $((now - $(stat -c %Y "${BACKUPS_CACHE}"))) -lt ${BACKUPS_PLAN_TTL} ]]; then
        plan="$(cat "${BACKUPS_CACHE}")"
    else
        plan="$(backups_plan)" || return 0
        install -d -m 0700 "$(dirname "${BACKUPS_CACHE}")"
        printf '%s\n' "${plan}" >"${BACKUPS_CACHE}"
    fi
    enabled="$(backups_prune_enabled)"
    jq -c --argjson e "${enabled}" --argjson t "$(backups_totals <<<"${plan}")" --arg c "$(stat -c %Y "${BACKUPS_CACHE}")" '$t + {enabled: $e, checked: ($c | tonumber)}' <<<"null"
}

# backups_report <plan> <json 0|1> <applied 0|1> — the plan as a table (or JSON).
backups_report() {
    local plan="$1" t
    t="$(backups_totals <<<"${plan}")"
    if [[ "$2" -eq 1 ]]; then
        jq -n --argjson p "${plan}" --argjson t "${t}" --argjson prune "$(backups_prune_enabled)" --argjson ap "$3" '{prune: $prune, applied: ($ap == 1), actions: $p, totals: $t}'
        return
    fi
    if jq -e 'any(.[]; .action == "delete")' <<<"${plan}" >/dev/null; then
        { echo "SITE	VMID	BACKUP	AGE	REASON"
          jq -r '.[] | select(.action == "delete") | [.site, .vmid, (.time | strftime("%Y-%m-%d %H:%MZ")), "\(.age_days) d", .reason] | @tsv' <<<"${plan}"; } | column -t -s $'\t'
    else echo "No backup is past its retention."; fi
    if jq -e 'any(.[]; .action == "purge")' <<<"${plan}" >/dev/null; then
        echo; echo "Deleted sites to purge:"
        { echo "SITE	VMID	DELETED	BACKUPS	REASON"
          jq -r '.[] | select(.action == "purge") | [.site, .vmid, .deleted, .backups, .reason] | @tsv' <<<"${plan}"; } | column -t -s $'\t'
    fi
    echo; jq -r 'def n($k; $one; $many): "\(.[$k]) \(if .[$k] == 1 then $one else $many end)";
        "Total: \(n("backups"; "backup"; "backups")) (\((.size / 1073741824 * 10 | round) / 10) GB) from \(n("sites"; "site"; "sites")); \(n("purges"; "deleted site"; "deleted sites")) purged."' <<<"${t}"
}
