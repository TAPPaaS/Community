#!/usr/bin/env bash
# TAPPaaS Module: mailserver — rotate a credential (docs/runbooks.md, section 6)
#
#   ./rotate-credentials.sh lookup-password [vmname]   the LDAP lookup account's password
#   ./rotate-credentials.sh outpost-token   [vmname]   the LDAP outpost's token
#   ./rotate-credentials.sh certificate-key [vmname]   a new certificate with a new key
#   ./rotate-credentials.sh webmail-login   [vmname]   the webmail's own login on the mail server
#
# The first two set a new secret in Authentik and let update.sh install it: logins
# pause while the outpost restarts. The third orders the certificate anew; the
# server keeps the old one until the new one is in place, and update.sh publishes
# the new DANE record. The fourth removes the login from the mail server: update.sh
# makes a new one and hands it to Nextcloud, whose accounts follow at once.

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${2:-mailserver}" >/dev/null

WHAT="${1:-}"
VMNAME="$(get_config_value 'vmname' "${2:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
on_vm() { ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "$@"; }

case "${WHAT}" in
    lookup-password)
        # update.sh issues a new one when the VM has none; the old one stops working then.
        on_vm "sudo rm -f /etc/secrets/mailserver-ldap-bind.pw" || die "cannot reach ${MAIL_HOST}"
        ;;
    outpost-token)
        # shellcheck source=lib/authentik-ldap.sh
        . "${HERE}/lib/authentik-ldap.sh"
        ak_ldap_names "${VMNAME}"; _ak_init || die "cannot reach Authentik"
        outpost="$(_ak_find '/outposts/instances/?page_size=500' name "${AK_LDAP_INST}")"
        [[ -n "${outpost}" ]] || die "no outpost named ${AK_LDAP_INST} in Authentik"
        _ak POST "/core/tokens/ak-outpost-${outpost}-api/set_key/" \
            -d "{\"key\":\"$(head -c 45 /dev/urandom | base64 | tr -d '/+=' | head -c 60)\"}" >/dev/null \
            || die "Authentik refused a new key for the outpost's token"
        ;;
    certificate-key)
        domain="$(get_config_value 'mailDomain' '')"
        [[ -n "${domain}" ]] || die "no mailDomain: there is no certificate to rotate"
        fqdn="mail.${domain}"
        if [[ "$(get_config_value 'certificateSource' 'vm')" == platform ]]; then
            # ca-manager holds it: forgotten there, update.sh orders it again with a new
            # key (kept from then on) and delivers it; the VM serves the old one until then.
            # shellcheck source=lib/platform.sh
            . "${HERE}/lib/platform.sh"
            "${PF_CA}" cert remove "${VMNAME}" || die "ca-manager could not forget the certificate ${VMNAME} (${fqdn})"
        else
            # Without its key lego orders anew instead of renewing; the served copy stays until then.
            on_vm "sudo find '/var/lib/acme/.lego/${fqdn}' -name '${fqdn}.key' -delete && sudo systemctl start 'acme-order-renew-${fqdn}.service'" \
                || die "the certificate order failed — journalctl -u 'acme-order-renew-${fqdn}' on ${MAIL_HOST}"
        fi
        ;;
    webmail-login)
        on_vm "sudo sh -c ': > /var/lib/mail-webmail/master'" || die "cannot reach ${MAIL_HOST}, or it has no webmail login"
        ;;
    *) die "usage: $0 lookup-password|outpost-token|certificate-key|webmail-login [vmname]" ;;
esac

"${HERE}/update.sh" "${VMNAME}"
info "${GN}✓${CL} ${WHAT} rotated"
