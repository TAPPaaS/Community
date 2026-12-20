#!/usr/bin/env bash
#
# unifi-os module test — health checks for the UniFi OS Server VM.
#
# Verifies (from tappaas-cicd, over the Proxmox guest agent + SSH):
#   - the VM is reachable
#   - UniFi OS Server is installed at the pinned version (marker)
#   - the uosserver podman container is Running
#   - the UniFi OS UI answers (HTTPS)
#   - the /proxy/network/ API path responds (pre-auth 401/redirect is a pass)
#   - unifi-controller is linked, recorded in control-plane.json, passes its
#     offline tests, and (once credentials are set) is switch-manager's
#     controller for this UniFi OS and can log in (ADR-035 D5, D6)
#   - the device syslog relay listens (rsyslog, UDP 514 → the VM's journal)
#   - (once credentials are set) device auto-upgrade is off on the controller,
#     and its remote logging sends the devices' syslog to the relay
#   - (once credentials are set) the read-only views: the controller's settings
#     and each device's firmware, with the upgrades the controller offers
#
# Usage: test.sh <module-name>
#

set -uo pipefail

. /home/tappaas/bin/common-install-routines.sh

MODULE="${1:-unifi-os}"
readonly MGMT="mgmt"
EXPECT_VERSION="$(get_config_value 'appVersion' '')"
VMID="$(get_config_value 'vmid')"
VMNAME="$(get_config_value 'vmname' "${MODULE}")"

PASS=0; FAIL=0
ok()   { info "  ${GN}✓${CL} $1"; PASS=$((PASS+1)); }
no()   { error "  ✗ $1"; FAIL=$((FAIL+1)); }

[[ -n "${VMID}" && "${VMID}" != "null" ]] || die "no vmid for ${MODULE}"

PRIMARY="$(get_primary_node_fqdn 2>/dev/null || echo "tappaas1.${MGMT}.internal")"
NODE="$(ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new "root@${PRIMARY}" \
    "pvesh get /cluster/resources --type vm --output-format json 2>/dev/null" \
    | jq -r --arg v "${VMID}" '.[] | select(.vmid==($v|tonumber)) | .node' 2>/dev/null | head -1)"
[[ -n "${NODE}" ]] || NODE="$(get_config_value 'node' "$(get_node_hostname 0)")"

IP="$(ssh -o BatchMode=yes "root@${NODE}.${MGMT}.internal" \
    "qm guest cmd ${VMID} network-get-interfaces" 2>/dev/null \
    | jq -r '.[] | select(.name | test("^lo$") | not) | ."ip-addresses"[]? | select(."ip-address-type"=="ipv4") | ."ip-address"' 2>/dev/null \
    | grep -v '^127\.' | head -1)"

info "${BOLD}unifi-os test${CL} (${VMNAME}, VM ${VMID} on ${NODE})"
if [[ -z "${IP}" ]]; then
    no "could not resolve VM IP via guest agent"
    info "Result: ${PASS} passed, ${FAIL} failed"
    exit 1
fi
ok "VM IP resolved (${IP})"

vm() { ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "tappaas@${IP}" "$@"; }

# Version marker
GOT_VER="$(vm "cat /etc/tappaas-unifi-os.version 2>/dev/null" || true)"
if [[ -n "${GOT_VER}" ]]; then
    if [[ -z "${EXPECT_VERSION}" || "${GOT_VER}" == "${EXPECT_VERSION}" ]]; then
        ok "UniFi OS Server version marker present (${GOT_VER})"
    else
        no "version marker ${GOT_VER} != expected ${EXPECT_VERSION}"
    fi
else
    no "UniFi OS Server version marker missing (not installed?)"
fi

# uosserver systemd service running (the stack runs rootless under the
# 'uosserver' user, so root's `podman ps` is empty — check the service).
if vm "systemctl is-active --quiet uosserver 2>/dev/null"; then
    ok "uosserver service is active"
else
    no "uosserver service not active"
fi

# Device syslog relay: rsyslog with the module's file, listening on UDP 514.
if vm "systemctl is-active --quiet rsyslog && test -f /etc/rsyslog.d/10-tappaas-unifi-devices.conf && ss -Hlun 'sport = :514' | grep -q ." 2>/dev/null; then
    ok "device syslog relay listens on UDP 514 (into the journal)"
