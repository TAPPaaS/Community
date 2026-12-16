#!/usr/bin/env bash
# Static evaluation (SPEC.md, Tests): evaluate mailserver.nix the way update-os.sh builds it
# (non-flake <nixpkgs/nixos>), against stub baseline files and sample fields.
# Usage: tests/s3-eval.sh [nixpkgs-path]   (default: the mothership's <nixpkgs>)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NIXPKGS="${1:-$(nix-instantiate --find-file nixpkgs)}"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

cat > "${WORK}/stub.nix" <<'EOF'
{ ... }: {
  boot.loader.grub.device = "nodev";
  fileSystems."/" = { device = "/dev/sda1"; fsType = "ext4"; };
  system.stateVersion = "26.05";
}
EOF

prepare() {
    local name="$1" json="$2"
    mkdir -p "${WORK}/${name}"
    sed -e "s|/etc/nixos/hardware-configuration.nix|${WORK}/stub.nix|" \
        -e "s|/etc/nixos/tappaas-common.nix|${WORK}/stub.nix|" \
        -e "s|/etc/nixos/tappaas-backup.nix|${WORK}/stub.nix|" \
        "${HERE}/mailserver.nix" > "${WORK}/${name}/mailserver.nix"
    printf '%s\n' "${json}" > "${WORK}/${name}/mailserver.json"
}

# nix_eval <name> <attribute>: evaluate one attribute of the case's system
nix_eval() {
    nix-instantiate --eval --strict --json -I "nixpkgs=${NIXPKGS}" \
        -I "nixos-config=${WORK}/$1/mailserver.nix" '<nixpkgs/nixos>' -A "$2" 2>&1
}

eval_case() {
    local name="$1" json="$2" out
    prepare "${name}" "${json}"
    if out="$(nix_eval "${name}" config.system.build.toplevel.drvPath)"; then
        echo "  ✓ ${name}"
        grep -i "warning" <<<"${out}" | sed 's/^/    /' || true
    else
        echo "  ✗ ${name}"; sed 's/^/    /' <<<"${out}" | tail -15; return 1
    fi
}

# eval_same <name> <json> <json>: both settings build exactly the same system
eval_same() {
    local name="$1" a b
    prepare "${name}-a" "$2"; prepare "${name}-b" "$3"
    a="$(nix_eval "${name}-a" config.system.build.toplevel.drvPath)" || { echo "  ✗ ${name}"; tail -5 <<<"${a}" | sed 's/^/    /'; return 1; }
    b="$(nix_eval "${name}-b" config.system.build.toplevel.drvPath)" || { echo "  ✗ ${name}"; tail -5 <<<"${b}" | sed 's/^/    /'; return 1; }
    # The derivation path is the last line; warnings above it name each case's own file.
    if [[ "$(tail -1 <<<"${a}")" == "$(tail -1 <<<"${b}")" ]]; then echo "  ✓ ${name}"; else echo "  ✗ ${name}: the two settings build different systems"; return 1; fi
}

# eval_value <name> <json> <attribute> <expected JSON>: one value of the system, compared
eval_value() {
    local name="$1" got
    prepare "${name}" "$2"
    got="$(nix_eval "${name}" "$3")" || { echo "  ✗ ${name}"; tail -5 <<<"${got}" | sed 's/^/    /'; return 1; }
    if [[ "${got}" == "$4" ]]; then echo "  ✓ ${name}"; else echo "  ✗ ${name}: $3 is ${got}, expected $4"; return 1; fi
}

# eval_refused <name> <json> <text>: the build is refused with a message containing <text>
eval_refused() {
    local name="$1" out
    prepare "${name}" "$2"
    if out="$(nix_eval "${name}" config.system.build.toplevel.drvPath)"; then echo "  ✗ ${name}: accepted"; return 1; fi
    if grep -q -- "$3" <<<"${out}"; then echo "  ✓ ${name}"; else echo "  ✗ ${name}: refused for another reason"; tail -5 <<<"${out}" | sed 's/^/    /'; return 1; fi
}

# eval_contains <name> <json> <nix expression over c (the config)> <text>: the string the
# expression gives contains <text>
eval_contains() {
    local name="$1" got
    prepare "${name}" "$2"
    got="$(nix-instantiate --eval --strict --json -I "nixpkgs=${NIXPKGS}" -I "nixos-config=${WORK}/${name}/mailserver.nix" \
        -E "let c = (import <nixpkgs/nixos> { }).config; in $3" 2>&1)" || { echo "  ✗ ${name}"; tail -5 <<<"${got}" | sed 's/^/    /'; return 1; }
    if grep -qF -- "$4" <<<"$(jq -r . <<<"${got}")"; then echo "  ✓ ${name}"; else echo "  ✗ ${name}: no '$4' in"; jq -r . <<<"${got}" | sed 's/^/    /' | tail -20; return 1; fi
}

