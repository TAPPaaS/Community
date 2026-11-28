#!/usr/bin/env bash
# TAPPaaS Module: mailserver — who logged in as a user, and from where (docs/runbooks.md, section 1)
#
# Prints Authentik's events for the user (logins, failed logins, app passwords made
# and revoked) and the mail server's own login lines, which carry the client address.
# auth=<webmail-...> on a line marks a login by the site's webmail, not by the user.
#
# Usage: ./audit-log.sh <username> [days, default 7] [vmname]

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${3:-mailserver}" >/dev/null

USER_NAME="${1:-}"; DAYS="${2:-7}"
[[ "${USER_NAME}" =~ ^[A-Za-z0-9._-]+$ && "${DAYS}" =~ ^[0-9]+$ ]] || die "usage: $0 <username> [days] [vmname]"
VMNAME="$(get_config_value 'vmname' "${3:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
ADDR="${USER_NAME}@$(get_config_value 'mailDomain' 'invalid.example')"

# shellcheck source=lib/authentik-ldap.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/authentik-ldap.sh"
_ak_init || die "cannot reach Authentik"
since="$(date -u -d "-${DAYS} days" +%Y-%m-%dT%H:%M:%SZ)"

info "${BOLD}Authentik events of ${USER_NAME}, last ${DAYS} days${CL}"
# Filtered again here: Authentik ignores a filter it does not know and returns everything.
_ak GET "/events/events/?username=${USER_NAME}&ordering=-created&page_size=500" \
    | jq -r --arg u "${USER_NAME}" --arg s "${since}" '.results[] | select(.user.username == $u and .created >= $s)
        | [.created[0:19], .action, (.context.auth_method // .context.message // "" | tostring | .[0:40]), (.context.outpost.name // .app // "" | tostring)] | @tsv' \
    | column -t -s $'\t' || true

info "${BOLD}Mail logins of ${ADDR} on ${MAIL_HOST}, with client address${CL}"
ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" \
    "sudo journalctl -u dovecot -u postfix --since '-${DAYS} days' --no-pager | grep -E 'user=<${ADDR}>|sasl_username=${ADDR}' | grep -E 'Login: |Logged in: |sasl_username=|auth failed|Disconnected: ' | cut -c1-260" || true
