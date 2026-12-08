#!/usr/bin/env bash
# TAPPaaS Module: mailserver — DNS records of the mail domain (SPEC.md, DNS and deliverability)
#
#   dns-records.sh print   [vmname]   the records, one per line: <name> <type> <value>
#   dns-records.sh publish [vmname] [--force]
#                                     create or correct them at the DNS host. Refused
#                                     when the domain or the address is blocklisted
#                                     for abuse (lib/blocklists.sh); --force publishes anyway
#   dns-records.sh check   [vmname]   compare them with what public DNS answers
#   --domain <domain>                 only that one of the server's domains
#
# With extraDomains, each extra domain gets its own records, in its own zone: MX to
# mail.<mailDomain>, SPF, its DKIM key, DMARC, TLS-RPT, SRV and MTA-STS. The address,
# CAA, the certificate challenge, TLSA and reverse DNS belong to the server's name
# and stay with mailDomain alone.
#
# The public address is the mail-relay satellite's when one carries this module,
# else MAILSERVER_PUBLIC_IP. The DKIM key is read from the VM.
#
# `publish` speaks the API of the DNS host named by the field dnsHost: "cloudflare"
# (CF_DNS_API_TOKEN in ~/secrets/mailserver-dns.env, a token for that zone that
# stays on the mothership). With another DNS host, publish what `print` shows by hand.
# Without that file, where the mothership's ca-manager offers `record put` and a DNS
# provider is registered there for every domain of the server, publish hands the
# records to ca-manager instead (lib/platform.sh): the site's own DNS setup, and no
# token for this module.
# A domain must have one MX set, one SPF and one DMARC record: others found at the
# DNS host are listed, and removed only with --replace.
# CAA sits on mail.<domain>, so it binds the mail certificate and nothing else of a
# domain that also carries a site. With acmeChallengeAlias the certificate challenge
# is delegated by CNAME, and the VM needs no credential for this zone.
# The _mta-sts record is added once the policy file can be read at
# https://mta-sts.<domain>/ as the server holds it.
# In a DNSSEC-signed zone the TLSA record of the server's key is added (DANE). The
# key survives renewals; after a rebuild without its state, publish again.
# Not here: reverse DNS, which is set at the address's provider.

set -euo pipefail

FORCE=no; REPLACE=no; ONLY=""; ARGS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --force) FORCE=yes ;;
        --replace) REPLACE=yes ;;
        --domain) ONLY="$(tr '[:upper:]' '[:lower:]' <<<"${2:-}")"; shift ;;
        *) ARGS+=("$1") ;;
    esac
    shift
done
set -- "${ARGS[@]}"

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${2:-mailserver}" >/dev/null
# shellcheck source=blocklists.sh
. "$(dirname "${BASH_SOURCE[0]}")/blocklists.sh"
# shellcheck source=platform.sh
. "$(dirname "${BASH_SOURCE[0]}")/platform.sh"