else
    no "device syslog relay is not listening on UDP 514 — update the module"
fi
# Device syslog arriving: a warning, never a failure (a quiet site sends
# little, and a site may have no devices yet). Counted from the relay's start,
# which an update that changes it restarts: a line since then passes; none
# after UOS_SYSLOG_WAIT_MIN minutes (default 30) is a warning. sudo: only the
# system journal holds the relay's lines.
SYSLOG_WAIT_MIN="${UOS_SYSLOG_WAIT_MIN:-30}"
# shellcheck disable=SC2016 # expands on the VM
read -r last_line relay_up now < <(vm 'l="$(sudo journalctl -t unifi-device -n 1 -q --no-pager -o short-unix 2>/dev/null | awk "{print int(\$1)}")"
    u="$(date -d "$(systemctl show rsyslog -p ActiveEnterTimestamp --value)" +%s 2>/dev/null)"
    echo "${l:-0} ${u:-0} $(date +%s)"' 2>/dev/null) || true
last_line="${last_line:-0}"; relay_up="${relay_up:-0}"; now="${now:-0}"
if [[ "${relay_up}" -gt 0 && "${last_line}" -ge "${relay_up}" ]]; then
    ok "device syslog arrives (last line $(( (now - last_line) / 60 )) min ago)"
elif [[ "${relay_up}" -gt 0 && $(( now - relay_up )) -lt $(( SYSLOG_WAIT_MIN * 60 )) ]]; then
    info "  - no device syslog line yet; the relay started $(( (now - relay_up) / 60 )) min ago (expected within ${SYSLOG_WAIT_MIN} min)"
else
    warn "  no device syslog line in the ${SYSLOG_WAIT_MIN}+ min since the relay started — check controller-settings.sh --check and that the devices reach ${IP} on UDP 514"
fi

# No `curl -f` on either probe below: --fail exits 22 on any 4xx while still
# printing the code via -w, so `|| echo 000` appended to it and the accepted
# pre-auth answer arrived as the nonsense "401000". Plain -s keeps curl's exit
# status about reachability, so 000 means only "no response at all".

# Console UI answers (port 11443)
code="$(vm "curl -sk -o /dev/null -w '%{http_code}' https://localhost:11443/ 2>/dev/null" || echo 000)"
if [[ "${code}" =~ ^(200|302|401|403)$ ]]; then ok "UniFi OS console answers on :11443 (HTTP ${code})"; else no "UniFi OS console did not answer on :11443 (HTTP ${code})"; fi

# /proxy/network/ API path responds (pre-auth 401/redirect is fine) — Stage 5 target
acode="$(vm "curl -sk -o /dev/null -w '%{http_code}' https://localhost:11443/proxy/network/ 2>/dev/null" || echo 000)"
if [[ "${acode}" =~ ^(200|301|302|401|403)$ ]]; then ok "/proxy/network/ API responds on :11443 (HTTP ${acode})"; else no "/proxy/network/ did not respond on :11443 (HTTP ${acode})"; fi

# ── unifi-controller (ADR-035): linked, registered, answering its contracts ──
HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
REG="${CONFIG_DIR:-/home/tappaas/config}/control-plane.json"
if [[ "$(readlink -f /home/tappaas/bin/unifi-controller 2>/dev/null)" == "${HERE}/controller/unifi-controller/"* ]]; then
    ok "unifi-controller is linked from this module"
else
    no "unifi-controller is not linked from this module ($(readlink -f /home/tappaas/bin/unifi-controller 2>/dev/null || echo missing))"
fi
if jq -e --arg i "${MODULE}" '.components[]? | select(.name == "unifi-controller" and .module == "unifi-os" and ((.instances // []) | index($i)))' "${REG}" >/dev/null 2>&1; then
    ok "control-plane.json records unifi-controller for ${MODULE}"
else
    no "control-plane.json has no unifi-controller entry for ${MODULE}"
fi
if out="$(bash "${HERE}/controller/unifi-controller/test.sh" 2>&1)"; then
    ok "unifi-controller's offline tests pass ($(grep -oE '[0-9]+ passed' <<<"${out}" | head -1))"
else
    no "unifi-controller's offline tests fail:"; grep -E 'FAIL|✗' <<<"${out}" | head -5 >&2
fi
if out="$(bash "${HERE}/test-register-controller.sh" 2>&1)"; then
    ok "register-controller.sh's offline tests pass ($(grep -oE '[0-9]+ passed' <<<"${out}" | head -1))"
else
    no "register-controller.sh's offline tests fail:"; grep -E '✗' <<<"${out}" | head -5 >&2
fi
if out="$(bash "${HERE}/test-controller-settings.sh" 2>&1)"; then
    ok "controller-settings.sh's offline tests pass ($(grep -oE '[0-9]+ passed' <<<"${out}" | head -1))"
else
    no "controller-settings.sh's offline tests fail:"; grep -E '✗' <<<"${out}" | head -5 >&2
fi
if out="$(bash "${HERE}/test-console-url.sh" 2>&1)"; then
    ok "console-url.sh's offline tests pass ($(grep -oE '[0-9]+ passed' <<<"${out}" | head -1))"
else
    no "console-url.sh's offline tests fail:"; grep -E '✗' <<<"${out}" | head -5 >&2
fi
CRED="/home/tappaas/.unifi-os-credentials.txt"
# One login for the controller checks below: UniFi OS refuses logins that come
# in quick succession (HTTP 429), and check-access and controller-settings.sh
# each logged in. unifi.sh keeps the session's cookie in UNIFI_SESSION.
UNIFI_SESSION="$(mktemp -d)"; export UNIFI_SESSION
trap 'rm -rf "${UNIFI_SESSION}"' EXIT
URL="$(awk -F= '$1 == "url" { sub(/^[^=]*=/, ""); print; exit }' "${CRED}" 2>/dev/null)"
if [[ -z "$(awk -F= '$1 == "password" { sub(/^[^=]*=/, ""); print; exit }' "${CRED}" 2>/dev/null)" ]]; then
    info "  - no credentials yet (setup-credentials.sh): not a switch-manager controller yet"
elif switch-manager list --json 2>/dev/null | jq -e --arg u "${URL}" '.controllers[]? | select(.vendor == "unifi" and .managementIp == $u)' >/dev/null; then
    ok "switch-manager has this UniFi OS as a controller (${URL})"
    if unifi-controller check-access --ip "${URL}" 2>/dev/null | jq -e '.ok == true' >/dev/null; then
        ok "unifi-controller logs in to ${URL}"
    else
        no "unifi-controller cannot log in to ${URL} — check ${CRED} (a LOCAL admin)"
    fi
    if bash "${HERE}/controller-settings.sh" --check --syslog-ip "${IP}"; then
        ok "controller settings as TAPPaaS keeps them (device auto-upgrade off, device syslog to ${IP}:514)"
    else
        no "controller settings differ (above) — update the module, or run ${HERE}/controller-settings.sh"
    fi
    # The read-only views (capabilities settings and firmware), on the same session.
    UC="${HERE}/controller/unifi-controller/unifi-controller"
    if s="$("${UC}" settings --ip "${URL}")" && jq -e '.autoUpgrade' >/dev/null 2>&1 <<<"${s}"; then
        ok "settings view: $(jq -r '"device auto-upgrade \(if .autoUpgrade.enabled == false then "off" elif .autoUpgrade.enabled then "on" else "unset" end), device syslog \(if .syslog.enabled then "to \(.syslog.ip):\(.syslog.port)" else "off" end) (this_controller \(.syslog.thisController)), spanning tree \(.settings.global_switch.stp_version // "unset")"' <<<"${s}")"
    else
        no "settings view: the controller's settings could not be read"
    fi
    if f="$("${UC}" firmware --ip "${URL}")" && jq -e '.devices' >/dev/null 2>&1 <<<"${f}"; then
        ok "firmware view: $(jq -r '"\(.devices | length) device(s), \(.upgradable | length) with an upgrade offered"' <<<"${f}")"
        jq -r '.devices | to_entries[] | "  - \(.key) (\(.value.model // "?")): \(.value.firmware // "?")\(if .value.upgradable then " → \(.value.upgradeTo // "a newer one") offered" else "" end)"' <<<"${f}" \
            | while IFS= read -r l; do info "${l}"; done
    else
        no "firmware view: the devices' firmware could not be read"
    fi
else
    no "switch-manager has no controller at ${URL} — run ${HERE}/register-controller.sh ${MODULE}"
fi

echo ""
info "Result: ${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" -eq 0 ]]
