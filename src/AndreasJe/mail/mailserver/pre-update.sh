#!/usr/bin/env bash
# TAPPaaS Module: mailserver — before the update
#
# The LDAP outpost must be the site's Authentik version (SPEC section 5, test
# F12). This sets outpostImage in the deployed config to the running Authentik's
# version, pinned by its digest, so the rebuild that follows pulls exactly that image.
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

repo="ghcr.io/goauthentik/ldap"
have="$(jq -r '.outpostImage // empty' "${CFG}")"
# Already this version, pinned by digest: nothing to do. A digest is resolved once
# per version, so a tag moved upstream later does not change what runs here.
[[ "${have}" == "${repo}:${ver}@sha256:"* ]] && exit 0

token="$(curl -fsS --max-time 15 "https://ghcr.io/token?scope=repository:goauthentik/ldap:pull" 2>/dev/null | jq -r '.token // empty')" || token=""
digest=""
if [[ -n "${token}" ]]; then
    digest="$(curl -fsSI --max-time 15 -H "Authorization: Bearer ${token}" \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
        "https://ghcr.io/v2/goauthentik/ldap/manifests/${ver}" 2>/dev/null \
        | awk -F': ' 'tolower($1) == "docker-content-digest" {print $2}' | tr -d '\r')" || digest=""
fi
if [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    want="${repo}:${ver}@${digest}"
else
    warn "  could not resolve the digest of ${repo}:${ver} — pinning by tag only"
    want="${repo}:${ver}"
fi
if [[ "${have}" != "${want}" ]]; then
    tmp="$(mktemp "${CFG}.XXXXXX")"
    jq --arg i "${want}" '.outpostImage = $i' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
    rm -f "${tmp}"
    info "  outpost image set to ${want}"
fi
