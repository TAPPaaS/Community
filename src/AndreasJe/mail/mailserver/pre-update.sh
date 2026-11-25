#!/usr/bin/env bash
# TAPPaaS Module: mailserver — before the update
#
# Two values in the deployed config follow the site, so the update that comes next
# applies them:
# - the proxy route of the MTA-STS policy file: mta-sts.<mailDomain>, open to the
#   internet; closed while there is no mail domain or mtaStsMode is none
# - natDomain of network:nat: mail.<mailDomain>, so the name leads to this VM
#   from inside the site as well (TAPPaaS #964)
# - ingress: openings for mail programs inside the site, from the site's client
#   zones or from the zones named in clientZones
# - outpostImage: the LDAP outpost must be the site's Authentik version (SPEC
#   section 5, test F12), pinned by its digest
#
# Usage: ./pre-update.sh <vmname>

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

VMNAME="$(get_config_value 'vmname' "${1:-mailserver}")"
CFG="${CONFIG_DIR:-/home/tappaas/config}/${1:-${VMNAME}}.json"

if [[ -f "${CFG}" ]]; then
    domain="$(get_config_value 'mailDomain' '')"
    if [[ -n "${domain}" && "$(get_config_value 'mtaStsMode' 'enforce')" != none ]]; then
        route="$(jq -n --arg d "mta-sts.${domain}" '{proxyDomain: $d, proxyAllowedZones: ["internet"]}')"
    else
        route='{"proxyDomain": null, "proxyAllowedZones": ["none"]}'
    fi
    if ! jq -e --argjson r "${route}" '(.config["network:proxy"] // {}) as $p | $p.proxyDomain == $r.proxyDomain and $p.proxyAllowedZones == $r.proxyAllowedZones' "${CFG}" >/dev/null; then
        tmp="$(mktemp "${CFG}.XXXXXX")"
        jq --argjson r "${route}" '.config["network:proxy"] = ((.config["network:proxy"] // {}) + $r | with_entries(select(.value != null)))' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
        rm -f "${tmp}"
        info "  MTA-STS policy route: $(jq -r '.proxyDomain // "closed"' <<<"${route}")"
    fi
fi

# Inside the site the mail name must lead to this VM, not to the proxy: network:nat
# makes that record from natDomain, where the site's release knows the field.
NAT_FIELDS="${TAPPAAS_SRC:-/home/tappaas/TAPPaaS}/src/foundation/network/services/nat/fields.json"
if [[ -f "${CFG}" ]] && grep -q '"natDomain"' "${NAT_FIELDS}" 2>/dev/null; then
    want=""; [[ -n "${domain:-}" ]] && want="mail.${domain}"
    if [[ "$(jq -r '.config["network:nat"].natDomain // ""' "${CFG}")" != "${want}" ]]; then
        tmp="$(mktemp "${CFG}.XXXXXX")"
        jq --arg d "${want}" 'if $d == "" then del(.config["network:nat"].natDomain) else .config["network:nat"].natDomain = $d end' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
        rm -f "${tmp}"
        info "  inside name of the mail server: ${want:-none}"
    fi
fi

# Inside openings for mail programs. clientZones unset: every active client zone
# the mail server's zone takes openings from. A list: those zones; []: none.
ZONES="${CONFIG_DIR:-/home/tappaas/config}/zones.json"
if [[ -f "${CFG}" ]]; then
    zones="$(jq -c '.clientZones // empty' "${CFG}")"
    if [[ -z "${zones}" && -f "${ZONES}" ]]; then
        zones="$(jq -c --arg z "$(get_config_value 'zone0' 'dmz')" \
            '. as $all | [($all[$z]["pinhole-allowed-from"] // [])[] | select($all[.].type == "Client" and $all[.].state == "Active")]' "${ZONES}")"
    fi
    want="$(jq -c '[.[] | {from: ., ports: [465, 587, 993], protocol: "TCP", description: "Mail programs in this zone reach the server directly"}]' <<<"${zones:-[]}")"
    if [[ "$(jq -c '.config["network:rules"].ingress // []' "${CFG}")" != "${want}" ]] || jq -e 'has("ingress")' "${CFG}" >/dev/null; then
        tmp="$(mktemp "${CFG}.XXXXXX")"
        jq --argjson i "${want}" 'del(.ingress) | if ($i | length) == 0 then del(.config["network:rules"].ingress) else .config["network:rules"].ingress = $i end' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
        rm -f "${tmp}"
        info "  inside openings for mail programs: $(jq -r '[.[].from] | join(", ") | if . == "" then "none" else . end' <<<"${want}")"
    fi
fi

[[ "$(get_config_value 'authBackend' 'ldap')" == ldap ]] || exit 0

CREDS="${HOME}/.authentik-credentials.txt"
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
