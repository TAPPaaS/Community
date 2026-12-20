#!/usr/bin/env bash
# The UniFi controller's offline tests: its vendor logic (test-unifi-controller.sh)
# and the contract verbs through the shim (no controller is called).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rc=0
bash "${here}/test-unifi-controller.sh" || rc=1
d="$("${here}/unifi-controller" describe)" || rc=1
for want in '.contracts == ["switch/1","ap/1"]' '.vendors == ["unifi"]' '.arch == "controller"' '.module == "unifi-os"'; do
    if jq -e "${want}" >/dev/null <<<"${d}"; then echo "  ✓ describe: ${want}"; else echo "  ✗ describe: ${want}"; rc=1; fi
done
"${here}/unifi-controller" supports unifi && echo "  ✓ supports unifi" || { echo "  ✗ supports unifi"; rc=1; }
"${here}/unifi-controller" supports mikrotik; [[ $? -eq 3 ]] && echo "  ✓ supports mikrotik: no (3)" || { echo "  ✗ supports mikrotik should be 3"; rc=1; }
"${here}/unifi-controller" interrogate 2>/dev/null; [[ $? -eq 2 ]] && echo "  ✓ interrogate without --controller or --switch is bad usage (2)" || { echo "  ✗ interrogate usage"; rc=1; }
jq -e '.capabilities | index("settings") and index("firmware")' >/dev/null <<<"${d}" \
    && echo "  ✓ describe: capabilities settings and firmware" || { echo "  ✗ describe: capabilities settings and firmware"; rc=1; }

# The read-only verbs the entry point answers itself, over a stub plugin: the
# real unifi.sh with the controller's answers stubbed (nothing of the site: no
# login, no shared session, no credentials file).
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
cat > "${T}/plugin.sh" <<EOF
. "${here}/unifi.sh"
_unifi_login() { return 0; }
_unifi_send() { echo "\$1 \$2" >> "${T}/writes"; }
_unifi_get() {
    case "\$1" in
        /rest/setting) echo '{"data":[{"key":"mgmt","auto_upgrade":false},{"key":"rsyslogd","enabled":true,"this_controller":false,"ip":"10.0.0.81","port":514}]}' ;;
        /stat/device) echo '{"data":[{"name":"sw1","mac":"aa:bb:cc:dd:ee:01","model":"USPM48","state":1,"version":"7.1.26","upgradable":true,"upgrade_to_firmware":"7.2.1"}]}' ;;
    esac
}
EOF
run() { (unset UNIFI_SESSION; UNIFI_PLUGIN="${T}/plugin.sh" CONTROLLER_CREDENTIALS="${T}/none" "${here}/unifi-controller" "$@"); }
if out="$(run settings --ip https://uos:11443 --session "${T}/session")" && jq -e '.autoUpgrade.enabled == false and .syslog.thisController == false' >/dev/null <<<"${out}"; then
    echo "  ✓ settings: auto-upgrade and syslog as the controller has them"
else echo "  ✗ settings: ${out}"; rc=1; fi
if out="$(run firmware --ip https://uos:11443)" && jq -e '.devices.sw1 == {mac: "aa:bb:cc:dd:ee:01", type: null, model: "USPM48", ip: null, connected: true, firmware: "7.1.26", upgradable: true, upgradeTo: "7.2.1"}' >/dev/null <<<"${out}"; then
    echo "  ✓ firmware: model, firmware and the upgrade offered"
else echo "  ✗ firmware: ${out}"; rc=1; fi
[[ ! -e "${T}/writes" ]] && echo "  ✓ settings and firmware write nothing" || { echo "  ✗ settings or firmware wrote: $(cat "${T}/writes")"; rc=1; }
run settings --bogus 2>/dev/null; [[ $? -eq 2 ]] && echo "  ✓ settings with an unknown option is bad usage (2)" || { echo "  ✗ settings usage"; rc=1; }
exit "${rc}"
