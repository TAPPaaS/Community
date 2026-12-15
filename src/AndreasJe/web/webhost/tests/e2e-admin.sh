#!/usr/bin/env bash
#
# tests/e2e-admin.sh — the portal's administration requests on a live cluster.
# It writes `webhost-settings` requests as the portal does and runs `webhost-manager
# portal sync`: a non-installer and out-of-range values are rejected and change
# nothing; a valid change reaches the manager declaration and portal.json; the
# health report is written. The settings are put back at the end.
#
# Usage: tests/e2e-admin.sh [log-dir]

# shellcheck disable=SC2319  # $? after [[ ]] is the check's result, on purpose
set -uo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
LOGS="${1:-$(mktemp -d)}"
mkdir -p "${LOGS}"
CFG=/home/tappaas/config
M="${ROOT}/manager/webhost-manager/webhost-manager"
# shellcheck source=_identities.sh
. "${ROOT}/tests/_identities.sh"
# The same lookup as the module's own (lib/common.sh), so the tests use its names.
BASE="$(WEBHOST_CONFIG_DIR="${CFG}" INSTANCE=webhost bash -c '. "$1/lib/common.sh" && webhost_base_domain' _ "${ROOT}")"
[[ -n "${BASE}" ]] || { echo "no base domain: neither the webhost's environment nor the default one has domains.primary" >&2; exit 2; }
PASS=0
FAIL=0

# shellcheck source=/dev/null
. /home/tappaas/bin/common-install-routines.sh
export WEBHOST_CONFIG_DIR="${CFG}"
# shellcheck source=../lib/common.sh
. "${ROOT}/lib/common.sh"
# shellcheck source=../lib/validate.sh
. "${ROOT}/lib/validate.sh"
# shellcheck source=../lib/webhost.sh
. "${ROOT}/lib/webhost.sh"
error() { :; }
webhost_locate

hex6() { printf '%06x' $(( (RANDOM << 9 ^ RANDOM) & 0xffffff )); }
res() { if [[ "$2" == 0 ]]; then printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); else printf '  FAIL: %s%s\n' "$1" "${3:+ ($3)}"; FAIL=$((FAIL + 1)); fi; }

# package <name> <file=content>... — a .tgz in the log dir.
package() {
    local name="$1" d="${LOGS}/pkg-$1" kv; shift
    rm -rf "${d}"; mkdir -p "${d}/site"
    for kv in "$@"; do mkdir -p "$(dirname "${d}/site/${kv%%=*}")"; printf '%s' "${kv#*=}" >"${d}/site/${kv%%=*}"; done
    tar -C "${d}" -czf "${LOGS}/${name}.tgz" site
}
# upload <site> <package> — as the portal saves it.
upload() {
    local f
    f="$(date -u +%Y%m%dT%H%M%SZ)-$(hex6).tgz"
    pct_push "${WEBHOST_NODE}" "${WEBHOST_VMID}" "${LOGS}/$2.tgz" "/srv/webhost/portal/uploads/$1/${f}" 0660
    webhost_sh "$1" <<'EOF'
chown -R webhost-portal:webhost-upload "/srv/webhost/portal/uploads/$1"; chmod 2770 "/srv/webhost/portal/uploads/$1"
EOF
}
# request <json> — prints the request id.
request() {
    local id
    id="$(date -u +%Y%m%dT%H%M%SZ)-$(hex6)"
    webhost_sh "${id}" "$(jq -c --arg id "${id}" '. + {id: $id, status: "new", created: (now | todate)}' <<<"$1")" <<'EOF'
printf '%s\n' "$2" > "/srv/webhost/portal/requests/$1.json"; chown webhost-portal:webhost-portal "/srv/webhost/portal/requests/$1.json"
EOF
    echo "${id}" >>"${LOGS}/requests"
    echo "${id}"
}
status() { webhost_sh "$1" <<'EOF'
jq -r '.status + " " + (.message // "")' "/srv/webhost/portal/requests/$1.json"
EOF
}
# settle <request-id> [log] — run the sync until the request has an outcome. The
# portal's own timer may take the request first, so one sync is not enough.
settle() {
    local _ st
    for _ in $(seq 1 120); do
        "${M}" portal sync >>"${2:-${LOGS}/sync.log}" 2>&1 || true
        st="$(status "$1" | cut -d' ' -f1)"
        case "${st}" in new|checking|inspecting|creating|applying|restoring|deleting|"") sleep 5 ;; *) return 0 ;; esac
    done
    return 1
}
served_body() { local v n; v="$(jq -r .vmid "${CFG}/$1.json")"; n="$(resolve_lxc_node "${v}")"; ssh -o BatchMode=yes "root@${n}" "pct exec ${v} -- curl -s http://127.0.0.1/"; }
sync() { "${M}" portal sync >>"${LOGS}/sync.log" 2>&1; }
create() { jq -nc --arg s "$1" --arg t "$2" --arg rt "$3" --arg d "$1.${BASE}" --arg u "$4" \
    '{kind: "create", user: $u, groups: ["webhost"], site: $s, template: $t, runtime: $rt, domain: $d, public: false, source: {upload: true}}'; }

