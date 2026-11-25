#!/usr/bin/env bash
#
# voice-fleet:satellite test-service
#
# The satellite service is policy-only (#173): it declares its ports in
# pinhole.json and the consumer's network:rules compiles them. The test asks
# rules-manager which pinholes are due for this consumer and asserts that exactly
# those rules are in the firewall. It does not probe a device: voice-fleet declares
# no device list, and a device set has no module name to resolve.
#
# A consumer that legitimately needs no rule passes, with the reason (#689).
#
# Usage: test-service.sh <consumer-module-name>

set -euo pipefail
. /home/tappaas/bin/common-install-routines.sh

CONSUMER="${1:-}"
if [[ -z "${CONSUMER}" ]]; then
    error "Usage: test-service.sh <consumer-module-name>"
    exit 1
fi

info "voice-fleet:satellite test-service for consumer: ${BL}${CONSUMER}${CL}"

if check_service_pinholes "${CONSUMER}" "voice-fleet:satellite"; then
    info "${GN}voice-fleet:satellite test-service passed for ${CONSUMER}${CL}"
else
    error "${RD}voice-fleet:satellite test-service failed for ${CONSUMER}: a pinhole due for it is missing, or the firewall could not be asked${CL}"
    exit 1
fi
