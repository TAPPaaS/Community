#!/usr/bin/env bash
# TAPPaaS Module: mailserver — before the update
#
# These values in the deployed config follow the site, so the update that comes
# next applies them:
# - the proxy route of the MTA-STS policy file: mta-sts.<mailDomain>, open to the
#   internet; closed while there is no mail domain or mtaStsMode is none. One more
#   route (proxyRoutes, name mta-sts-<domain>) for each of extraDomains
# - the public records of mta-sts.<each domain> through the site's ca-manager, so the
#   proxy can publish the policy names under any dnsMode
# - certificateSource: platform, once, where the mothership's ca-manager can issue the
#   certificate through the site's DNS provider and neither acmeDnsProvider nor the
#   module's own certificate credential (~/secrets/mailserver-acme-dns.env) is set
# - natDomain of network:nat: mail.<mailDomain>, so the name leads to this VM
#   from inside the site as well
# - ingress: openings for mail programs inside the site (clientZones) and for the
#   site's webmail (clientModules), where the zones allow them
# - outpostImage: the LDAP outpost must be the site's Authentik version (test F12),
#   pinned by its digest
#
# Usage: ./pre-update.sh <vmname>

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"
# shellcheck source=lib/platform.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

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

    # extraDomains: checked here, before the rebuild would refuse it. Each extra
    # domain's policy is the same file under mta-sts.<that domain>: a route of its
    # own in proxyRoutes, named mta-sts-<domain with dashes>. Other routes stay.
    extra="$(jq -c '.extraDomains // [] | if type == "array" then map(ascii_downcase) | unique else error("extraDomains must be a list") end' "${CFG}")" \
        || die "extraDomains must be a list of domain names"
    bad="$(jq -r --arg re '^[a-z0-9]([a-z0-9-]*[a-z0-9])?([.][a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' '.[] | select(test($re) | not)' <<<"${extra}")"
    [[ -z "${bad}" ]] || die "extraDomains: '${bad//$'\n'/"', '"}' is not a domain name"
    [[ -z "${domain}" && "${extra}" != "[]" ]] && warn "  extraDomains is ignored while mailDomain is not set"
    want='[]'
    if [[ -n "${domain}" && "$(get_config_value 'mtaStsMode' 'enforce')" != none ]]; then
        want="$(jq -c --arg p "${domain}" '[.[] | select(. != $p)
            | {name: ("mta-sts-" + gsub("[.]"; "-"))[0:63], domain: ("mta-sts." + .), port: 8080, proxyAllowedZones: ["internet"]}]' <<<"${extra}")"
    fi
    have="$(jq -c '[.config["network:proxy"].proxyRoutes // [] | .[] | select(.name | startswith("mta-sts-"))]' "${CFG}")"
    if [[ "${have}" != "${want}" ]]; then
        PROXY_FIELDS="${TAPPAAS_SRC:-/home/tappaas/TAPPaaS}/src/foundation/network/services/proxy/fields.json"
        # A route on a name of its own (proxyRoutes entry with a domain) needs network:proxy
        # from TAPPaaS commit 894f2600f (2 Dec 2026) on; an older one would publish it as
        # <name>.<environment domain>.
        if [[ "${want}" != "[]" ]] && ! jq -e '[.fields.proxyRoutes // {} | .. | objects | select(has("domain"))] | length > 0' "${PROXY_FIELDS}" >/dev/null 2>&1; then
            warn "  this site's network:proxy cannot route a name of its own (proxyRoutes with domain): no MTA-STS policy for $(jq -r 'map(.domain) | join(", ")' <<<"${want}") until TAPPaaS is updated (module-manager update tappaas-cicd); check and test.sh fail until then"
        else
            tmp="$(mktemp "${CFG}.XXXXXX")"
            jq --argjson w "${want}" '.config["network:proxy"].proxyRoutes = ([(.config["network:proxy"].proxyRoutes // [])[] | select(.name | startswith("mta-sts-") | not)] + $w)
                | if (.config["network:proxy"].proxyRoutes | length) == 0 then del(.config["network:proxy"].proxyRoutes) else . end' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
            rm -f "${tmp}"
            info "  MTA-STS policy routes of the extra domains: $(jq -r 'map(.domain) | join(", ") | if . == "" then "none" else . end' <<<"${want}")"
        fi
    fi

    # The public records of the policy names (mta-sts.<each domain>), through the site's
    # ca-manager, before network:proxy runs: Caddy gets a certificate only for a name that
    # is published, and the proxy itself publishes only under dnsMode per-service. The
    # owner and the names are the proxy's, so the two never undo each other.
    if [[ -n "${domain}" && "$(get_config_value 'mtaStsMode' 'enforce')" != none ]] \
        && command -v "${PF_CA}" >/dev/null 2>&1 && "${PF_CA}" record converge --help >/dev/null 2>&1; then
        mapfile -t pnames < <(pf_proxy_names "${CFG}" "$(get_config_value 'environment' '')")
        uncovered=()
        for n in "${pnames[@]}"; do pf_provider "${n}" || uncovered+=("${n}"); done
        if [[ ${#pnames[@]} -eq 0 ]]; then
            warn "  the environment of ${VMNAME} has no domain: network:proxy publishes no MTA-STS policy name"
        elif [[ ${#uncovered[@]} -gt 0 ]]; then
            warn "  ca-manager has no DNS provider for ${uncovered[*]}: no public record, so no MTA-STS policy there (ca-manager provider add); check and test.sh fail until it has"
        else
            rc=0; out="$(pf_proxy_records "${1:-${VMNAME}}" "${pnames[@]}" 2>&1)" || rc=$?
            if [[ ${rc} -eq 0 ]]; then info "  public records of ${pnames[*]}: in place"
            else warn "  ca-manager could not publish ${pnames[*]} (record converge exit ${rc}): $(tail -1 <<<"${out}")"; fi
        fi
    fi

    # Where the certificate comes from. Left alone once set, and never chosen while the
    # site set up the VM's own way (acmeDnsProvider, or its credential file): a site
    # that runs today keeps running as it does.
    src="$(jq -r '.certificateSource // empty' "${CFG}")"
    [[ -z "${src}" || "${src}" =~ ^(vm|platform)$ ]] || die "certificateSource '${src}' is not vm or platform"
    if [[ -n "${domain}" && -z "${src}" && -z "$(jq -r '.acmeDnsProvider // empty' "${CFG}")" \
          && ! -s "${MAILSERVER_ACME_ENV:-/home/tappaas/secrets/mailserver-acme-dns.env}" ]] \
       && pf_can acme-cert && pf_provider "mail.${domain}"; then
        tmp="$(mktemp "${CFG}.XXXXXX")"
        jq '.certificateSource = "platform"' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
        rm -f "${tmp}"
        info "  certificate of mail.${domain}: from the site's DNS provider through ca-manager; the mail VM holds no DNS credential"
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

# Inside openings. clientZones unset: every active client zone the mail server's
# zone takes openings from. clientModules unset: the site's nextcloud. A list names
# them; [] is none. A module also gets ManageSieve (4190), which is on only then.
ZONES="${CONFIG_DIR:-/home/tappaas/config}/zones.json"
if [[ -f "${CFG}" && -f "${ZONES}" ]]; then
    zone="$(get_config_value 'zone0' 'dmz')"
    zones="$(jq -c '.clientZones // empty' "${CFG}")"
    [[ -n "${zones}" ]] || zones="$(jq -c --arg z "${zone}" \
        '. as $all | [($all[$z]["pinhole-allowed-from"] // [])[] | select($all[.].type == "Client" and $all[.].state == "Active")]' "${ZONES}")"
    if [[ -z "$(jq -c '.clientZones // empty' "${CFG}")" ]]; then
        shut="$(jq -r --arg z "${zone}" '. as $all | [to_entries[] | select(.value.type == "Client" and .value.state == "Active") | .key]
            - ($all[$z]["pinhole-allowed-from"] // []) | join(", ")' "${ZONES}")"
        [[ -z "${shut}" ]] || info "  mail programs in ${shut} go through the public address: zone ${zone} takes no openings from there. To let a zone reach the server directly: network-manager modify ${zone} --set pinhole-allowed-from=<current list>,<zone>"
    fi
    named="$(jq -c '.clientModules // empty' "${CFG}")"
    mods='[]'
    for m in $(jq -r '.[]' <<<"${named:-[\"nextcloud\"]}"); do
        mz="$(jq -r '.zone0 // empty' "$(dirname "${CFG}")/${m}.json" 2>/dev/null || true)"
        if [[ -z "${mz}" ]]; then
            [[ -z "${named}" ]] || warn "  clientModules: no module ${m} on this site"
        elif jq -e --arg z "${zone}" --arg m "${mz}" '(.[$z]["pinhole-allowed-from"] // []) | index($m)' "${ZONES}" >/dev/null; then
            mods="$(jq -c --arg m "${m}" '. + [$m]' <<<"${mods}")"
        else
            warn "  ${m} gets no opening to the mail server: zone ${zone} takes none from ${mz}. To allow it: network-manager modify ${zone} --set pinhole-allowed-from=$(jq -r --arg z "${zone}" --arg m "${mz}" '(.[$z]["pinhole-allowed-from"] // []) + [$m] | join(",")' "${ZONES}")"
        fi
    done
    want="$(jq -cn --argjson z "${zones}" --argjson m "${mods}" \
        '[$z[] | {from: ., ports: [465, 587, 993], protocol: "TCP", description: "Mail programs in this zone reach the server directly"}]
       + [$m[] | {from: ., ports: [465, 587, 993, 4190], protocol: "TCP", description: "This module reaches the server directly, filters included"}]')"
    if [[ "$(jq -c '.config["network:rules"].ingress // []' "${CFG}")" != "${want}" ]] || jq -e 'has("ingress")' "${CFG}" >/dev/null; then
        tmp="$(mktemp "${CFG}.XXXXXX")"
        jq --argjson i "${want}" 'del(.ingress) | if ($i | length) == 0 then del(.config["network:rules"].ingress) else .config["network:rules"].ingress = $i end' "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
        rm -f "${tmp}"
        info "  inside openings to the mail server: $(jq -r '[.[].from] | join(", ") | if . == "" then "none" else . end' <<<"${want}")"
    fi
    # Port 4190 is one of the module's ports only while a module has that opening:
    # an update waits for every declared port to answer.
    sieve="$(jq -c 'length > 0' <<<"${mods}")"
    fix='def f: map(select(.port != 4190)) + (if $on then [{port: 4190, protocol: "TCP", description: "ManageSieve (filters, vacation replies), for modules of the site only"}] else [] end);
         if has("ports") then .ports |= f else .config["network:rules"].ports |= ((. // []) | f) end'
    if [[ "$(jq -c --argjson on "${sieve}" "${fix}" "${CFG}")" != "$(jq -c . "${CFG}")" ]]; then
        tmp="$(mktemp "${CFG}.XXXXXX")"
        jq --argjson on "${sieve}" "${fix}" "${CFG}" > "${tmp}" && cat "${tmp}" > "${CFG}"
        rm -f "${tmp}"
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
