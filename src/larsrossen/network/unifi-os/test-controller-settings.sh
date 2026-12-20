#!/usr/bin/env bash
#
# Offline tests for controller-settings.sh, against a stub controller that keeps
# its settings in a file: no credentials → nothing; a differing setting is set
# and read back; --check reports without writing; a refused write fails.
#
# Usage: ./test-controller-settings.sh — exit 0 all passed, 1 otherwise.

set -uo pipefail
HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
PASS=0; FAIL=0
ck() { if [[ "$2" == "$3" ]]; then echo "  ✓ $1"; PASS=$((PASS + 1)); else echo "  ✗ $1 (expected '$2', got '$3')"; FAIL=$((FAIL + 1)); fi; }
has() { grep -q -- "$1" <<<"$2" && echo yes || echo no; }

T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
# Nothing of the site: no name lookup (on cicd unifi-os.mgmt.internal resolves),
# no deployed config, no shared login session.
export UOS_CRED="${T}/cred.txt" UOS_PLUGIN="${T}/plugin.sh" STUB_STATE="${T}/settings.json" STUB_PUTS="${T}/puts" \
       UOS_GETENT=false CONFIG_DIR="${T}/config"
unset UNIFI_SESSION
# The stub controller: GET /rest/setting is the state file; PUT /rest/setting/<key>/<id>
# merges the body into that setting, unless STUB_REFUSE names the key.
cat > "${UOS_PLUGIN}" <<'EOF'
_unifi_login() { return 0; }
_unifi_get() { [[ "$1" == /rest/setting ]] && cat "${STUB_STATE}"; }
_unifi_send() {
    echo "$1 $2" >> "${STUB_PUTS}"
    local key="${2#/rest/setting/}"; key="${key%%/*}"
    if [[ "${STUB_REFUSE:-}" == "${key}" ]]; then echo '{"meta":{"rc":"error","msg":"api.err.Invalid"}}'; return 0; fi
    jq --arg k "${key}" --argjson b "$3" '.data |= map(if .key == $k then . + ($b | del(._id, .key)) else . end)' \
        "${STUB_STATE}" > "${STUB_STATE}.t" && mv "${STUB_STATE}.t" "${STUB_STATE}"
    echo '{"meta":{"rc":"ok"},"data":[]}'
}
EOF
fresh() {
    cat > "${STUB_STATE}" <<'EOF'
{"data":[{"_id":"m1","key":"mgmt","auto_upgrade":true,"auto_upgrade_hour":3,"x_api_token":"t"},
         {"_id":"r1","key":"rsyslogd","enabled":false,"this_controller":true,"this_controller_encrypted_only":true,"port":514}]}
EOF
    rm -f "${STUB_PUTS}"
}
S="${HERE}/controller-settings.sh"
field() { jq -c --arg k "$1" --arg f "$2" '.data[] | select(.key == $k) | .[$f]' "${STUB_STATE}"; }
puts() { [[ -f "${STUB_PUTS}" ]] && wc -l < "${STUB_PUTS}" | tr -d ' ' || echo 0; }

echo "test-controller-settings:"
fresh
printf 'url=https://uos:11443\nusername=\npassword=\n' > "${UOS_CRED}"
out="$(bash "${S}" 2>&1)"; rc=$?
ck "no credentials yet: rc 0, nothing written" "0 0" "${rc} $(puts)"
ck "…saying when it happens" "yes" "$(has 'setup-credentials.sh' "${out}")"

printf 'url=https://uos:11443\nusername=admin\npassword=x\n' > "${UOS_CRED}"
out="$(bash "${S}" --check 2>&1)"; rc=$?
ck "--check with auto-upgrade on: rc 1" "1" "${rc}"
ck "…names it" "yes" "$(has 'mgmt.auto_upgrade is true, wanted false' "${out}")"
ck "…and writes nothing" "0" "$(puts)"

out="$(bash "${S}" 2>&1)"; rc=$?
ck "set: rc 0" "0" "${rc}"
ck "…without a syslog address, says so" "yes" "$(has 'no address for the device syslog' "${out}")"
ck "…auto-upgrade is off" "false" "$(field mgmt auto_upgrade)"
ck "…by one PUT of the mgmt setting" "PUT /rest/setting/mgmt/m1" "$(cat "${STUB_PUTS}")"
ck "…the rest of the setting untouched" "3" "$(field mgmt auto_upgrade_hour)"
ck "…and said" "yes" "$(has 'auto_upgrade = false' "${out}")"

rm -f "${STUB_PUTS}"
bash "${S}" >/dev/null 2>&1; rc=$?
ck "again: rc 0, nothing written" "0 0" "${rc} $(puts)"
ck "--check without a syslog address: rc 1 (device events would stay on the devices)" "1" "$(bash "${S}" --check >/dev/null 2>&1; echo $?)"

fresh
out="$(bash "${S}" --check --syslog-ip 10.0.0.81 2>&1)"; rc=$?
ck "--check with remote logging off: rc 1" "1" "${rc}"
ck "…names it" "yes" "$(has 'rsyslogd.enabled is false, wanted true' "${out}")"
ck "…and the controller's own capture on" "yes" "$(has 'rsyslogd.this_controller is true, wanted false' "${out}")"
ck "…and the address it lacks" "yes" "$(has 'rsyslogd.ip is unset, wanted "10.0.0.81"' "${out}")"
out="$(bash "${S}" --syslog-ip 10.0.0.81 2>&1)"; rc=$?
ck "set with a syslog address: rc 0" "0" "${rc}"
ck "…remote logging on, to the VM, UDP 514" '[true,"10.0.0.81",514]' "$(jq -c '[.data[] | select(.key == "rsyslogd") | .enabled, .ip, .port]' "${STUB_STATE}")"
ck "…not to the controller's own capture" "false" "$(field rsyslogd this_controller)"
ck "…one PUT per setting" "PUT /rest/setting/mgmt/m1,PUT /rest/setting/rsyslogd/r1" "$(paste -sd, "${STUB_PUTS}")"
ck "--check now: rc 0" "0" "$(bash "${S}" --check --syslog-ip 10.0.0.81 >/dev/null 2>&1; echo $?)"
rm -f "${STUB_PUTS}"
bash "${S}" --syslog-ip 10.0.0.82 >/dev/null 2>&1
ck "a new VM address: only rsyslogd is written" "PUT /rest/setting/rsyslogd/r1 \"10.0.0.82\"" "$(cat "${STUB_PUTS}") $(field rsyslogd ip)"

fresh
cat > "${T}/getent" <<'EOF'
#!/usr/bin/env bash
[[ "$2" == "uos-lab.mgmt.internal" ]] && echo "10.0.0.90 STREAM $2"
EOF
chmod +x "${T}/getent"
mkdir -p "${CONFIG_DIR}"; echo '{"vmname": "uos-lab"}' > "${CONFIG_DIR}/unifi-os-lab.json"
UOS_GETENT="${T}/getent" bash "${S}" --instance unifi-os-lab >/dev/null 2>&1
ck "no --syslog-ip: the instance VM's mgmt address" '"10.0.0.90"' "$(field rsyslogd ip)"

fresh
out="$(STUB_REFUSE=mgmt bash "${S}" 2>&1)"; rc=$?
ck "a refused write: rc 1" "1" "${rc}"
ck "…saying so" "yes" "$(has 'refused mgmt' "${out}")"

echo '{"data":[]}' > "${STUB_STATE}"
ck "a controller without the setting: rc 1" "1" "$(bash "${S}" >/dev/null 2>&1; echo $?)"

echo ""
echo "test-controller-settings: ${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" -eq 0 ]]
