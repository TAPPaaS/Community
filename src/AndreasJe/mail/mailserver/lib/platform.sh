#!/usr/bin/env bash
# TAPPaaS Module: mailserver — the site's own DNS records and certificates (ca-manager)
#
# Sourced by update.sh, pre-update.sh and lib/dns-records.sh. Where the mothership's
# ca-manager can do it, and a DNS provider is registered there for the domain, the
# module needs no DNS or certificate credential of its own:
#   - DNS records: `ca-manager record put --owner <instance> --file <records.json>`
#   - certificate: `ca-manager acme-cert issue`, then `cert deliver` to the VM;
#     ca-manager's `cert renew` (run on every mothership update) renews and redelivers
# Without that (an older ca-manager, no provider, or the module's own credential files
# present) the module works as before: its own Cloudflare token and lego on the VM.

# The ca-manager to call (tests point it at a stub).
PF_CA="${MAILSERVER_CA_MANAGER:-ca-manager}"
# Where the certificate lands on the VM, and who may read its key.
PF_CERT_DIR="/var/lib/mail-cert"
PF_CERT_AS="mail"
PF_CERT_GROUP="keys"
PF_CERT_RELOAD="postfix.service,dovecot.service"

# pf_can <capability>: the mothership's ca-manager offers it. This module asks for
# record-put and acme-cert. An older ca-manager has no `capabilities` verb: no.
pf_can() {
    command -v "${PF_CA}" >/dev/null 2>&1 || return 1
    "${PF_CA}" capabilities 2>/dev/null | tr -d '\r' | grep -qx -- "$1"
}

# pf_provider <domain>: a DNS provider is registered for it.
pf_provider() {
    "${PF_CA}" provider for "$1" >/dev/null 2>&1
}

# pf_records_json: reads "<fqdn> TAB <type> TAB <value>" lines on stdin and prints the
# list record put takes: {name, type, value, priority?, ttl}. MX carries its priority
# apart; every other value stays in its zone-file form.
pf_records_json() {
    jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | {name: .[0], type: .[1], value: .[2]}
        | if .type == "MX" then (.value | split(" ")) as $p | {name, type, priority: ($p[0] | tonumber), value: $p[1]} else . end
        | . + {ttl: 300}]'
}

# pf_records_put <owner> <file>: makes the owner's records exactly the file. Exit 3: no
# provider covers a name in it.
pf_records_put() {
    "${PF_CA}" record put --owner "$1" --file "$2"
}

# pf_mail_cert <name> <host>: the certificate for <name>, issued once by ca-manager
# through the domain's provider with a key kept across renewals (the published TLSA
# record stays true), then put on the VM with Postfix and Dovecot reloaded when it
# changed. Returns 1 with a message when it could not.
pf_mail_cert() {
    local name="$1" host="$2"
    if ! "${PF_CA}" status --json 2>/dev/null | jq -e --arg n "${name}" '.certificates[$n] // empty' >/dev/null; then
        info "  ordering the certificate for ${name} through the site's DNS provider"
        "${PF_CA}" acme-cert issue "${name}" --dns "${name}" --reuse-key \
            || { warn "  the certificate order for ${name} failed (ca-manager acme-cert issue ${name} --dns ${name} --reuse-key)"; return 1; }
    fi
    "${PF_CA}" cert deliver "${name}" --host "${host}" --dir "${PF_CERT_DIR}" --as "${PF_CERT_AS}" \
        --group "${PF_CERT_GROUP}" --reload "${PF_CERT_RELOAD}" >/dev/null \
        || { warn "  could not put the certificate on ${host} (ca-manager cert deliver ${name})"; return 1; }
    return 0
}
