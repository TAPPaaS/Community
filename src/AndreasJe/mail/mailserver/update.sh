#!/usr/bin/env bash
# TAPPaaS Module: mailserver — Update
#
# The NixOS rebuild (mailserver.nix, with mailserver.json) is done by
# templates:nixos before this runs. This converges what lives outside the VM's
# own configuration: the Authentik LDAP objects and the outpost's credentials,
# the certificate's DNS credential and order, and a DANE record that went stale.
#
# Usage: ./update.sh <vmname>

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

VMNAME="$(get_config_value 'vmname' "${1:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
AUTH_BACKEND="$(get_config_value 'authBackend' 'ldap')"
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

if [[ "${AUTH_BACKEND}" == ldap ]]; then
    # shellcheck source=lib/authentik-ldap.sh
    . "$(dirname "${BASH_SOURCE[0]}")/lib/authentik-ldap.sh"
    SITE_DOMAIN="$(jq -r '.domain // empty' <<<"$(get_variant_config "" 2>/dev/null || echo '{}')")"
    [[ -n "${SITE_DOMAIN}" ]] || SITE_DOMAIN="$(jq -r '.tappaas.domain // empty' "${CONFIG_FILE:-/home/tappaas/config/configuration.json}" 2>/dev/null)"
    [[ -n "${SITE_DOMAIN}" ]] || die "cannot tell the site domain (identity's public name)"

    SECRETS="$(mktemp -d)"; chmod 700 "${SECRETS}"
    trap 'rm -rf "${SECRETS}"' EXIT
    ak_ldap_ensure "${VMNAME}" "https://identity.${SITE_DOMAIN}" "${SECRETS}" >/dev/null \
        || die "could not ensure the Authentik LDAP objects"
    if [[ ! -s "${SECRETS}/mailserver-ldap-bind.pw" ]] && ! on_vm "sudo test -s /etc/secrets/mailserver-ldap-bind.pw"; then
        info "  the VM has no service-account password: issuing a new one"
        ak_ldap_reissue_bind "${VMNAME}" "${SECRETS}" || die "could not issue the service account's password"
    fi

    changed=no
    for f in mailserver-ldap.env mailserver-ldap-bind.pw; do
        [[ -s "${SECRETS}/${f}" ]] || continue
        if ! on_vm "sudo cmp -s /dev/stdin /etc/secrets/${f}" < "${SECRETS}/${f}"; then
            on_vm "sudo install -d -m 0700 /etc/secrets && sudo install -m 0600 /dev/stdin /etc/secrets/${f}" < "${SECRETS}/${f}" \
                || die "could not write /etc/secrets/${f} on ${MAIL_HOST}"
            changed=yes
        fi
    done
    if [[ "${changed}" == yes ]] || [[ "$(on_vm 'systemctl is-active podman-authentik-ldap' 2>/dev/null)" != active ]]; then
        info "  restarting the LDAP outpost, Dovecot and Postfix"
        on_vm "sudo systemctl restart 'kresd@1.service' podman-authentik-ldap.service && sudo systemctl restart dovecot.service postfix-setup.service postfix.service" \
            || die "could not restart the mail services on ${MAIL_HOST}"
    fi
    for _i in $(seq 1 36); do
        on_vm "timeout 3 bash -c '</dev/tcp/127.0.0.1/3389'" 2>/dev/null && break
        [[ ${_i} -eq 36 ]] && die "the LDAP outpost does not answer on 127.0.0.1:3389 (journalctl -u podman-authentik-ldap)"
        sleep 5
    done
    info "  authBackend ldap: outpost answers; members of ${AK_LDAP_GROUP} log in with Authentik app passwords"
fi

# The server's domains: mailDomain, then extraDomains (the same list mailserver.nix
# and lib/dns-records.sh take: lower case, no repeats).
MAIL_DOMAIN="$(get_config_value 'mailDomain' '')"
MAIL_DOMAINS=()
if [[ -n "${MAIL_DOMAIN}" ]]; then
    MAIL_DOMAINS=("${MAIL_DOMAIN}")
    while IFS= read -r _d; do
        [[ -z "${_d}" || " ${MAIL_DOMAINS[*]} " == *" ${_d} "* ]] || MAIL_DOMAINS+=("${_d}")
    done < <(get_config_value 'extraDomains' '[]' | jq -r 'if type == "array" then .[] else empty end' 2>/dev/null | tr '[:upper:]' '[:lower:]')
fi

# First publication: a domain with no MX yet gets its records as soon as the DNS
# host's token is on the mothership. publish itself refuses a blocklisted domain
# or address and never removes mail records that are already there. Each domain
# on its own, so a domain added later is published by the next update.
_dns="$(dirname "${BASH_SOURCE[0]}")/lib/dns-records.sh"
# shellcheck source=lib/platform.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"
# certificateSource platform: the certificate first, so that the first publication
# already carries the DANE record of the real key (see the certificate step below).
CERT_SOURCE="$(get_config_value 'certificateSource' 'vm')"
if [[ -n "${MAIL_DOMAIN}" && "${CERT_SOURCE}" == platform ]]; then
    pf_mail_cert "${VMNAME}" "mail.${MAIL_DOMAIN}" "${MAIL_HOST}" \
        || warn "  mail.${MAIL_DOMAIN} keeps its placeholder certificate until this works; the next update tries again"
    # The VM holds no DNS credential in this mode: one left from the other is removed.
    on_vm "sudo rm -f /etc/secrets/acme-dns-credentials.env" || true
fi

# Without the module's own token file, the site's DNS provider through ca-manager
# (lib/platform.sh), where it covers every domain of the server.
_platform_dns=no
if [[ -n "${MAIL_DOMAIN}" && ! -s "${MAILSERVER_DNS_ENV:-/home/tappaas/secrets/mailserver-dns.env}" ]] && pf_can record-put; then
    _platform_dns=yes
    for _d in "${MAIL_DOMAINS[@]}"; do pf_provider "${_d}" || _platform_dns=no; done
fi
FIRST_PUBLISH=" "
if [[ -n "${MAIL_DOMAIN}" && "$(get_config_value 'dnsHost' '')" == cloudflare \
      && -s "${MAILSERVER_DNS_ENV:-/home/tappaas/secrets/mailserver-dns.env}" ]] || [[ "${_platform_dns}" == yes ]]; then
    for _d in "${MAIL_DOMAINS[@]}"; do
        grep -q '✓ @ MX' <<<"$("${_dns}" check "${VMNAME}" --domain "${_d}" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)" && continue
        info "  ${_d} has no mail records yet: publishing them"
        if "${_dns}" publish "${VMNAME}" --domain "${_d}"; then FIRST_PUBLISH+="${_d} "
        else warn "  not published: see the lines above, then '${_dns} publish ${VMNAME} --domain ${_d}'"; fi
    done
fi

# Certificate for a real mail domain. It names mail.<mailDomain> alone: extra domains
# point their MX at that name.
# certificateSource platform (pre-update.sh sets it where ca-manager can): issued on
# the mothership through the site's DNS provider and delivered to the VM, which holds
# no DNS credential; ca-manager's cert renew renews and redelivers it.
# Otherwise: DNS-01 on the VM with a credential the operator keeps on the mothership
# (lego's env format, limited to the mail domain's zone where the DNS host allows it).
# Never the site's own DNS credential.
ACME_ENV="${MAILSERVER_ACME_ENV:-/home/tappaas/secrets/mailserver-acme-dns.env}"
if [[ -n "${MAIL_DOMAIN}" && "${CERT_SOURCE}" != platform ]]; then
    if [[ ! -s "${ACME_ENV}" ]]; then
        warn "  no ${ACME_ENV}: mail.${MAIL_DOMAIN} keeps NixOS's placeholder certificate until it exists"
    else
        if ! on_vm "sudo cmp -s /dev/stdin /etc/secrets/acme-dns-credentials.env" < "${ACME_ENV}"; then
            on_vm "sudo install -d -m 0700 /etc/secrets && sudo install -m 0600 /dev/stdin /etc/secrets/acme-dns-credentials.env" < "${ACME_ENV}" \
                || die "could not write the DNS credential on ${MAIL_HOST}"
            info "  DNS credential installed"
        fi
        # Not issued yet: a first order, or one that failed before the DNS records
        # (the challenge alias among them) were published. Renewals are the timer's.
        if ! on_vm "sudo test -e '/var/lib/acme/mail.${MAIL_DOMAIN}/acme-success'"; then
            info "  ordering the certificate for mail.${MAIL_DOMAIN}"
            on_vm "sudo systemctl start 'acme-order-renew-mail.${MAIL_DOMAIN}.service' 2>/dev/null || sudo systemctl start 'acme-mail.${MAIL_DOMAIN}.service'" \
                || warn "  the certificate order failed — publish the DNS records (lib/dns-records.sh publish) and update again; journalctl -u 'acme-*mail.${MAIL_DOMAIN}*' on ${MAIL_HOST}"
        fi
    fi
fi

# The MTA-STS policy names were published by pre-update.sh and routed by network:proxy
# just before this; Caddy may still be getting their certificates. Wait for them (up to
# three minutes in all), so that this update already publishes each _mta-sts record.
if [[ -n "${MAIL_DOMAIN}" && "$(get_config_value 'mtaStsMode' 'enforce')" != none ]]; then
    _waiting=("${MAIL_DOMAINS[@]}")
    for _i in $(seq 1 18); do
        _left=()
        for _d in "${_waiting[@]}"; do
            curl -fsS --max-time 10 "https://mta-sts.${_d}/.well-known/mta-sts.txt" -o /dev/null 2>/dev/null || _left+=("${_d}")
        done
        _waiting=("${_left[@]+"${_left[@]}"}")
        [[ ${#_waiting[@]} -eq 0 ]] && break
        [[ ${_i} -eq 1 ]] && info "  waiting for the MTA-STS policy of ${_waiting[*]} to be served over HTTPS"
        sleep 10
    done
    [[ ${#_waiting[@]} -eq 0 ]] || warn "  the MTA-STS policy of ${_waiting[*]} is not served over HTTPS yet: its _mta-sts record follows at the next update (check and test.sh fail until then)"
fi

# Three records are the server's own to determine: the DKIM key, the DANE record
# of the certificate's key and the id of the MTA-STS policy. Once a domain's
# mail records have been published, these follow the server by themselves.
for _d in "${MAIL_DOMAINS[@]}"; do
    _seen="$("${_dns}" check "${VMNAME}" --domain "${_d}" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' || true)"
    if { [[ "${FIRST_PUBLISH}" == *" ${_d} "* ]] || grep -q '✓ @ MX' <<<"${_seen}"; } && grep -qE '✗ ([^ ]+\._domainkey TXT|_25\._tcp\.mail TLSA|_mta-sts TXT)' <<<"${_seen}"; then
        warn "  the server's DKIM key, DANE record or MTA-STS policy differs from DNS for ${_d}: publishing its records again"
        "${_dns}" publish "${VMNAME}" --domain "${_d}" \
            || warn "  could not publish: set the records that '${_dns} print ${VMNAME} --domain ${_d}' shows by hand"
    fi
done

# Heads-up, never a failure: a blocklisted domain or address is why mail "works"
# here and still lands in spam elsewhere.
if [[ -n "${MAIL_DOMAIN}" ]]; then
    # shellcheck source=lib/blocklists.sh
    . "$(dirname "${BASH_SOURCE[0]}")/lib/blocklists.sh"
    PUBLIC_IP="$(mail_public_ip "${VMNAME}")"
    while IFS=$'\t' read -r _level _text; do
        case "${_level}" in
            bad)  warn "  blocklist: ${_text}" ;;
            warn) info "  blocklist: ${_text}" ;;
        esac
    done < <(for _d in "${MAIL_DOMAINS[@]}"; do bl_domain "${_d}"; done; [[ -n "${PUBLIC_IP}" ]] && bl_ip "${PUBLIC_IP}")
fi

# Backups: five weeks unless the operator set a retention for this module.
if [[ -z "$(jq -r '.backup.retention // empty' "${CONFIG_DIR:-/home/tappaas/config}/${VMNAME}.json" 2>/dev/null)" ]]; then
    backup-manager modify "${VMNAME}" --retention 5w >/dev/null 2>&1 \
        && info "  backup retention set to five weeks" \
        || warn "  could not set the backup retention: backup-manager modify ${VMNAME} --retention 5w"
fi

# The webmail's own login, where a Nextcloud of the site has the opening for it.
# shellcheck source=lib/webmail-login.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/webmail-login.sh"
wm_converge "${MAIL_DOMAIN}"

# The site's own notices through this server, on every node, when asked for.
if [[ "$(get_config_value 'relaySiteNotices' 'false')" == true && -n "${MAIL_DOMAIN}" ]]; then
    # shellcheck disable=SC2046
    MAILSERVER_INSTANCE="${VMNAME}" "$(dirname "${BASH_SOURCE[0]}")/site-relay.sh" $(get_all_node_hostnames) \
        || warn "  a node could not be set up to relay the site's notices (site-relay.sh)"
fi

info "${GN}✓${CL} mailserver converged"
