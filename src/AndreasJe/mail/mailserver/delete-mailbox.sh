#!/usr/bin/env bash
# TAPPaaS Module: mailserver — delete a mailbox for good (docs/runbooks.md)
#
# A mailbox lives in a directory named after the user's Authentik uid, which can
# only be looked up while the user is still a member of the mail group. So it
# takes two steps, with the removal from the group in between:
#
#   ./delete-mailbox.sh <mail-address> [vmname]                  print the directory; changes nothing
#   ./delete-mailbox.sh <mail-address> [vmname] --delete <dir>   remove it, once the address is gone
#
# Backups keep their copy until they expire.

set -euo pipefail

DIR=""; ARGS=()
while [[ $# -gt 0 ]]; do
    case "$1" in --delete) DIR="${2:-}"; shift 2 || true ;; *) ARGS+=("$1"); shift ;; esac
done

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${ARGS[1]:-mailserver}" >/dev/null
ADDR="${ARGS[0]:-}"
[[ "${ADDR}" =~ ^[^@[:space:]\'\"\;]+@[^@[:space:]\'\"\;]+$ ]] || die "usage: $0 <mail-address> [vmname] [--delete <directory>]"
VMNAME="$(get_config_value 'vmname' "${ARGS[1]:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
on_vm() { ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "$@"; }

home="$(on_vm "sudo doveadm user -f home '${ADDR}' 2>/dev/null" || true)"

if [[ -z "${DIR}" ]]; then
    [[ -n "${home}" ]] || die "${ADDR} is not a mailbox here (not a member of the mail group, or never was)"
    info "mailbox of ${ADDR}: ${home} ($(on_vm "sudo du -sh '${home}' 2>/dev/null | cut -f1"))"
    info "next: remove the user from the mail group, then run: $0 ${ADDR} ${VMNAME} --delete ${home}"
    exit 0
fi

[[ "${DIR}" =~ ^/var/vmail/ldap/[0-9a-f]{64}$ ]] || die "'${DIR}' is not a mailbox directory"
[[ -z "${home}" ]] || die "${ADDR} is still a mailbox: remove the user from the mail group first, or the next mail creates it again"
on_vm "sudo test -d '${DIR}'" || die "${DIR} does not exist on ${MAIL_HOST}"
on_vm "sudo doveadm kick '${ADDR}' >/dev/null 2>&1; sudo rm -rf -- '${DIR}' && ! sudo test -e '${DIR}'" \
    || die "could not remove ${DIR} on ${MAIL_HOST}"
info "${GN}✓${CL} ${DIR} removed. Backups and snapshots taken before now still hold it until they expire"
