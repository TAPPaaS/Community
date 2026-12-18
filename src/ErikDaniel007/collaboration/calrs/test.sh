#!/usr/bin/env bash
# test.sh — verify calrs works (invoked by test-module.sh). Exits non-zero on a failure.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/home/tappaas/bin/common-install-routines.sh
. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${1:-calrs}" 2>/dev/null || true

VMNAME="$(get_config_value 'vmname' 'calrs' 2>/dev/null || echo calrs)"
ZONE0NAME="$(get_config_value 'zone0' 'srvWork' 2>/dev/null || echo srvWork)"
TARGET="${VMNAME}.${ZONE0NAME}.internal"
SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes)
remote() { ssh "${SSH_OPTS[@]}" "tappaas@${TARGET}" "$@" 2>/dev/null; }

PASSED=0; FAILED=0
pass() { info "  ${GN}✓${CL} $1"; PASSED=$((PASSED + 1)); }
fail() { error "  ✗ $1"; FAILED=$((FAILED + 1)); }

info "${BOLD}calrs on ${TARGET}${CL}"
remote "exit 0" || { fail "cannot reach tappaas@${TARGET}"; echo "Results: ${PASSED} passed, ${FAILED} failed"; exit 1; }

[[ "$(remote "systemctl is-active podman-calrs")" == "active" ]] && pass "podman-calrs is active" \
    || fail "podman-calrs is not active (journalctl -u podman-calrs on the VM)"

CODE="$(remote "curl -s -o /dev/null --max-time 10 -w '%{http_code}' http://localhost:3000/")"
[[ "${CODE}" =~ ^[23] ]] && pass "the page answers on port 3000 (HTTP ${CODE})" \
    || fail "the page does not answer on port 3000 (HTTP ${CODE:-none})"

PINNED="$(grep -o 'ghcr.io/olivierlambert/calrs:[^"]*' "${SCRIPT_DIR}/calrs.nix" | head -1)"
RUNNING="$(remote "sudo podman inspect calrs --format '{{.ImageName}}'")"
# podman drops the tag from a digest-pinned image name, so compare the digest only.
[[ "${PINNED}" == *@sha256:* && "${RUNNING}" == *"${PINNED##*@}" ]] && pass "the container runs the pinned image (${PINNED%%@*})" \
    || fail "the container runs ${RUNNING:-nothing}, calrs.nix pins ${PINNED:-nothing}"

[[ "$(remote "stat -c '%U %a' /var/lib/calrs")" == "calrs 700" ]] && pass "/var/lib/calrs belongs to calrs and is closed to others" \
    || fail "/var/lib/calrs is not owned by calrs with mode 700"

echo "Results: ${PASSED} passed, ${FAILED} failed"
[[ ${FAILED} -eq 0 ]]
