#!/usr/bin/env bash
# TAPPaaS Module: mailserver — before the update
#
# The LDAP outpost must be the site's Authentik version (SPEC section 5, test
# F12). This sets outpostImage in the deployed config to the running Authentik's
# version, so the rebuild that follows pulls the matching image.
#
# Usage: ./pre-update.sh <vmname>

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

VMNAME="$(get_config_value 'vmname' "${1:-mailserver}")"
[[ "$(get_config_value 'authBackend' 'local')" == ldap ]] || exit 0

CREDS="${HOME}/.authentik-credentials.txt"
CFG="${CONFIG_DIR:-/home/tappaas/config}/${1:-${VMNAME}}.json"
[[ -f "${CREDS}" && -f "${CFG}" ]] || { warn "  outpost version not checked (no ${CREDS} or ${CFG})"; exit 0; }

ver="$(curl -fsS --max-time 15 -H "Authorization: Bearer $(grep '^token=' "${CREDS}" | cut -d= -f2-)" \
        "$(grep '^url=' "${CREDS}" | cut -d= -f2-)/api/v3/admin/version/" 2>/dev/null | jq -r '.version_current // empty')" || ver=""
if [[ ! "${ver}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    warn "  Authentik did not tell its version — the outpost image stays as it is"
    exit 0
fi

want="ghcr.io/goauthentik/ldap:${ver}"
have="$(jq -r '.outpostImage // empty' "${CFG}")"
if [[ "${have}" != "${want}" ]]; then
    tmp="$(mktemp "${CFG}.XXXXXX")"
    jq --arg i "${want}" '.outpostImage = $i' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
    rm -f "${tmp}"
    info "  outpost image set to ${want} (Authentik ${ver})"
fi
