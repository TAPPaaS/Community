#!/usr/bin/env bash
# TAPPaaS Module: mailserver — end a user's open mail sessions (SPEC.md, Identity and login)
#
# A suspended or removed user cannot log in again (every login asks Authentik),
# but a session opened before stays until the client disconnects. This ends it,
# and clears the user's cached login.
#
# Usage: ./revoke-sessions.sh <mail-address> [vmname]

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${2:-mailserver}" >/dev/null

ADDR="${1:-}"
[[ "${ADDR}" =~ ^[^@[:space:]\'\"\;]+@[^@[:space:]\'\"\;]+$ ]] || die "usage: $0 <mail-address> [vmname]"
VMNAME="$(get_config_value 'vmname' "${2:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"

# Open sessions, and the cached login where loginCacheSeconds is set: without the
# flush a revoked app password would keep working until the cache runs out.
if ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" \
        "sudo doveadm auth cache flush '${ADDR}' >/dev/null 2>&1; sudo doveadm kick '${ADDR}'"; then
    info "${GN}✓${CL} sessions of ${ADDR} ended, cached login cleared"
else
    die "could not end the sessions of ${ADDR} on ${MAIL_HOST}"
fi