DECL="${CFG}/declarations/webhost/webhost-manager.json"
before="$(jq -c '{portal, snapshotRefresh, prune, siteDefaults}' "${DECL}")"
restore() { jq -c '.portal = $b.portal | .snapshotRefresh = $b.snapshotRefresh | .archiveUnlisted = $b.archiveUnlisted | .siteDefaults = $b.siteDefaults' --argjson b "${before}" "${DECL}" >"${LOGS}/restore.json" \
    && "${M}" validate >/dev/null 2>&1 && install -m 0644 "${LOGS}/restore.json" "${DECL}"; sync; }
trap 'restore; identities_done' EXIT
settings() { jq -nc --arg u "$1" --argjson g "$2" --argjson s "$3" '{kind: "webhost-settings", user: $u, groups: $g, settings: $s}'; }
portal_conf() { webhost_sh "$1" <<'EOF'
jq -r "$1" /etc/webhost/portal.json
EOF
}

echo "refusals change nothing"
id="$(request "$(settings ann '["webhost"]' '{"siteLimit": 55}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == rejected*installer* ]]; res "a non-installer is rejected" $? "${st}"
id="$(request "$(settings ann '["installer"]' '{"siteLimit": 56}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == rejected*installer* && "$(jq -r '.portal.siteLimit // 10' "${DECL}")" != 56 ]]
res "a site owner whose request claims the installer group is rejected: groups come from Authentik" $? "${st}"
id="$(request "$(settings mallory '["installer"]' '{"siteLimit": 57}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == rejected*"Unknown user"* ]]; res "a request from a user Authentik does not know is rejected" $? "${st}"
id="$(request "$(settings root '["installer"]' '{"siteLimit": 500}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == rejected*"Sites per owner"* ]]; res "an out-of-range value is rejected" $? "${st}"
id="$(request "$(settings root '["installer"]' '{"nope": 1}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == rejected*"Unknown setting"* ]]; res "an unknown setting is rejected" $? "${st}"
[[ "$(jq -c '{portal, snapshotRefresh, prune, siteDefaults}' "${DECL}")" == "${before}" ]]; res "the declaration is unchanged" $?

echo "a valid change"
id="$(request "$(settings root '["installer"]' '{"siteLimit": 11, "maxUploadMb": 150, "snapshotRefresh": 22}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == done* ]]; res "the change is done" $? "${st}"
[[ "$(jq -r '[.portal.siteLimit, .portal.maxUploadMb, .snapshotRefresh] | join(",")' "${DECL}")" == 11,150,22 ]]; res "it is in the manager declaration" $?
"${M}" validate >/dev/null 2>&1; res "the declaration still validates" $?
[[ "$(portal_conf '[.site_limit, .max_upload_mb, .snapshot_refresh] | join(",")')" == 11,150,22 ]]; res "the portal has the new values" $?

echo "the scan schedule"
scan0="$(jq -r '.security.scanEvery // "daily"' "${DECL}")"
timer_cal() { webhost_sh <<<'systemctl show tappaas-webhost-rescan.timer -p TimersCalendar --value'; }
id="$(request "$(settings root '["installer"]' '{"scanEvery": "6h"}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == done* ]]; res "the change is done" $? "${st}"
[[ "$(jq -r '.security.scanEvery' "${DECL}")" == 6h ]]; res "it is in the manager declaration" $?
"${M}" validate >/dev/null 2>&1; res "the declaration still validates" $?
[[ "$(portal_conf '.security.scan_every')" == 6h ]]; res "the portal has it" $?
cal="$(timer_cal)"; [[ "${cal}" == *"05/6:30:00"* ]]; res "the scan timer in the container follows it at once" $? "${cal}"
id="$(request "$(settings root '["installer"]' '{"scanEvery": "hourly"}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == rejected* && "$(jq -r '.security.scanEvery' "${DECL}")" == 6h ]]; res "an unknown schedule is refused" $? "${st}"
id="$(request "$(settings root '["installer"]' "{\"scanEvery\": \"${scan0}\"}")")"
settle "${id}"
cal="$(timer_cal)"
want="$(case "${scan0}" in 6h) echo '05/6:30:00' ;; 12h) echo '05/12:30:00' ;; weekly) echo 'Mon *-*-* 05:30:00' ;; *) echo '*-*-* 05:30:00' ;; esac)"
[[ "$(jq -r '.security.scanEvery // "daily"' "${DECL}")" == "${scan0}" && "${cal}" == *"${want}"* ]]; res "the schedule it had is put back" $? "${cal}"

echo "health report"
sync
[[ "$(webhost_sh <<'EOF'
jq -r '[.checked, (.snapshots | type), .mirror.timer, .crawlers.operators] | map(tostring) | join(" ")' /srv/webhost/portal/health.json
EOF
)" =~ ^[0-9]+\ array\ [a-z]+\ [0-9]+$ ]]; res "health.json is written with its sections" $?
[[ "$(webhost_sh <<'EOF'
stat -c %a /srv/webhost/portal/health.json
EOF
)" == 644 ]]; res "health.json is readable by the portal" $?

# Only this run's requests: the portal's own history stays.
webhost_sh "$(tr '\n' ' ' <"${LOGS}/requests")" <<'EOF'
for id in $1; do rm -f "/srv/webhost/portal/requests/${id}.json"; done
EOF

echo ""
echo "e2e-admin: ${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" -eq 0 ]]
