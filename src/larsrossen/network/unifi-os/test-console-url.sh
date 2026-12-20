#!/usr/bin/env bash
#
# Offline tests for lib/console-url.sh, against recorded `caddy-manager list
# --json` answers: the friendly URL only with an enabled domain AND an enabled
# handler to this VM's port; a name without a route gets the direct URL.
#
# Usage: ./test-console-url.sh — exit 0 all passed, 1 otherwise.

set -uo pipefail
HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
PASS=0; FAIL=0
ck() { if [[ "$2" == "$3" ]]; then echo "  ✓ $1"; PASS=$((PASS + 1)); else echo "  ✗ $1 (expected '$2', got '$3')"; FAIL=$((FAIL + 1)); fi; }
# shellcheck source-path=SCRIPTDIR source=lib/console-url.sh
. "${HERE}/lib/console-url.sh"

T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
export UOS_CADDY_LIST_JSON="${T}/list.json"
D="https://10.0.0.81:11443"
url() { uos_console_url "${1:-unifi-os.example.org}" unifi-os 11443 "${D}"; }
list() {   # list <domain enabled> <handler enabled> <handler upstream> <handler port>
    jq -n --argjson de "$1" --argjson he "$2" --arg up "$3" --arg port "$4" '{
        domains: [{uuid: "d1", domain: "unifi-os.example.org", enabled: $de, description: "TAPPaaS: unifi-os"},
                  {uuid: "d2", domain: "other.example.org", enabled: true, description: "TAPPaaS: other"}],
        handlers: [{uuid: "h1", domain_uuid: "d1", upstream_domain: $up, upstream_port: $port, enabled: $he},
                   {uuid: "h2", domain_uuid: "d2", upstream_domain: "other.srv.internal", upstream_port: "80", enabled: true}],
        accessLists: []}' > "${UOS_CADDY_LIST_JSON}"
}

echo "test-console-url:"
list true true unifi-os.mgmt.internal 11443
ck "a route: the friendly URL" "https://unifi-os.example.org" "$(url)"
ck "…the name compared without case" "https://UniFi-OS.example.org" "$(url UniFi-OS.example.org)"
ck "a name Caddy does not have (a wildcard would resolve it): direct" "${D}" "$(url unifi-os.other.org)"
ck "no name at all: direct" "${D}" "$(uos_console_url "" unifi-os 11443 "${D}")"
list false true unifi-os.mgmt.internal 11443
ck "the domain disabled: direct" "${D}" "$(url)"
list true false unifi-os.mgmt.internal 11443
ck "the handler disabled: direct" "${D}" "$(url)"
list true true other.mgmt.internal 11443
ck "the handler to another VM: direct" "${D}" "$(url)"
list true true unifi-os.mgmt.internal 443
ck "the handler to another port: direct" "${D}" "$(url)"
echo '{"domains":[{"uuid":"d1","domain":"unifi-os.example.org","enabled":true}],"handlers":[]}' > "${UOS_CADDY_LIST_JSON}"
ck "a domain without a handler: direct" "${D}" "$(url)"
: > "${UOS_CADDY_LIST_JSON}"
ck "no answer from caddy-manager: direct" "${D}" "$(url)"
unset UOS_CADDY_LIST_JSON
ck "no caddy-manager (no firewall): direct" "${D}" "$(PATH=/usr/bin:/bin url)"

echo ""
echo "test-console-url: ${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" -eq 0 ]]
