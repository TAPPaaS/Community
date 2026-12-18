#!/usr/bin/env bash
#
# calrs update: wait until calrs answers, and bring the container to the image
# pinned in calrs.nix. Cheap and idempotent: when nothing changed it restarts nothing.
#
# Usage: ./update.sh <vmname>

set -euo pipefail

# shellcheck source=/home/tappaas/bin/common-install-routines.sh
. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VMNAME="$(get_config_value 'vmname' "${1:-calrs}")"
ZONE0NAME="$(get_config_value 'zone0' 'srvWork')"
HOST="${VMNAME}.${ZONE0NAME}.internal"
UNIT="podman-calrs.service"
SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=30 -o BatchMode=yes)
vm() { ssh "${SSH_OPTS[@]}" "tappaas@${HOST}" "$@"; }
# 2xx or 3xx: the page answers (the front page may redirect to the sign-in).
answers() { vm "curl -s -o /dev/null --max-time 5 -w '%{http_code}' http://localhost:3000/" 2>/dev/null | grep -q '^[23]'; }

PINNED="$(grep -o 'ghcr.io/olivierlambert/calrs:[^"]*' "${SCRIPT_DIR}/calrs.nix" | head -1)"
[[ -n "${PINNED}" ]] || { error "no calrs image pin found in ${SCRIPT_DIR}/calrs.nix"; exit 1; }
# podman drops the tag from a digest-pinned image name, so compare the digest only.
DIGEST="${PINNED##*@}"
RUNNING="$(vm "sudo podman inspect calrs --format '{{.ImageName}}'" 2>/dev/null || true)"

# Taking a new image restarts the container: bookings stop for a moment. That is
# a disruption (ADR-020 D8): taken only when authorized.
if [[ -n "${RUNNING}" && "${RUNNING}" != *"${DIGEST}" ]]; then
    if [[ "${TAPPAAS_ALLOW_DISRUPTION:-0}" == "1" ]]; then
        vm "sudo systemctl restart ${UNIT}"
        info "  ${GN}✓${CL} calrs restarted on the pinned image"
    else
        echo "DEFERRED: ${VMNAME} restart to the pinned calrs image (running ${RUNNING##*@}) — needs --allow-disruption"
        exit 0
    fi
fi

debug "  calrs: waiting for the page on ${HOST}:3000"
for _i in $(seq 1 24); do
    answers && break
    [[ ${_i} -eq 24 ]] && { warn "  calrs did not answer within 2 minutes — see journalctl -u ${UNIT} on the VM"; exit 0; }
    sleep 5
done
info "  ${GN}✓${CL} calrs answers on ${HOST}:3000 (image ${PINNED%%@*})"

URL="$(jq -r '(.config."network:proxy".proxyDomain // .proxyDomain // empty)' <<<"${JSON}")"
if [[ -n "${URL}" ]]; then URL="https://${URL}"; else URL="http://${HOST}:3000"; fi
install_note "  Open ${URL}. The first account you register becomes the admin: do that first."