CMD="${1:-print}"
VMNAME="$(get_config_value 'vmname' "${2:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
DOMAIN="$(get_config_value 'mailDomain' '')"
PROVIDER="$(get_config_value 'dnsHost' '')"
DNS_ENV="${MAILSERVER_DNS_ENV:-/home/tappaas/secrets/mailserver-dns.env}"
# Strict by default: only this server sends for the domain, and receivers are told to
# quarantine what fails. dmarcPolicy none (while moving a domain with other senders)
# or reject loosens or tightens it.
DMARC_POLICY="$(get_config_value 'dmarcPolicy' 'quarantine')"
[[ "${DMARC_POLICY}" =~ ^(none|quarantine|reject)$ ]] || die "dmarcPolicy '${DMARC_POLICY}' is not none, quarantine or reject"
SPF="v=spf1 mx -all"
CHALLENGE_ALIAS="$(get_config_value 'acmeChallengeAlias' '')"
SELECTOR="$(get_config_value 'dkimSelector' 'mail')"
[[ -n "${DOMAIN}" ]] || die "mailDomain is not set — there is nothing to publish for the placeholder domain"

# The server's domains: mailDomain first, then extraDomains as the server takes them
# (lower case, no repeats, never mailDomain again).
DOMAINS=("${DOMAIN}")
while IFS= read -r _d; do
    [[ -n "${_d}" ]] || continue
    [[ "${_d}" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || die "extraDomains: '${_d}' is not a domain name"
    [[ " ${DOMAINS[*]} " == *" ${_d} "* ]] || DOMAINS+=("${_d}")
done < <(get_config_value 'extraDomains' '[]' | jq -r 'if type == "array" then .[] else empty end' 2>/dev/null | tr '[:upper:]' '[:lower:]')
ALL_DOMAINS=("${DOMAINS[@]}")
if [[ -n "${ONLY}" ]]; then
    [[ " ${DOMAINS[*]} " == *" ${ONLY} "* ]] || die "${ONLY} is not one of this server's domains (${DOMAINS[*]})"
    DOMAINS=("${ONLY}")
fi
# D is the domain being worked on; DOMAIN stays the primary, whose name the server has.
D="${DOMAIN}"
RC=0
dmarc() { echo "v=DMARC1; p=${DMARC_POLICY}; rua=mailto:postmaster@${D}"; }

public_ip() {
    local ip; ip="$(mail_public_ip "${VMNAME}")"
    [[ -n "${ip}" ]] || die "no public address: no mail-relay satellite carries ${VMNAME}, and MAILSERVER_PUBLIC_IP is not set"
    echo "${ip}"
}

# dig from PATH, else from nixpkgs; empty when neither is to be had.
DIG="$(command -v dig || true)"
if [[ -z "${DIG}" ]]; then
    _digdir="$(mktemp -d)"; trap 'rm -rf "${_digdir}"' EXIT
    nix --extra-experimental-features 'nix-command flakes' build --out-link "${_digdir}/dig" nixpkgs#dig.dnsutils >/dev/null 2>&1 \
        && DIG="$(ls -d "${_digdir}"/dig*/bin/dig 2>/dev/null | head -1)"
fi

# TLSA "3 1 1" of the server's key, when a validating resolver vouches for the zone.
tlsa_value() {
    [[ -n "${DIG}" ]] || return 0
    "${DIG}" +noall +comments +dnssec MX "${DOMAIN}" @8.8.8.8 2>/dev/null | grep -qE 'flags:[^;]* ad[ ;]' || return 0
    local h
    h="$(ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "sudo mail-tlsa" 2>/dev/null | tr -d '[:space:]')"
    if [[ "${h}" =~ ^[0-9a-f]{64}$ ]]; then echo "3 1 1 ${h}"
    else warn "  the zone is signed, but the certificate's key could not be read on ${MAIL_HOST}: no TLSA record" >&2; fi
}

# The MTA-STS record, once the policy is served under the domain's name with a
# certificate that verifies, and is the one the server holds.
mta_sts_value() {
    local id seen
    [[ "$(get_config_value 'mtaStsMode' 'enforce')" != none ]] || return 0
    id="$(ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "mail-mta-sts-id" 2>/dev/null | tr -d '[:space:]')"
    [[ "${id}" =~ ^[0-9a-f]{20}$ ]] || return 0
    seen="$(curl -fsS --max-time 15 "https://mta-sts.${D}/.well-known/mta-sts.txt" 2>/dev/null | sha256sum | cut -c1-20)"
    if [[ "${seen}" == "${id}" ]]; then echo "v=STSv1; id=${id}"
    else warn "  the MTA-STS policy is not served at https://mta-sts.${D}/.well-known/mta-sts.txt as the server holds it: no _mta-sts record" >&2; fi
}

dkim_value() {
    ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "sudo cat /var/dkim/${D}.${SELECTOR}.txt" \
        | grep -o '"[^"]*"' | tr -d '"\n'
}

# name (relative to D, @ for D itself) <TAB> type <TAB> value
records() {
    [[ "${D}" == "${DOMAIN}" ]] || { extra_records; return; }
    local ip dkim tlsa sts; ip="$(public_ip)"; dkim="$(dkim_value)"; tlsa="$(tlsa_value)"; sts="$(mta_sts_value)"
    [[ "${dkim}" == v=DKIM1* ]] || die "could not read the DKIM key from ${MAIL_HOST}"
    printf '%s\t%s\t%s\n' \
        mail              A   "${ip}" \
        @                 MX  "10 mail.${DOMAIN}" \
        @                 TXT "${SPF}" \
        mail              TXT "v=spf1 a -all" \
        "${SELECTOR}._domainkey" TXT "${dkim}" \
        _dmarc            TXT "$(dmarc)" \
        _smtp._tls        TXT "v=TLSRPTv1; rua=mailto:postmaster@${DOMAIN}" \
        _imaps._tcp       SRV "0 1 993 mail.${DOMAIN}" \
        _submissions._tcp SRV "0 1 465 mail.${DOMAIN}" \
        _submission._tcp  SRV "0 1 587 mail.${DOMAIN}" \
        mail              CAA "0 issue \"letsencrypt.org; validationmethods=dns-01\""
    if [[ -n "${CHALLENGE_ALIAS}" ]]; then
        printf '%s\t%s\t%s\n' _acme-challenge.mail CNAME "${CHALLENGE_ALIAS}"
    fi
    if [[ -n "${tlsa}" ]]; then
        printf '%s\t%s\t%s\n' _25._tcp.mail TLSA "${tlsa}"
    fi
    if [[ -n "${sts}" ]]; then
        printf '%s\t%s\t%s\n' _mta-sts TXT "${sts}"
    fi
}

# An extra domain: mail for it goes to the server's one name, mail.<mailDomain>.
# Its reports go to its own postmaster@, so no cross-domain authorisation is needed.
# No CAA: the zone holds no name of the mail server's certificate. No TLSA: DANE is
# looked up at the MX host's name, _25._tcp.mail.<mailDomain>, and applies to this
# domain once its own zone is signed.
extra_records() {
    local dkim sts; dkim="$(dkim_value)"; sts="$(mta_sts_value)"
    [[ "${dkim}" == v=DKIM1* ]] || die "could not read the DKIM key of ${D} from ${MAIL_HOST} (/var/dkim/${D}.${SELECTOR}.txt)"
    printf '%s\t%s\t%s\n' \
        @                 MX  "10 mail.${DOMAIN}" \
        @                 TXT "${SPF}" \
        "${SELECTOR}._domainkey" TXT "${dkim}" \
        _dmarc            TXT "$(dmarc)" \
        _smtp._tls        TXT "v=TLSRPTv1; rua=mailto:postmaster@${D}" \
        _imaps._tcp       SRV "0 1 993 mail.${DOMAIN}" \
        _submissions._tcp SRV "0 1 465 mail.${DOMAIN}" \
        _submission._tcp  SRV "0 1 587 mail.${DOMAIN}"
    if [[ -n "${sts}" ]]; then
        printf '%s\t%s\t%s\n' _mta-sts TXT "${sts}"
    fi
}

# ── Cloudflare ───────────────────────────────────────────────────────────────
cf() {
    local m="$1" p="$2" out; shift 2
    out="$(curl -sS -X "${m}" -H "Authorization: Bearer ${CF_DNS_API_TOKEN}" -H 'Content-Type: application/json' \
            "https://api.cloudflare.com/client/v4${p}" "$@" 2>/dev/null)" || return 1
    if [[ "$(jq -r '.success' <<<"${out}" 2>/dev/null)" != true ]]; then
        error "    Cloudflare: $(jq -r '[.errors[]?.message] | join("; ")' <<<"${out}" 2>/dev/null | cut -c1-200)" >&2
        return 1
    fi
    printf '%s' "${out}"
}

publish_cloudflare() {
    [[ -s "${DNS_ENV}" ]] || die "no ${DNS_ENV} with CF_DNS_API_TOKEN (a token for the zone, DNS edit; it stays on the mothership)"
    # shellcheck disable=SC1090
    CF_DNS_API_TOKEN="$(. "${DNS_ENV}"; echo "${CF_DNS_API_TOKEN:-}")"
    [[ -n "${CF_DNS_API_TOKEN}" ]] || die "CF_DNS_API_TOKEN is not in ${DNS_ENV}"
    local zone="" zname="${D}" have name type value fq body rec id rc=0 stale
    while [[ "${zname}" == *.* ]]; do
        zone="$(cf GET "/zones?name=${zname}" | jq -r '.result[0].id // empty')" || true
        [[ -n "${zone}" ]] && break
        zname="${zname#*.}"
    done
    [[ -n "${zone}" ]] || die "no Cloudflare zone for ${D} that this token can see"
    have="$(cf GET "/zones/${zone}/dns_records?per_page=1000")" || die "cannot list the zone's records"

    # Records that would contradict ours: any other MX of the domain, a second SPF, a second DMARC.
    stale="$(jq -c --arg d "${D}" --arg mx "mail.${DOMAIN}" --arg spf "${SPF}" --arg dmarc "$(dmarc)" '
        [.result[] | select(
            (.type == "MX" and .name == $d and .content != $mx)
            or (.type == "TXT" and .name == $d and (.content | gsub("\""; "") | startswith("v=spf1")) and ((.content | gsub("\""; "")) != $spf))
            or (.type == "TXT" and .name == ("_dmarc." + $d) and ((.content | gsub("\""; "")) != $dmarc))
        ) | {id, type, name, content}]' <<<"${have}")"
    if [[ "$(jq 'length' <<<"${stale}")" -gt 0 ]]; then
        jq -r '.[] | "  \(.type) \(.name)  \(.content | .[0:90])"' <<<"${stale}" | while IFS= read -r l; do warn "  contradicts ours:${l}"; done
        if [[ "${REPLACE}" != yes ]]; then
            die "the records above would break SPF, DMARC or delivery next to ours — run again with --replace to remove them"
        fi
        for id in $(jq -r '.[].id' <<<"${stale}"); do
            cf DELETE "/zones/${zone}/dns_records/${id}" >/dev/null && info "  removed  $(jq -r --arg i "${id}" '.[] | select(.id == $i) | "\(.type) \(.name)"' <<<"${stale}")" || rc=1
        done
        have="$(jq -c --argjson s "${stale}" '.result |= map(select(.id as $i | $s | all(.id != $i)))' <<<"${have}")"
    fi

    jq -r --arg d "._domainkey.${D}" --arg ours "${SELECTOR}._domainkey.${D}" \
        '.result[] | select(.type == "TXT" and (.name | endswith($d)) and .name != $ours) | .name' <<<"${have}" \
        | while IFS= read -r name; do info "  an earlier DKIM key is still published: ${name} — remove it at the DNS host a week after the change"; done

    while IFS=$'\t' read -r name type value; do
        fq="${name}.${D}"; [[ "${name}" == "@" ]] && fq="${D}"
        case "${type}" in
            A|CNAME) body="$(jq -n --arg v "${value}" '{content: $v, proxied: false}')" ;;
            MX)  body="$(jq -n --arg v "${value}" '($v | split(" ")) as $p | {priority: ($p[0] | tonumber), content: $p[1]}')" ;;
            TXT) body="$(jq -n --arg v "${value}" '{content: ("\"" + $v + "\"")}')" ;;
            SRV) body="$(jq -n --arg v "${value}" '($v | split(" ")) as $p | {data: {priority: ($p[0]|tonumber), weight: ($p[1]|tonumber), port: ($p[2]|tonumber), target: $p[3]}}')" ;;
            CAA) body="$(jq -n --arg v "${value}" '($v | capture("^(?<f>[0-9]+) (?<t>[a-z]+) \"(?<val>.*)\"$")) as $c | {data: {flags: ($c.f | tonumber), tag: $c.t, value: $c.val}}')" ;;
            TLSA) body="$(jq -n --arg v "${value}" '($v | split(" ")) as $p | {data: {usage: ($p[0]|tonumber), selector: ($p[1]|tonumber), matching_type: ($p[2]|tonumber), certificate: $p[3]}}')" ;;
        esac
        body="$(jq -c --arg n "${fq}" --arg t "${type}" '. + {name: $n, type: $t, ttl: 300}' <<<"${body}")"
        # Ours is the record of that name and type; for the domain's own TXT, the SPF one.
        rec="$(jq -c --arg n "${fq}" --arg t "${type}" --arg d "${D}" '[.result[] | select(.name == $n and .type == $t)
                | select($t != "TXT" or $n != $d or (.content | gsub("\""; "") | startswith("v=spf1")))][0] // empty' <<<"${have}")"
        if [[ -z "${rec}" ]]; then
            cf POST "/zones/${zone}/dns_records" -d "${body}" >/dev/null && info "  created  ${name} ${type}" || { error "  ✗ could not create ${name} ${type}"; rc=1; }
        elif jq -e --argjson b "${body}" '($b.content // "" | gsub("\""; "")) as $c | $c != "" and (.content | gsub("\" \""; "") | gsub("\""; "")) == $c
                and (($b.priority // .priority) == .priority) and (($b.proxied // .proxied) == .proxied)' <<<"${rec}" >/dev/null; then
            info "  in place ${name} ${type}"
        else
            cf PUT "/zones/${zone}/dns_records/$(jq -r .id <<<"${rec}")" -d "${body}" >/dev/null && info "  set      ${name} ${type}" || { error "  ✗ could not update ${name} ${type}"; rc=1; }
        fi
    done < <(records)
    [[ ${rc} -eq 0 ]] || RC=1
}

# ── The site's DNS provider, through ca-manager ──────────────────────────────
# Used where there is no token file of this module's own, ca-manager offers
# `record put` and a provider is registered for every domain of the server.
platform_dns() {
    local d
    [[ ! -s "${DNS_ENV}" ]] || return 1
    pf_can record-put || return 1
    for d in "${ALL_DOMAINS[@]}"; do pf_provider "${d}" || return 1; done
}

# Before a domain's first publication: records at the DNS host that would contradict
# ours. ca-manager changes only the records it keeps for the server, so the others
# must go by hand; one taken over with `ca-manager record adopt` is replaced.
platform_contradictions() {
    local mx spf dmarc_seen bad=0
    [[ -n "${DIG}" ]] || return 0
    mx="$("${DIG}" +short MX "${D}" @1.1.1.1 | awk '{print $2}' | sed 's/\.$//')"
    grep -qxF "mail.${DOMAIN}" <<<"${mx}" && return 0
    spf="$("${DIG}" +short TXT "${D}" @1.1.1.1 | sed -e 's/" "//g' -e 's/"//g' | grep '^v=spf1' || true)"
    dmarc_seen="$("${DIG}" +short TXT "_dmarc.${D}" @1.1.1.1 | sed -e 's/" "//g' -e 's/"//g' | grep '^v=DMARC1' || true)"
    [[ -z "${mx}" ]] || { warn "  contradicts ours: MX ${D}  $(tr '\n' ' ' <<<"${mx}")"; bad=1; }
    if [[ -n "${spf}" && "${spf}" != "${SPF}" ]] && ! pf_owned "${VMNAME}" TXT "${D}" | grep -qxF "${spf}"; then
        warn "  contradicts ours: SPF ${D}  ${spf:0:90}"; bad=1
    fi
    if [[ -n "${dmarc_seen}" && "${dmarc_seen}" != "$(dmarc)" ]] && ! pf_owned "${VMNAME}" TXT "_dmarc.${D}" | grep -qxF "${dmarc_seen}"; then
        warn "  contradicts ours: DMARC _dmarc.${D}  ${dmarc_seen:0:90}"; bad=1
    fi
    [[ ${bad} -eq 0 ]] || die "the records above would break SPF, DMARC or delivery next to ours — remove them at the DNS host, then publish again"
}

# record put makes the owner's records exactly the file, so the file always holds
# every domain of the server, whatever --domain says. It takes no address record.
publish_platform() {
    local raw json rc=0
    raw="$(mktemp)"; json="$(mktemp)"
    for D in "${ALL_DOMAINS[@]}"; do
        platform_contradictions
        records > "${raw}.d"
        awk -F'\t' -v d="${D}" 'BEGIN{OFS="\t"} {print ($1 == "@" ? d : $1 "." d), $2, $3}' "${raw}.d" >> "${raw}"
    done
    pf_records_json < "${raw}" > "${json}"
    rm -f "${raw}" "${raw}.d"
    pf_records_put "${VMNAME}" "${json}" || rc=$?
    rm -f "${json}"
    case "${rc}" in
        0) info "  ${GN}✓${CL} records of ${ALL_DOMAINS[*]} handed to the site's DNS provider (ca-manager record put --owner ${VMNAME})" ;;
        3) error "  ✗ no DNS provider of the site covers every name, so nothing was written: set by hand what '$0 print ${VMNAME}' shows"; RC=1 ;;
        *) error "  ✗ ca-manager record put failed (exit ${rc})"; RC=1 ;;
    esac
    # The mail name's A record, never an AAAA. On the site's WAN, ca-manager knows the
    # address. Through a satellite the address is the satellite's, which needs a
    # ca-manager that publishes a name at an address it is given (capability
    # converge-address); with an older one that record is still set by hand.
    rc=0
    local via; via="$(get_config_value 'natVia' 'satellite')"
    if [[ "${via}" == wan ]]; then
        pf_mail_address "${VMNAME}" "mail.${DOMAIN}" || rc=$?
    elif pf_can converge-address; then
        pf_mail_address "${VMNAME}" "mail.${DOMAIN}" "$(public_ip)" || rc=$?
    else
        rc=-1
        warn "  the mail ports arrive through a satellite and this ca-manager cannot publish a name at another address (converge-address): set 'mail A $(public_ip)' at the DNS host by hand, and no AAAA"
    fi
    case "${rc}" in
        -1) ;;
        0) info "  ${GN}✓${CL} mail A at $([[ "${via}" == wan ]] && echo "the site's public IPv4" || echo "the satellite's address $(public_ip)"), no AAAA (ca-manager record converge --owner ${VMNAME}-mx --ipv4-only)" ;;
        3) error "  ✗ ca-manager has no provider or no public IPv4 for mail.${DOMAIN}: set 'mail A $(public_ip)' by hand, and no AAAA"; RC=1 ;;
        *) error "  ✗ ca-manager record converge failed for mail.${DOMAIN} (exit ${rc})"; RC=1 ;;
    esac
}

