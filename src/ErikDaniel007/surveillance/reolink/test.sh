#!/usr/bin/env bash
#
# reolink test: is reolink usable by every module that consumes it?
#
# reolink is policy-only (no VM). Nothing runs on it, so the module test checks
# what a consumer lives by:
#   1. its own egress rules are in the firewall, when it declares any;
#   2. the device list is declared in the module's config;
#   3. for every installed consumer of each service it provides, that service's
#      own test-service.sh passes.
#
# Without this, updating reolink would test nothing of what it provides: the
# update gate runs the tests of a module's dependencies, not of its services.
#
# With no consumer on the site it says SKIP and exits 0. That is a gap in what was
# tested, not a pass of the services.
#
# Usage: ./test.sh <instance>

set -euo pipefail
. /home/tappaas/bin/common-install-routines.sh

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="${CONFIG_DIR:-/home/tappaas/config}"
INSTANCE="${1:-reolink}"
SERVICES=(api rtsp)

FAILURES=0

# 1. Own egress rules. Only egress is compared: an ingress rule is named after
# the peer, not after this module, so counting those would fail by design.
DECLARED="$(jq -r '((.config["network:rules"].egress // .egress) // []) | length' "${CONFIG_DIR}/${INSTANCE}.json" 2>/dev/null || echo 0)"
if [[ "${DECLARED}" -gt 0 ]]; then
    RULES="$(rules-manager list-rules --no-ssl-verify 2>/dev/null)" || RULES=""
    if [[ -z "${RULES}" ]]; then
        error "  FAIL could not read the firewall rules"
        FAILURES=$((FAILURES + 1))
    else
        LIVE="$(grep -c "tappaas-module:${INSTANCE}:egress:" <<< "${RULES}" || true)"
        if [[ "${LIVE}" -ge "${DECLARED}" ]]; then
            info "  PASS ${LIVE} egress rule(s) in the firewall for ${DECLARED} declared"
        else
            error "  FAIL ${INSTANCE} declares ${DECLARED} egress rule(s), the firewall has ${LIVE}"
            FAILURES=$((FAILURES + 1))
        fi
    fi
fi

# 2. The device list is declared: the service tests read the devices from here.
DEVICES="$(jq -r '[.devices[]?.name // empty] | length' "${CONFIG_DIR}/${INSTANCE}.json" 2>/dev/null || echo 0)"
if [[ "${DEVICES}" -eq 0 ]]; then
    error "  FAIL ${INSTANCE}: no device is declared under \"devices\" in ${INSTANCE}.json (see INSTALL.md)"
    FAILURES=$((FAILURES + 1))
else
    info "  PASS ${DEVICES} device(s) declared"
fi

# 3. Every consumer of every service, through that service's own test.
CONSUMERS=0
for SVC in "${SERVICES[@]}"; do
    while IFS= read -r CONSUMER; do
        [[ -n "${CONSUMER}" ]] || continue
        CONSUMERS=$((CONSUMERS + 1))
        if bash "${HERE}/services/${SVC}/test-service.sh" "${CONSUMER}" >/dev/null 2>&1; then
            info "  PASS reolink:${SVC} for ${CONSUMER}"
        else
            error "  FAIL reolink:${SVC} for ${CONSUMER} (run services/${SVC}/test-service.sh ${CONSUMER} for the detail)"
            FAILURES=$((FAILURES + 1))
        fi
    done < <(find_service_consumers dependsOn "${INSTANCE}" "${SVC}")
done

if [[ "${CONSUMERS}" -eq 0 ]]; then
    warn "  SKIP no installed module consumes a service of reolink, so no service was exercised"
fi

if [[ "${FAILURES}" -eq 0 ]]; then
    info "reolink test passed"
else
    error "reolink test: ${FAILURES} failure(s)"
    exit 1
fi