rc=0
eval_case defaults '{"vmname":"mailserver"}' || rc=1
eval_case placeholder-local '{"vmname":"mailserver","authBackend":"local","virusScanning":false}' || rc=1
eval_case loosened '{"vmname":"mailserver","mailDomain":"example.org","smtpLimits":false,"sendLimitPerHour":0,"virusScanning":false}' || rc=1
eval_case domain-local-clamav '{"vmname":"mailserver","mailDomain":"example.org","authBackend":"local","virusScanning":true}' || rc=1
eval_case placeholder-ldap '{"vmname":"mailserver","authBackend":"ldap","virusScanning":true}' || rc=1
eval_case domain-ldap-provider '{"vmname":"mailserver","mailDomain":"example.org","acmeDnsProvider":"cloudflare","authBackend":"ldap"}' || rc=1
eval_case env-instance-ldap '{"vmname":"mailserver-acme","mailDomain":"acme.example","authBackend":"ldap"}' || rc=1
eval_case ldap-postmaster '{"vmname":"mailserver","mailDomain":"example.org","authBackend":"ldap","postmasterTarget":"jane@example.org"}' || rc=1
eval_case ldap-login-cache '{"vmname":"mailserver","mailDomain":"example.org","authBackend":"ldap","loginCacheSeconds":120}' || rc=1
eval_case mta-sts-testing '{"vmname":"mailserver","mailDomain":"example.org","mtaStsMode":"testing"}' || rc=1
eval_case mta-sts-none '{"vmname":"mailserver","mailDomain":"example.org","mtaStsMode":"none"}' || rc=1
eval_case webmail-opening '{"vmname":"mailserver","mailDomain":"example.org","ingress":[{"from":"nextcloud","ports":[465,587,993,4190]}]}' || rc=1
eval_case webmail-login '{"vmname":"mailserver","mailDomain":"example.org","webmailLogin":true,"ingress":[{"from":"nextcloud","ports":[465,587,993,4190]}]}' || rc=1
# More than one mail domain (extraDomains). Unset or empty, the system is the same.
TWO='{"vmname":"mailserver","mailDomain":"example.org","extraDomains":["example.net"],"postmasterTarget":"jane@example.org"}'
eval_case two-domains-ldap "${TWO}" || rc=1
eval_case two-domains-local '{"vmname":"mailserver","mailDomain":"example.org","extraDomains":["Example.NET","example.net","example.org"],"authBackend":"local","virusScanning":false}' || rc=1
eval_same extra-domains-unset-is-empty '{"vmname":"mailserver","mailDomain":"example.org","authBackend":"ldap"}' \
    '{"vmname":"mailserver","mailDomain":"example.org","authBackend":"ldap","extraDomains":[]}' || rc=1
eval_same extra-domains-ignored-on-placeholder '{"vmname":"mailserver"}' '{"vmname":"mailserver","extraDomains":["example.net"]}' || rc=1
eval_value two-domains-domains "${TWO}" config.mailserver.domains '["example.org","example.net"]' || rc=1
eval_value two-domains-role-addresses "${TWO}" config.mailserver.forwards \
    '{"abuse@example.net":"jane@example.org","abuse@example.org":"jane@example.org","postmaster@example.net":"jane@example.org","postmaster@example.org":"jane@example.org"}' || rc=1
eval_value two-domains-ldap-lookup "${TWO}" config.mailserver.ldap.postfix.filter \
    '"(&(cn=%u)(memberOf=cn=mail-users,ou=groups,dc=mail,dc=tappaas))\ndomain = example.org, example.net\nresult_format = %s@example.org"' || rc=1
eval_value two-domains-local-aliases '{"vmname":"mailserver","mailDomain":"example.org","extraDomains":["example.net"],"authBackend":"local"}' \
    'config.mailserver.accounts."test1@example.org".aliases' '["test1@example.net"]' || rc=1
eval_value two-domains-mta-sts "${TWO}" 'config.services.nginx.virtualHosts."mta-sts.example.org".serverAliases' '["mta-sts.example.net"]' || rc=1
eval_value ipv4-only-outbound "${TWO}" config.services.postfix.settings.main.inet_protocols '"ipv4"' || rc=1
eval_refused extra-domain-malformed '{"vmname":"mailserver","mailDomain":"example.org","extraDomains":["not a domain"]}' 'extraDomains: each entry' || rc=1
# Where the certificate comes from (certificateSource). vm is the default; platform
# takes the files ca-manager delivers and runs no ACME client on the VM.
PF='{"vmname":"mailserver","mailDomain":"example.org","extraDomains":["example.net"],"certificateSource":"platform"}'
eval_case platform-certificate "${PF}" || rc=1
eval_same certificate-source-vm-is-default '{"vmname":"mailserver","mailDomain":"example.org"}' \
    '{"vmname":"mailserver","mailDomain":"example.org","certificateSource":"vm"}' || rc=1
