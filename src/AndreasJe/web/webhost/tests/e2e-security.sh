#!/usr/bin/env bash
#
# tests/e2e-security.sh — the scan, the SBOM, the platform checklist and the real site state on a
# live cluster, with one throwaway PHP site (ps-sec) created through the portal's request path.
# It checks: the scan runs after a publish without waiting for its schedule; the SBOM lists a PHP
# library copied into the code, a Composer package without a lockfile and a browser library loaded
# from a CDN; a browser library finding only warns; a new release replaces the result; the
# checklist reports a setting that is off and sees it back; a stopped guest shows as stopped and
# one started outside resume as live and still marked suspended.
# Assertions rest on what is found locally (the SBOM, RetireJS's database), not on osv.dev.
#
# Usage: tests/e2e-security.sh [log-dir]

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
S=ps-sec
[[ ! -f "${CFG}/${S}.json" ]] || { echo "${S} already exists — delete it first"; exit 2; }
in_webhost() { webhost_sh "$@"; }
vulns() { in_webhost "$1" <<'EOF'
jq -r "$1" /srv/webhost/inspect/ps-sec.vulns.json 2>/dev/null
EOF
}
sbom() { in_webhost <<'EOF'
jq -r '[.components[] | "\(.name)@\(.version // "-") \(.properties[0].value)"] | sort | join(",")' /srv/webhost/inspect/ps-sec.sbom.json 2>/dev/null
EOF
}
# wait_for <seconds> <command...> — until the command succeeds.
wait_for() { local n="$1" _; shift; for _ in $(seq 1 $((n / 5))); do "$@" && return 0; sleep 5; done; return 1; }
site_exec() { local v n; v="$(jq -r .vmid "${CFG}/${S}.json")"; n="$(resolve_lxc_node "${v}")"; ssh -n -o BatchMode=yes "root@${n}" "pct $1 ${v} ${2:-}"; }
portal_json() { in_webhost "$1" "$2" <<'EOF'
jq -r "$2" "/srv/webhost/portal/$1" 2>/dev/null
EOF
}
# The portal's own timer may hold the sync lock, in which case a sync returns at once: wait for the outcome.
rechecked() { "${M}" portal checks >>"${LOGS}/checks.log" 2>&1; [[ "$(in_webhost <<<'stat -c %Y /srv/webhost/portal/baseline.json')" -gt 1000 ]]; }
recheck() { in_webhost <<'EOF'
touch -d @0 /srv/webhost/portal/baseline.json
EOF
wait_for 180 rechecked; }
release() {   # release <name> <jquery version>
    package "$1" 'public/index.php=<?php echo "ok";' \
        "public/page.html=<script src=\"https://cdnjs.cloudflare.com/ajax/libs/jquery/$2/jquery.min.js\"></script>" \
        "email/PHPMailer.php=<?php class PHPMailer { const VERSION = '6.9.1'; }" \
        'vendor/composer/installed.json={"packages": [{"name": "psr/log", "version": "3.0.0"}]}'
}

echo "create a PHP site whose release has dependencies but no lockfile"
release v1 2.1.3
upload "${S}" v1
id="$(request "$(jq -nc --arg s "${S}" --arg d "${S}.${BASE}" '{kind: "create", user: "ann", groups: ["webhost"], site: $s, template: "php-app", runtime: "php", domain: $d, public: false, source: {upload: true}}')")"
settle "${id}"
st="$(status "${id}")"; [[ "${st}" == live* ]]; res "the site goes live" $? "${st}"

echo "the scan and the SBOM"
has_scan() { [[ "$(vulns .scanned)" == true ]]; }
wait_for 180 has_scan; res "the release is scanned after the publish, without waiting for the schedule" $?
sb="$(sbom)"
[[ "${sb}" == *"phpmailer/phpmailer@6.9.1 version-in-code"* ]]; res "the SBOM lists the PHP library copied into the code" $? "${sb}"
[[ "${sb}" == *"psr/log@3.0.0 composer-installed"* ]]; res "the SBOM lists Composer's package without a lockfile" $?
[[ "${sb}" == *"jquery@2.1.3 retirejs"* ]]; res "the SBOM lists the browser library loaded from a CDN" $?
[[ "$(vulns '[.findings[] | select(.package == "jquery" and .rule == "vulnerable-browser-library") | .level] | unique | join(",")')" == warn ]]
res "the old jQuery is a finding, and only warns" $?
[[ "$(vulns .critical)" == 0 ]]; res "nothing counts as critical" $?
in_webhost <<'EOF'
runuser -u webhost-portal -- test -r /srv/webhost/inspect/ps-sec.sbom.json
EOF
res "the portal can read the SBOM it offers for download" $?
# The portal's download handler, as the portal's user, without the sign-in in front of it.
dl="$(in_webhost <<'EOF'
runuser -u webhost-portal -- python3 - <<'PY'
import json, sys
sys.path.insert(0, "/usr/local/lib/webhost-portal")
import portal_security
class H:
    def site(self, who, name): return {"name": name}
    def fail(self, code, *a, **k): print("fail", code)
    def send(self, code, data, ctype, headers=None):
        print(code, ctype, json.loads(data)["bomFormat"], (headers or {}).get("Content-Disposition", ""))
