#!/usr/bin/env bash
# TAPPaaS Module: mailserver — the site's own notices through the mail server
#
# The Proxmox nodes mail the site's alerts and failure notices themselves. Where
# the provider blocks outbound port 25 those never leave the node. This gives the
# nodes an account on the mail server (site-notify, a service account in the mail
# group) and makes their Postfix relay through it: submission with login, over
# TLS, every sender rewritten to that account's address.
#
# Usage: ./site-relay.sh [--new-password] <node>...    e.g. ./site-relay.sh <node1> <node2>
#        MAILSERVER_INSTANCE=<vmname> ./site-relay.sh <node>...
# --new-password sets a new app password for the account first: name every node,
# since the old one stops working at once.
#
# A notice about the mail server itself cannot arrive this way while it is down.

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${MAILSERVER_INSTANCE:-mailserver}" >/dev/null
# shellcheck source=lib/authentik-ldap.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/authentik-ldap.sh"

NEWPW=no; [[ "${1:-}" == --new-password ]] && { NEWPW=yes; shift; }
[[ $# -gt 0 ]] || die "usage: $0 [--new-password] <node>..."
VMNAME="$(get_config_value 'vmname' "${MAILSERVER_INSTANCE:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
DOMAIN="$(get_config_value 'mailDomain' '')"
[[ -n "${DOMAIN}" ]] || die "no mailDomain: the mail server cannot send for the site yet"
ACCOUNT="site-notify"; ADDR="${ACCOUNT}@${DOMAIN}"; IDENT="service-account-${ACCOUNT}-password"
# Where the mail name leads to the VM from inside (natDomain), the nodes relay to that
# name and verify its certificate; otherwise to the internal name, encrypted but unverified.
RELAY="${MAIL_HOST}"; TLS="encrypt"
if [[ "$(jq -r '.config["network:nat"].natDomain // empty' "${CONFIG_DIR:-/home/tappaas/config}/${VMNAME}.json" 2>/dev/null)" == "mail.${DOMAIN}" ]]; then
    RELAY="mail.${DOMAIN}"; TLS="secure"
fi

ak_ldap_names "${VMNAME}"; _ak_init || die "cannot reach Authentik"
group="$(_ak_find '/core/groups/?page_size=500' name "${AK_LDAP_GROUP}")"
[[ -n "${group}" ]] || die "no ${AK_LDAP_GROUP} group in Authentik — update the module first"
svc="$(_ak_find '/core/users/?page_size=500' username "${ACCOUNT}")"
if [[ -z "${svc}" ]]; then
    svc="$(_ak POST /core/users/service_account/ -d "{\"name\":\"${ACCOUNT}\",\"create_group\":false,\"expiring\":false}" | jq -r .user_pk)"
    [[ "${svc}" =~ ^[0-9]+$ ]] || die "could not create the service account ${ACCOUNT}"
    info "  service account ${ACCOUNT} created; the mail server sees it within five minutes"
fi
_ak POST "/core/groups/${group}/add_user/" -d "{\"pk\":${svc}}" >/dev/null || die "could not add ${ACCOUNT} to ${AK_LDAP_GROUP}"
# A non-expiring app password, as for the lookup account.
[[ -n "$(_ak_find '/core/tokens/?page_size=500' identifier "${IDENT}" identifier)" ]] \
    || _ak POST /core/tokens/ -d "{\"identifier\":\"${IDENT}\",\"intent\":\"app_password\",\"user\":${svc},\"expiring\":false}" >/dev/null \
    || die "could not issue an app password for ${ACCOUNT}"
if [[ "${NEWPW}" == yes ]]; then
    _ak POST "/core/tokens/${IDENT}/set_key/" -d "{\"key\":\"$(head -c 45 /dev/urandom | base64 | tr -d '/+=' | head -c 60)\"}" >/dev/null \
        || die "Authentik refused a new app password for ${ACCOUNT}"
fi
pw="$(_ak GET "/core/tokens/${IDENT}/view_key/" | jq -r .key)"
[[ "${pw}" =~ ^[A-Za-z0-9]{20,}$ ]] || die "could not read the app password of ${ACCOUNT}"

rc=0
for node in "$@"; do
    # The password travels on stdin, not in the command line.
    if ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "root@${node}.mgmt.internal" bash -s <<NODE
set -e
# Postfix logs in to the relay with a mechanism from this package.
dpkg -s libsasl2-modules >/dev/null 2>&1 || DEBIAN_FRONTEND=noninteractive apt-get install -y -q libsasl2-modules >/dev/null
umask 077
printf '[%s]:587 %s:%s\n' '${RELAY}' '${ADDR}' '${pw}' > /etc/postfix/sasl_passwd
postmap /etc/postfix/sasl_passwd
umask 022
printf '/.+/ %s\n' '${ADDR}' > /etc/postfix/sender_canonical
[ -e /etc/postfix/main.cf.before-site-relay ] || cp -p /etc/postfix/main.cf /etc/postfix/main.cf.before-site-relay
postconf -e 'relayhost = [${RELAY}]:587' 'smtp_sasl_auth_enable = yes' \
    'smtp_sasl_password_maps = hash:/etc/postfix/sasl_passwd' 'smtp_sasl_security_options = noanonymous' \
    'smtp_tls_security_level = ${TLS}' 'smtp_tls_CAfile = /etc/ssl/certs/ca-certificates.crt' 'sender_canonical_maps = regexp:/etc/postfix/sender_canonical' \
    'sender_canonical_classes = envelope_sender, header_sender'
systemctl reload postfix
NODE
    then info "  ${GN}✓${CL} ${node} relays through ${RELAY} as ${ADDR} (TLS ${TLS})"
    else error "  ✗ ${node}: could not set up the relay"; rc=1; fi
done
exit ${rc}