# Publishing is what makes the server send and receive real mail: not from a
# domain or an address that receivers already refuse.
publish_gate() {
    local findings level text worst
    # Nothing with a generated test password goes public.
    [[ "$(get_config_value 'authBackend' 'ldap')" != local ]] \
        || die "not publishing: authBackend is local (test accounts). Switch to ldap first"
    findings="$(for _gd in "${DOMAINS[@]}"; do bl_domain "${_gd}"; done; bl_ip "$(public_ip)")"
    worst="$(bl_worst <<<"${findings}")"
    while IFS=$'\t' read -r level text; do
        case "${level}" in
            bad)     error "  ✗ ${text}" ;;
            warn)    warn "  ${text}" ;;
            unknown) warn "  ? ${text}" ;;
        esac
    done <<<"${findings}"
    [[ "${worst}" != bad ]] && return 0
    if [[ "${FORCE}" == yes ]]; then warn "  --force: publishing although mail from here will be refused or junked by many receivers"; return 0; fi
    die "not publishing: the ✗ lines mean mail from here is refused or junked. Use another domain or address (lib/preflight.sh checks one before you switch), or --force for a test"
}

check() {
    local dig="${DIG}" name type value fq got rc=0
    [[ -n "${dig}" ]] || die "dig is not available"
    while IFS=$'\t' read -r name type value; do
        [[ "${name}" == _mta-sts ]] && continue   # check_mta_sts below
        fq="${name}.${D}"; [[ "${name}" == "@" ]] && fq="${D}"
        got="$("${dig}" +short "${type}" "${fq}" @1.1.1.1 | sed -e 's/" "//g' -e 's/"//g' -e 's/\.$//')"
        # dig prints the TLSA digest in capitals and in two parts
        if [[ "${type}" == TLSA ]]; then got="$(tr 'A-F' 'a-f' <<<"${got}" | tr -d ' ')"; value="${value// /}"; fi
        if grep -qxF -- "${value//\"/}" <<<"${got}"; then info "  ${GN}✓${CL} ${name} ${type}"
        else error "  ✗ ${name} ${type}: public DNS has '$(head -1 <<<"${got}" | cut -c1-60)'"; rc=1; fi
    done < <(records)
    [[ ${rc} -eq 0 ]] || RC=1
    check_mta_sts
    [[ "${D}" == "${DOMAIN}" ]] || return 0
    # The server sends and receives over IPv4 only: an AAAA record for its name makes
    # senders try IPv6, where SPF and reverse DNS fail.
    got="$("${dig}" +short AAAA "mail.${DOMAIN}" @1.1.1.1 | grep ':' | head -1 || true)"
    if [[ -z "${got}" ]]; then info "  ${GN}✓${CL} mail AAAA: none (the server is IPv4 only)"
    else error "  ✗ mail AAAA: public DNS has '${got}', but the server is IPv4 only — remove it at the DNS host"; RC=1; fi
    # Reverse DNS is cached for a day: after a change one public resolver may lag another.
    local other
    got="$("${dig}" +short -x "$(public_ip)" @1.1.1.1 | sed 's/\.$//')"
    other="$("${dig}" +short -x "$(public_ip)" @8.8.8.8 | sed 's/\.$//')"
    if [[ "${got}" == "mail.${DOMAIN}" && "${other}" == "${got}" ]]; then info "  ${GN}✓${CL} reverse DNS"
    elif [[ "${got}" == "mail.${DOMAIN}" || "${other}" == "mail.${DOMAIN}" ]]; then
        info "  ${GN}✓${CL} reverse DNS (changed recently: one public resolver still answers '$([[ "${got}" == "mail.${DOMAIN}" ]] && echo "${other}" || echo "${got}")')"
    else error "  ✗ reverse DNS of $(public_ip) is '${got}', not mail.${DOMAIN}"; RC=1; fi
}