portal_security.sbom(H(), {}, "ps-sec")
PY
EOF
)"
[[ "${dl}" == "200 application/vnd.cyclonedx+json CycloneDX "*'filename="ps-sec-'*'.cdx.json"' ]]; res "the download is the release's CycloneDX file, named after its revision" $? "${dl}"

echo "a new release"
rev1="$(vulns .rev)"
release v2 3.7.1
upload "${S}" v2
sync
new_scan() { local r; r="$(vulns .rev)"; [[ -n "${r}" && "${r}" != "${rev1}" ]]; }
wait_for 180 new_scan; res "the new release is scanned" $?
[[ "$(sbom)" == *"jquery@3.7.1 retirejs"* && "$(sbom)" != *"jquery@2.1.3"* ]]; res "its SBOM replaces the old one" $?
[[ "$(vulns '[.findings[] | select(.package == "jquery")] | length')" == 0 ]]; res "the finding is gone with the old library" $?

echo "platform checklist"
recheck
off() { portal_json baseline.json '[.sites["ps-sec"].checks[] | select(.ok | not) | .id] | join(",")'; }
n="$(portal_json baseline.json '.sites["ps-sec"].checks | length')"
[[ "${n:-0}" -ge 8 && -z "$(off)" ]]; res "every setting of a PHP site is in place" $? "checks=${n} off=$(off)"
site_exec exec "-- mv /etc/systemd/journald.conf.d/50-webhost.conf /root/50-webhost.conf.e2e"
recheck
[[ "$(off)" == journal ]]; res "a setting that is off is reported" $? "$(off)"
site_exec exec "-- mv /root/50-webhost.conf.e2e /etc/systemd/journald.conf.d/50-webhost.conf"
recheck
[[ -z "$(off)" ]]; res "and seen back in place" $? "$(off)"

echo "a forwarded client address"
sip="$(site_exec exec "-- hostname -I" | awk '{print $1}')"
probe="/e2e-xff-$(hex6)"
in_webhost "${sip}" "${probe}" <<'EOF'
curl -s -o /dev/null --max-time 10 -H 'X-Forwarded-For: 198.51.100.7' "http://$1$2"
EOF
fwd="$(site_exec exec "-- journalctl -u caddy -o cat --since -5min" | grep -F "\"uri\":\"${probe}\"" | tail -1 | jq -r '.request.client_ip // empty')"
[[ -n "${fwd}" && "${fwd}" != 198.51.100.* ]]; res "an address forwarded by anyone but the platform proxy is not believed" $? "client_ip=${fwd}"

echo "the site's real state"
state() { portal_json sites.json '.[] | select(.name == "ps-sec") | .state'; }
is_state() { sync; [[ "$(state)" == "$1" ]]; }
site_exec stop >/dev/null 2>&1
wait_for 120 is_state stopped; res "a guest stopped outside the platform shows as stopped" $? "$(state)"
site_exec start >/dev/null 2>&1
wait_for 120 is_state live; res "and as live again once it runs" $? "$(state)"
marked() { portal_json sites.json '.[] | select(.name == "ps-sec") | .recorded_suspended // false'; }
is_marked() { sync; [[ "$(state) $(marked)" == "$1" ]]; }
module-manager suspend "${S}" >"${LOGS}/suspend.log" 2>&1
wait_for 120 is_marked "suspended false"; res "a suspended site shows as suspended" $? "$(state) $(marked)"
site_exec start >/dev/null 2>&1
wait_for 120 is_marked "live true"; res "started outside resume, it shows as live and still marked suspended" $? "$(state) $(marked)"
module-manager resume "${S}" >>"${LOGS}/suspend.log" 2>&1
wait_for 120 is_marked "live false"; res "resume clears the mark and leaves it running" $? "$(state) $(marked)"

echo "teardown"
id="$(request "{\"kind\":\"delete\",\"user\":\"ann\",\"groups\":[\"webhost\"],\"site\":\"${S}\"}")"
settle "${id}"
module-manager delete "${S}" --remove --yes --force >"${LOGS}/teardown.log" 2>&1
rm -rf "${CFG}/declarations/${S}"
rm -f "${CFG}/webhost-deleted/${S}.json"
in_webhost <<'EOF'
rm -rf /srv/webhost/portal/uploads/ps-sec
EOF
# Only this run's requests: the portal's own history stays.
webhost_sh "$(tr '\n' ' ' <"${LOGS}/requests")" <<'EOF'
for id in $1; do rm -f "/srv/webhost/portal/requests/${id}.json"; done
EOF
sync
mirrors_sync >>"${LOGS}/teardown.log" 2>&1
gone() { in_webhost <<'EOF'
! compgen -G '/srv/webhost/www/git/ps-sec.git' >/dev/null && ! compgen -G '/srv/webhost/inspect/ps-sec.*' >/dev/null
EOF
}
[[ ! -f "${CFG}/${S}.json" ]] && wait_for 60 gone; res "nothing left, the mirror and scan results included" $?

echo ""
echo "e2e-security: ${PASS} passed, ${FAIL} failed (logs: ${LOGS})"
[[ "${FAIL}" -eq 0 ]]
