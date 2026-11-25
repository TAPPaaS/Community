#!/usr/bin/env bash
#
# unifi test: does the UniFi controller answer?
#
# The checks come from INSTALL.md: the admin UI on TCP 8443 serves a login page,
# and the unifi service is active on the guest. unifi is deprecated (its
# successor is unifi-os); this test is for a site that still runs it.
#
# Usage: ./test.sh <instance>

set -euo pipefail
. /home/tappaas/bin/common-install-routines.sh

CONFIG_DIR="${CONFIG_DIR:-/home/tappaas/config}"
INSTANCE="${1:-unifi}"
CFG="${CONFIG_DIR}/${INSTANCE}.json"
[[ -f "${CFG}" ]] || die "Module config not found: ${CFG}"

VMNAME="$(jq -r '.vmname // "unifi"' "${CFG}")"
ZONE0="$(jq -r '.zone0 // .config["cluster:vm"].zone0 // "mgmt"' "${CFG}")"
HOST="${VMNAME}.${ZONE0}.internal"

FAILURES=0

# 1. The admin UI answers over HTTPS (the controller uses its own certificate).
if curl -ksf --max-time 10 -o /dev/null "https://${HOST}:8443/"; then
    info "  PASS https://${HOST}:8443 answers"
else
    error "  FAIL https://${HOST}:8443 does not answer"
    FAILURES=$((FAILURES + 1))
fi

# 2. The service is active on the guest.
STATE="$(ssh -o BatchMode=yes -o ConnectTimeout=10 "tappaas@${HOST}" 'systemctl is-active unifi' 2>/dev/null || true)"
if [[ "${STATE}" == "active" ]]; then
    info "  PASS the unifi service is active on ${HOST}"
else
    error "  FAIL the unifi service is '${STATE:-unreachable}' on ${HOST}"
    FAILURES=$((FAILURES + 1))
fi

if [[ "${FAILURES}" -eq 0 ]]; then
    info "unifi test passed"
else
    error "unifi test: ${FAILURES} failure(s)"
    exit 1
fi