# MTA-STS of the current domain, unless mtaStsMode is none: mta-sts.<domain> is
# public, the policy is served there over HTTPS with a certificate that verifies and
# is the one the server holds, and _mta-sts names its id. Any gap fails.
check_mta_sts() {
    [[ "$(get_config_value 'mtaStsMode' 'enforce')" != none ]] || return 0
    local id seen txt a
    id="$(ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "mail-mta-sts-id" 2>/dev/null | tr -d '[:space:]' || true)"
    a="$("${DIG}" +short A "mta-sts.${D}" @1.1.1.1 | grep -E '^[0-9.]+$' | head -1 || true)"
    if [[ -n "${a}" ]]; then info "  ${GN}✓${CL} mta-sts A: ${a}"
    else error "  ✗ mta-sts A: mta-sts.${D} is not in public DNS (the update has ca-manager publish it; see its output)"; RC=1; fi
    seen="$(curl -fsS --max-time 15 "https://mta-sts.${D}/.well-known/mta-sts.txt" 2>/dev/null | sha256sum | cut -c1-20 || true)"
    if [[ ! "${id}" =~ ^[0-9a-f]{20}$ ]]; then error "  ✗ mta-sts policy: could not read its id on ${MAIL_HOST}"; RC=1
    elif [[ "${seen}" == "${id}" ]]; then info "  ${GN}✓${CL} mta-sts policy served over HTTPS with a valid certificate"
    else error "  ✗ mta-sts policy: https://mta-sts.${D}/.well-known/mta-sts.txt is not readable with a valid certificate, or not the server's policy"; RC=1; fi
    txt="$("${DIG}" +short TXT "_mta-sts.${D}" @1.1.1.1 | sed -e 's/" "//g' -e 's/"//g' | grep '^v=STSv1' | head -1 || true)"
    if [[ "${txt}" == "v=STSv1; id=${id}" ]]; then info "  ${GN}✓${CL} _mta-sts TXT"
    else error "  ✗ _mta-sts TXT: public DNS has '${txt:-none}', the policy's id is ${id:-unknown}"; RC=1; fi
}

