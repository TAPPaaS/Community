#!/usr/bin/env bash
# TAPPaaS Module: mailserver — the site's own DNS records and certificates (ca-manager)
#
# Sourced by update.sh, pre-update.sh and lib/dns-records.sh. Where the mothership's
# ca-manager can do it, and a DNS provider is registered there for the domain, the
# module needs no DNS or certificate credential of its own:
#   - DNS records: `ca-manager record put --owner <instance> --file <records.json>`;
#     the mail name's A record (never an AAAA) by
#     `ca-manager record converge --owner <instance>-mx mail.<mailDomain> --ipv4-only`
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
PF_CERT_RELOAD="postfix,dovecot"

# pf_can <capability>: the mothership's ca-manager offers it. This module asks for
# record-put and acme-cert. An older ca-manager has no `capabilities` verb: no.
pf_can() {
    command -v "${PF_CA}" >/dev/null 2>&1 || return 1
    "${PF_CA}" capabilities --json 2>/dev/null | jq -e --arg c "$1" '.capabilities // [] | index($c)' >/dev/null 2>&1
}

# pf_provider <domain>: a DNS provider is registered for it.
pf_provider() {
    "${PF_CA}" provider for "$1" >/dev/null 2>&1
}

# pf_owned <instance> <type> <name>: the values of the records of that type and name
# that ca-manager keeps for the instance (made by it, or taken over with
# `record adopt`). record put replaces them, so they never stand in its way.
pf_owned() {
    "${PF_CA}" record list --owner "$1" --json 2>/dev/null \
        | jq -r --arg t "$2" --arg n "$3" '.[] | select(.type == $t and .name == $n) | .data // empty' 2>/dev/null || true
}

# pf_records_json: reads "<fqdn> TAB <type> TAB <value>" lines on stdin and prints the
# list record put takes: {name, type, value, priority?, ttl}. MX and SRV carry their
# priority apart (SRV's value is then "<weight> <port> <target>"); every other value
# stays in its zone-file form. Address records are not record put's: see pf_mail_address.
pf_records_json() {
    jq -R -s -c '[split("\n")[] | select(length > 0) | split("\t") | {name: .[0], type: .[1], value: .[2]}
        | select(.type != "A" and .type != "AAAA")
        | if .type == "MX" or .type == "SRV" then (.value | split(" ")) as $p
            | {name, type, priority: ($p[0] | tonumber), value: ($p[1:] | join(" "))} else . end
        | . + {ttl: 300}]'
}

# pf_mail_address <instance> <name> [<ipv4>]: the A record of the mail name at the site's public
# IPv4, and no AAAA: the server is IPv4 only. An owner of its own, because the flag
# covers every name of an owner and network:proxy converges the module's other names
# without it. Exit 3: no provider, or no public IPv4 known. With <ipv4> (a satellite's
# address): at that address instead of the site's; needs the capability converge-address.
pf_mail_address() {
    if [[ -n "${3:-}" ]]; then "${PF_CA}" record converge --owner "$1-mx" "$2" --ipv4-only --address "$3"
    else "${PF_CA}" record converge --owner "$1-mx" "$2" --ipv4-only; fi
}

# pf_proxy_names <config-file> <environment>: the public names network:proxy gives the
# module, as its proxy_public_records computes them: proxyDomain (else
# <vmname>.<environment domain>), each proxyRoutes entry's own domain (else
# <name>.<environment domain>), and proxyAliases. Nothing when the environment has
# no domain: the proxy then publishes nothing either.
pf_proxy_names() {
    local cfg="$1" env="$2" base json primary
    base="$(get_variant_config "${env}" 2>/dev/null | jq -r '.domain // empty' 2>/dev/null)" || base=""
    [[ -n "${base}" ]] || return 0
    json="$(jq 'if (.config | type) == "object" then reduce (.config | to_entries[]) as $s (.; . * $s.value) | del(.config) else . end' "${cfg}")"
    primary="$(jq -r --arg d "${base}" '.proxyDomain // ((.vmname // "mailserver") + "." + $d)' <<<"${json}")"
    printf '%s\n' "${primary}"
    jq -r --arg d "${base}" '(.proxyRoutes // [] | .[] | ((.domain // "") | ascii_downcase) as $x | if $x != "" then $x else .name + "." + $d end),
        (.proxyAliases // [] | .[] | ascii_downcase)' <<<"${json}"
}

# pf_proxy_records <owner> <name>...: the public A and AAAA records of the module's
# proxy names at the site's public address, as network:proxy makes them (same owner,
# same names, no --ipv4-only: the proxy serves IPv6 too), but before the proxy runs,
# so that Caddy finds the names published under every dnsMode. Exit 3: no provider,
# or no public address known.
pf_proxy_records() {
    local owner="$1"; shift
    "${PF_CA}" record converge --owner "${owner}" "$@"
}

# pf_records_put <owner> <file>: makes the owner's records exactly the file. Exit 3: no
# provider covers a name in it.
pf_records_put() {
    "${PF_CA}" record put --owner "$1" --file "$2"
}

# pf_mail_cert <certificate> <fqdn> <host>: the certificate <certificate> (ca-manager's
# name for it: the instance) for <fqdn>, issued once through the domain's provider with
# a key kept across renewals (the published TLSA record stays true), then put on the VM
# with Postfix and Dovecot reloaded when it changed. Returns 1 with a message when it
# could not.
pf_mail_cert() {
    local name="$1" fqdn="$2" host="$3" rc=0
    if ! "${PF_CA}" status --json 2>/dev/null | jq -e --arg n "${name}" '.certificates[$n] // empty' >/dev/null; then
        info "  ordering the certificate for ${fqdn} through the site's DNS provider"
        "${PF_CA}" acme-cert issue "${name}" --dns "${fqdn}" --reuse-key || rc=$?
        if [[ ${rc} -eq 3 ]]; then
            warn "  ca-manager has no usable DNS provider for ${fqdn}: set certificateSource vm, with acmeDnsProvider and ~/secrets/mailserver-acme-dns.env"
            return 1
        elif [[ ${rc} -ne 0 ]]; then
            warn "  the certificate order for ${fqdn} failed (ca-manager acme-cert issue ${name} --dns ${fqdn} --reuse-key)"; return 1
        fi
    fi
    "${PF_CA}" cert deliver "${name}" --host "${host}" --dir "${PF_CERT_DIR}" --as "${PF_CERT_AS}" \
        --group "${PF_CERT_GROUP}" --reload "${PF_CERT_RELOAD}" >/dev/null \
        || { warn "  could not put the certificate for ${fqdn} on ${host} (ca-manager cert deliver ${name})"; return 1; }
    return 0
}
