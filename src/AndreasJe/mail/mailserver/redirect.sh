#!/usr/bin/env bash
# TAPPaaS Module: mailserver — redirects (SPEC.md, Redirects)
#
# With mailRedirects on, an account's mail goes on by SMTP to another host
# instead of to a mailbox. Another module's service uses it to receive an alias's
# mail where it runs (e.g. forgejo:mail-intake: security@ reports become forge
# issues). The account is an Authentik service account in the mail group, so it
# may also log in on the submission port and, as a member of an alias, send as it.
#
#   ./redirect.sh list                                     [--instance <vmname>]
#   ./redirect.sh set <account> <host> <port> [--alias <name>]... [--new-password] [--print-password]
#                                                          [--instance <vmname>]
#   ./redirect.sh remove <account> [--alias <name>]...     [--instance <vmname>]
#
# set: the service account <account> (made if missing) in the mail group and in
# each named alias; mail to <account>@<mailDomain> goes to <account>@<host> by
# SMTP on <port>; the account's app password is made if missing (rotated with
# --new-password) and written to stdout with --print-password, for a calling
# script only (refused on a terminal). The redirect takes effect at once (a
# Postfix reload). remove: the redirect, the alias memberships and the account go.
# Mail queued for a redirect that changes host goes to the new host.

set -euo pipefail

INSTANCE="mailserver"; ARGS=(); ALIASES=(); NEWPW=no; PRINTPW=no
while [[ $# -gt 0 ]]; do
    case "$1" in
        --instance) INSTANCE="${2:-}"; shift 2 || true ;;
        --alias) ALIASES+=("${2:-}"); shift 2 || true ;;
        --new-password) NEWPW=yes; shift ;;
        --print-password) PRINTPW=yes; shift ;;
        *) ARGS+=("$1"); shift ;;
    esac
done

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${INSTANCE}" >/dev/null
# shellcheck source=lib/authentik-ldap.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/authentik-ldap.sh"

usage() { die "usage: $0 list | set <account> <host> <port> [--alias <name>]... [--new-password] [--print-password] | remove <account> [--alias <name>]...  [--instance <vmname>]"; }
VERB="${ARGS[0]:-}"; ACCOUNT="${ARGS[1]:-}"
[[ -n "${VERB}" ]] || usage