# Each domain in turn; a heading per domain only where there is more than one.
case "${CMD}" in
    print)   for D in "${DOMAINS[@]}"; do
                 [[ ${#DOMAINS[@]} -eq 1 ]] || { [[ "${D}" == "${DOMAINS[0]}" ]] || echo; echo "; ${D}"; }
                 records | awk -F'\t' '{printf "%-18s %-4s %s\n", $1, $2, $3}'
             done ;;
    publish) if platform_dns; then
                 publish_gate
                 info "${BOLD}mailserver: DNS records of ${ALL_DOMAINS[*]} through the site's DNS provider${CL}"
                 [[ -z "${ONLY}" || ${#ALL_DOMAINS[@]} -eq 1 ]] || info "  ca-manager keeps the server's records as one set: every domain is published"
                 publish_platform
                 exit ${RC}
             fi
             case "${PROVIDER}" in
                 cloudflare) publish_gate
                             for D in "${DOMAINS[@]}"; do
                                 info "${BOLD}mailserver: DNS records of ${D} at ${PROVIDER}${CL}"
                                 publish_cloudflare
                             done ;;
                 *) die "publish knows cloudflare (dnsHost is '${PROVIDER}') — publish what 'print' shows by hand" ;;
             esac ;;
    check)   for D in "${DOMAINS[@]}"; do
                 info "${BOLD}mailserver: DNS records of ${D} in public DNS${CL}"; check
             done ;;
    *)       die "usage: $0 print|publish|check [vmname] [--domain <domain>] [--force] [--replace]" ;;
esac
exit ${RC}
