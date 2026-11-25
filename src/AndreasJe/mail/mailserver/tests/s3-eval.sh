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

eval_case() {
    local name="$1" json="$2"
    mkdir -p "${WORK}/${name}"
    sed -e "s|/etc/nixos/hardware-configuration.nix|${WORK}/stub.nix|" \
        -e "s|/etc/nixos/tappaas-common.nix|${WORK}/stub.nix|" \
        -e "s|/etc/nixos/tappaas-backup.nix|${WORK}/stub.nix|" \
        "${HERE}/mailserver.nix" > "${WORK}/${name}/mailserver.nix"
    printf '%s\n' "${json}" > "${WORK}/${name}/mailserver.json"
    if out="$(nix-instantiate --eval --strict -I "nixpkgs=${NIXPKGS}" \
            -I "nixos-config=${WORK}/${name}/mailserver.nix" '<nixpkgs/nixos>' \
            -A config.system.build.toplevel.drvPath 2>&1)"; then
        echo "  ✓ ${name}"
        grep -i "warning" <<<"${out}" | sed 's/^/    /' || true
    else
        echo "  ✗ ${name}"; sed 's/^/    /' <<<"${out}" | tail -15; return 1
    fi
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
eval_case webmail-login '{"vmname":"mailserver","mailDomain":"example.org","ingress":[{"from":"nextcloud","ports":[465,587,993,4190]}]}' || rc=1
eval_case webmail-login-off '{"vmname":"mailserver","mailDomain":"example.org","webmailLogin":false,"ingress":[{"from":"nextcloud","ports":[465,587,993,4190]}]}' || rc=1
exit ${rc}