eval_same certificate-source-ignored-on-placeholder '{"vmname":"mailserver"}' '{"vmname":"mailserver","certificateSource":"platform"}' || rc=1
eval_value platform-certificate-file "${PF}" config.mailserver.x509.certificateFile '"/var/lib/mail-cert/mail.pem"' || rc=1
eval_value platform-certificate-key "${PF}" config.mailserver.x509.privateKeyFile '"/var/lib/mail-cert/mail.key"' || rc=1
eval_value platform-no-acme-on-vm "${PF}" config.security.acme.certs '{}' || rc=1
eval_value platform-stand-in-certificate "${PF}" 'config.systemd.services.mail-platform-cert-placeholder.requiredBy' '["postfix.service","dovecot.service"]' || rc=1
# Aliases (mailAliases): Authentik groups mail-alias-<name>. Unset, false, or without
# Authentik logins, the system is the same.
AL='{"vmname":"mailserver","mailDomain":"example.org","extraDomains":["example.net"],"postmasterTarget":"jane@example.org","mailAliases":true}'
ALIAS_SCRIPT='builtins.concatStringsSep "" (map (d: d.text or "") c.systemd.services.postfix-setup.restartTriggers)'
eval_case aliases "${AL}" || rc=1
eval_same aliases-unset-is-false "${TWO}" "${TWO%\}},\"mailAliases\":false}" || rc=1
eval_same aliases-ignored-without-authentik '{"vmname":"mailserver","mailDomain":"example.org","authBackend":"local","virusScanning":false}' \
    '{"vmname":"mailserver","mailDomain":"example.org","authBackend":"local","virusScanning":false,"mailAliases":true}' || rc=1
eval_value aliases-delivery "${AL}" config.services.postfix.settings.main.virtual_alias_maps \
    '["hash:/etc/postfix/virtual","ldap:/run/postfix/ldap-mail-aliases.cf"]' || rc=1
eval_value aliases-send-as "${AL}" config.services.postfix.submissionOptions.smtpd_sender_login_maps \
    '"hash:/etc/postfix/vaccounts,ldap:/run/postfix/ldap-sender-login-map.cf,ldap:/run/postfix/ldap-mail-aliases.cf"' || rc=1
eval_value aliases-send-as-465 "${AL}" config.services.postfix.submissionsOptions.smtpd_sender_login_maps \
    '"hash:/etc/postfix/vaccounts,ldap:/run/postfix/ldap-sender-login-map.cf,ldap:/run/postfix/ldap-mail-aliases.cf"' || rc=1
eval_contains aliases-group-filter "${AL}" "${ALIAS_SCRIPT}" \
    'query_filter = (&(memberOf=cn=mail-alias-%u,ou=groups,dc=mail,dc=tappaas)(memberOf=cn=mail-users,ou=groups,dc=mail,dc=tappaas))' || rc=1
eval_contains aliases-every-domain "${AL}" "${ALIAS_SCRIPT}" 'domain = example.org, example.net' || rc=1
eval_contains aliases-env-instance '{"vmname":"mailserver-acme","mailDomain":"acme.example","mailAliases":true}' "${ALIAS_SCRIPT}" \
    'memberOf=cn=mail-acme-alias-%u,ou=groups,dc=mail,dc=tappaas)(memberOf=cn=mail-users-acme,' || rc=1
# Throwaway addresses: <user>+<anything> by default; recipientDelimiter "+-" adds <user>-<anything>.
eval_value plus-addressing "${TWO}" config.services.postfix.settings.main.recipient_delimiter '"+"' || rc=1
eval_value plus-addressing-dovecot "${TWO}" config.services.dovecot2.settings.recipient_delimiter '"+"' || rc=1
eval_same recipient-delimiter-plus-is-default "${TWO}" "${TWO%\}},\"recipientDelimiter\":\"+\"}" || rc=1
eval_value recipient-delimiter-dash "${TWO%\}},\"recipientDelimiter\":\"+-\"}" config.services.postfix.settings.main.recipient_delimiter '"+-"' || rc=1
eval_refused recipient-delimiter-malformed "${TWO%\}},\"recipientDelimiter\":\".\"}" 'recipientDelimiter:' || rc=1
# Redirects (mailRedirects): unset or false, the system is the same; on, the two
# tables follow the alias map, and the redirect transport skips the internet's TLS policy.
RD="${AL%\}},\"mailRedirects\":true}"
eval_case redirects "${RD}" || rc=1
eval_same redirects-unset-is-false "${AL}" "${AL%\}},\"mailRedirects\":false}" || rc=1
eval_value redirects-delivery "${RD}" config.services.postfix.settings.main.virtual_alias_maps \
    '["hash:/etc/postfix/virtual","ldap:/run/postfix/ldap-mail-aliases.cf","texthash:/var/lib/mail-redirects/redirect"]' || rc=1
eval_contains redirects-transport "${RD}" 'builtins.toJSON c.services.postfix.settings.main.transport_maps' \
    'texthash:/var/lib/mail-redirects/transport' || rc=1
eval_value redirects-transport-tls "${RD}" config.services.postfix.settings.master.redirect.args \
    '["-o","smtp_tls_security_level=may","-o","smtp_tls_policy_maps="]' || rc=1
exit ${rc}
