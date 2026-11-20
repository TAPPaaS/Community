#!/usr/bin/env bash
# TAPPaaS Module: mailserver — Update
#
# The NixOS rebuild (mailserver.nix, with mailserver.json) is done by
# templates:nixos before this runs. Build-out phase B1 has nothing else to
# converge: the VM generates its own test accounts and certificate. B2 adds the
# Authentik LDAP objects, B3 the edge and B4 the DNS records (SPEC section 16).
#
# Usage: ./update.sh <vmname>

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

VMNAME="$(get_config_value 'vmname' "${1:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
AUTH_BACKEND="$(get_config_value 'authBackend' 'local')"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)

on_vm() { ssh "${SSH_OPTS[@]}" "tappaas@${MAIL_HOST}" "$@"; }

info "${BOLD}mailserver: converging ${MAIL_HOST}${CL}"

if [[ "${AUTH_BACKEND}" == local ]]; then
    for _i in $(seq 1 30); do
        on_vm "sudo test -s /etc/secrets/mail-test1.hash -a -s /etc/secrets/mail-test2.hash" && break
        [[ ${_i} -eq 30 ]] && die "the test accounts were not generated on ${MAIL_HOST} (systemctl status mail-local-accounts)"
        sleep 5
    done
    info "  authBackend local: test1@ and test2@ exist; passwords in /etc/secrets/mail-test{1,2}.pw on ${MAIL_HOST}"
fi

info "${GN}✓${CL} mailserver converged"