VMNAME="$(get_config_value 'vmname' "${INSTANCE}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
DOMAIN="$(get_config_value 'mailDomain' '')"
ak_ldap_names "${VMNAME}"
PREFIX="mail${AK_LDAP_GROUP#mail-users}-alias-"
TABLES="/var/lib/mail-redirects"
vm() { ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" 'bash -s'; }

if [[ "${VERB}" != list ]]; then
    [[ "${ACCOUNT}" =~ ^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$ ]] || die "'${ACCOUNT}' is not an account name: lower-case letters, digits, '.', '_' and '-'"
    for a in "${ALIASES[@]}"; do [[ "${a}" =~ ^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$ ]] || die "'${a}' is not an alias name"; done
fi

# The two tables on the VM without this account's lines, plus the lines given on stdin; then a reload.
write_tables() {   # <account> <host or empty> <port>
    local acct="$1" host="${2:-}" port="${3:-}"
    vm <<EOSH
set -euo pipefail
[ -f ${TABLES}/redirect ] || { echo "no ${TABLES}: mailRedirects is not on for ${VMNAME} (set it, then module-manager update ${VMNAME})" >&2; exit 3; }
r=\$(sudo mktemp ${TABLES}/.redirect.XXXXXX); t=\$(sudo mktemp ${TABLES}/.transport.XXXXXX)
sudo awk -v a='${acct}@${DOMAIN}' '\$1 != a' ${TABLES}/redirect | sudo tee "\$r" >/dev/null
# A host stays in the transport while another redirect still uses it.
keep=\$(sudo awk '{split(\$2, p, "@"); print p[2]}' "\$r" | sort -u | tr '\n' ' ')
sudo awk -v keep=" \$keep " 'index(keep, " " \$1 " ") > 0' ${TABLES}/transport | sudo tee "\$t" >/dev/null
if [ -n '${host}' ]; then
    printf '%s %s\n' '${acct}@${DOMAIN}' '${acct}@${host}' | sudo tee -a "\$r" >/dev/null
    sudo grep -q '^${host} ' "\$t" 2>/dev/null && sudo sed -i '/^${host} /d' "\$t"
    printf '%s redirect:[%s]:%s\n' '${host}' '${host}' '${port}' | sudo tee -a "\$t" >/dev/null
fi
sudo chmod 644 "\$r" "\$t"
changed=0
sudo cmp -s "\$r" ${TABLES}/redirect || changed=1
sudo cmp -s "\$t" ${TABLES}/transport || changed=1
sudo mv -f "\$r" ${TABLES}/redirect; sudo mv -f "\$t" ${TABLES}/transport
[ "\$changed" = 0 ] || sudo postfix reload >/dev/null 2>&1 || sudo systemctl reload postfix
echo "\$changed"
EOSH
}

alias_pk() { _ak GET "/core/groups/?search=$(jq -rn --arg s "${PREFIX}$1" '$s|@uri')&page_size=50" | jq -r --arg n "${PREFIX}$1" '[.results[] | select(.name == $n)][0].pk // empty'; }

case "${VERB}" in
    list)
        info "${BOLD}Redirects of ${VMNAME}${CL}"
        vm <<<"cat ${TABLES}/redirect 2>/dev/null || echo '(mailRedirects is off)'" | sed 's/^/  /' ;;
    set)
        [[ ${#ARGS[@]} -eq 4 ]] || usage
        HOST="${ARGS[2]}"; PORT="${ARGS[3]}"
        [[ -n "${DOMAIN}" ]] || die "no mailDomain on ${VMNAME}"
        [[ "${HOST}" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "'${HOST}' is not a host name"
        [[ "${PORT}" =~ ^[0-9]{1,5}$ ]] || die "'${PORT}' is not a port"
        [[ "$(get_config_value 'mailRedirects' 'false')" == "true" ]] \
            || die "mailRedirects is not on for ${VMNAME}: ./set-field.sh mailRedirects true, then module-manager update ${VMNAME}"
        [[ "${PRINTPW}" == no || ! -t 1 ]] || die "--print-password writes a password: only into a pipe or a file, not on a terminal"
        _ak_init || die "cannot reach Authentik"
        group="$(_ak_find '/core/groups/?page_size=500' name "${AK_LDAP_GROUP}")"
        [[ -n "${group}" ]] || die "no ${AK_LDAP_GROUP} group in Authentik — update ${VMNAME} first"
        svc="$(_ak_find '/core/users/?page_size=500' username "${ACCOUNT}")"
        if [[ -z "${svc}" ]]; then
            svc="$(_ak POST /core/users/service_account/ -d "{\"name\":\"${ACCOUNT}\",\"create_group\":false,\"expiring\":false}" | jq -r .user_pk)"
            [[ "${svc}" =~ ^[0-9]+$ ]] || die "could not create the service account ${ACCOUNT}"
            info "  service account ${ACCOUNT} made" >&2
        fi
        _ak POST "/core/groups/${group}/add_user/" -d "{\"pk\":${svc}}" >/dev/null || die "could not add ${ACCOUNT} to ${AK_LDAP_GROUP}"
        for a in "${ALIASES[@]}"; do
            pk="$(alias_pk "${a}")"
            [[ -n "${pk}" ]] || die "no alias ${a} (./mail-alias.sh add ${a} <user>... makes it)"
            _ak POST "/core/groups/${pk}/add_user/" -d "{\"pk\":${svc}}" >/dev/null || die "could not add ${ACCOUNT} to the alias ${a}"
        done
        IDENT="service-account-${ACCOUNT}-password"
        [[ -n "$(_ak_find '/core/tokens/?page_size=500' identifier "${IDENT}" identifier)" ]] \
            || _ak POST /core/tokens/ -d "{\"identifier\":\"${IDENT}\",\"intent\":\"app_password\",\"user\":${svc},\"expiring\":false}" >/dev/null \
            || die "could not issue an app password for ${ACCOUNT}"
        if [[ "${NEWPW}" == yes ]]; then
            _ak POST "/core/tokens/${IDENT}/set_key/" -d "{\"key\":\"$(head -c 45 /dev/urandom | base64 | tr -d '/+=' | head -c 60)\"}" >/dev/null \
                || die "Authentik refused a new app password for ${ACCOUNT}"
        fi
        changed="$(write_tables "${ACCOUNT}" "${HOST}" "${PORT}")" || die "could not write the redirect on ${MAIL_HOST}"
        [[ "${changed}" == 1 ]] && info "  ${GN}✓${CL} ${ACCOUNT}@${DOMAIN} goes to ${HOST}:${PORT}${ALIASES[*]:+ (member of ${ALIASES[*]})}" >&2
        if [[ "${PRINTPW}" == yes ]]; then
            pw="$(_ak GET "/core/tokens/${IDENT}/view_key/" | jq -r .key)"
            [[ "${pw}" =~ ^[A-Za-z0-9]{20,}$ ]] || die "could not read the app password of ${ACCOUNT}"
            printf '%s\n' "${pw}"
        fi ;;
    remove)
        [[ ${#ARGS[@]} -eq 2 ]] || usage
        write_tables "${ACCOUNT}" "" "" >/dev/null || warn "  could not remove the redirect on ${MAIL_HOST}"
        _ak_init || die "cannot reach Authentik"
        svc="$(_ak_find '/core/users/?page_size=500' username "${ACCOUNT}")"
        if [[ -n "${svc}" ]]; then
            for a in "${ALIASES[@]}"; do
                pk="$(alias_pk "${a}")"; [[ -n "${pk}" ]] || continue
                _ak POST "/core/groups/${pk}/remove_user/" -d "{\"pk\":${svc}}" >/dev/null || warn "  could not take ${ACCOUNT} out of ${a}"
            done
            _ak DELETE "/core/tokens/service-account-${ACCOUNT}-password/" >/dev/null 2>&1 || true
            _ak DELETE "/core/users/${svc}/" >/dev/null || warn "  could not delete the account ${ACCOUNT}"
        fi
        info "  ${GN}✓${CL} redirect and account ${ACCOUNT} removed" ;;
    *) usage ;;
esac
