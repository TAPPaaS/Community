#!/usr/bin/env bash
# TAPPaaS Module: mailserver — end a user's open mail sessions (SPEC section 6.3)
#
# A suspended or removed user cannot log in again (every login asks Authentik),
# but a session opened before stays until the client disconnects. This ends it.
#
# Usage: ./revoke-sessions.sh <mail-address> [vmname]

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

ADDR="${1:-}"
[[ "${ADDR}" =~ ^[^@[:space:]\'\"\;]+@[^@[:space:]\'\"\;]+$ ]] || die "usage: $0 <mail-address> [vmname]"
VMNAME="$(get_config_value 'vmname' "${2:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"

ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "sudo doveadm kick '${ADDR}'" \
    && info "${GN}✓${CL} sessions of ${ADDR} ended" \
    || die "could not end the sessions of ${ADDR} on ${MAIL_HOST}"
