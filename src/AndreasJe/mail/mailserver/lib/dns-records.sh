#!/usr/bin/env bash
# TAPPaaS Module: mailserver — DNS records of the mail domain (SPEC section 9)
#
#   dns-records.sh print   [vmname]   the records, one per line: <name> <type> <value>
#   dns-records.sh publish [vmname] [--force]
#                                     create or correct them at the DNS host. Refused
#                                     when the domain or the address is blocklisted
#                                     for abuse (lib/blocklists.sh); --force publishes anyway
#   dns-records.sh check   [vmname]   compare them with what public DNS answers
#
# The public address is the mail-relay satellite's when one carries this module,
# else MAILSERVER_PUBLIC_IP. The DKIM key is read from the VM.
#
# `publish` speaks the API of the DNS host named by the field dnsHost (default:
# acmeDnsProvider): "dynu" (key in the module's ACME env file) or "cloudflare"
# (CF_DNS_API_TOKEN in ~/secrets/mailserver-dns.env, a token for that zone that
# stays on the mothership). With another DNS host, publish what `print` shows by hand.
# A domain must have one MX set, one SPF and one DMARC record: others found at the
# DNS host are listed, and removed only with --replace.
# CAA sits on mail.<domain>, so it binds the mail certificate and nothing else of a
# domain that also carries a site. With acmeChallengeAlias the certificate challenge
# is delegated by CNAME, and the VM needs no credential for this zone.
# The _mta-sts record is added once the policy file can be read at
# https://mta-sts.<domain>/ as the server holds it.
# In a DNSSEC-signed zone the TLSA record of the server's key is added (DANE). The
# key survives renewals; after a rebuild without its state, publish again.
# Not here: reverse DNS (set at the address's provider) and MTA-STS (phase B5).

set -euo pipefail

FORCE=no; REPLACE=no; ARGS=()
for _a in "$@"; do
    case "${_a}" in --force) FORCE=yes ;; --replace) REPLACE=yes ;; *) ARGS+=("${_a}") ;; esac
done
set -- "${ARGS[@]}"

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${2:-mailserver}" >/dev/null
# shellcheck source=blocklists.sh
. "$(dirname "${BASH_SOURCE[0]}")/blocklists.sh"

CMD="${1:-print}"
VMNAME="$(get_config_value 'vmname' "${2:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
DOMAIN="$(get_config_value 'mailDomain' '')"
PROVIDER="$(get_config_value 'dnsHost' "$(get_config_value 'acmeDnsProvider' 'desec')")"
DNS_ENV="${MAILSERVER_DNS_ENV:-/home/tappaas/secrets/mailserver-dns.env}"
# Strict by default: only this server sends for the domain, and receivers are told to
# quarantine what fails. dmarcPolicy none (while moving a domain with other senders)
# or reject loosens or tightens it.
DMARC_POLICY="$(get_config_value 'dmarcPolicy' 'quarantine')"
[[ "${DMARC_POLICY}" =~ ^(none|quarantine|reject)$ ]] || die "dmarcPolicy '${DMARC_POLICY}' is not none, quarantine or reject"
SPF="v=spf1 mx -all"
DMARC="v=DMARC1; p=${DMARC_POLICY}; rua=mailto:postmaster@${DOMAIN}"
ACME_ENV="${MAILSERVER_ACME_ENV:-/home/tappaas/secrets/mailserver-acme-dns.env}"
CHALLENGE_ALIAS="$(get_config_value 'acmeChallengeAlias' '')"
SELECTOR="$(get_config_value 'dkimSelector' 'mail')"
[[ -n "${DOMAIN}" ]] || die "mailDomain is not set — there is nothing to publish for the placeholder domain"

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
    id="$(ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "mail-mta-sts-id" 2>/dev/null | tr -d '[:space:]')"
    [[ "${id}" =~ ^[0-9a-f]{20}$ ]] || return 0
    seen="$(curl -fsS --max-time 15 "https://mta-sts.${DOMAIN}/.well-known/mta-sts.txt" 2>/dev/null | sha256sum | cut -c1-20)"
    if [[ "${seen}" == "${id}" ]]; then echo "v=STSv1; id=${id}"
    else warn "  the MTA-STS policy is not served at https://mta-sts.${DOMAIN}/.well-known/mta-sts.txt as the server holds it: no _mta-sts record" >&2; fi
}

dkim_value() {
    ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "sudo cat /var/dkim/${DOMAIN}.${SELECTOR}.txt" \
        | grep -o '"[^"]*"' | tr -d '"\n'
}

# name (relative to the domain, @ for the domain itself) <TAB> type <TAB> value
records() {
    local ip dkim tlsa sts; ip="$(public_ip)"; dkim="$(dkim_value)"; tlsa="$(tlsa_value)"; sts="$(mta_sts_value)"
    [[ "${dkim}" == v=DKIM1* ]] || die "could not read the DKIM key from ${MAIL_HOST}"
    printf '%s\t%s\t%s\n' \
        mail              A   "${ip}" \
        @                 MX  "10 mail.${DOMAIN}" \
        @                 TXT "${SPF}" \
        mail              TXT "v=spf1 a -all" \
        "${SELECTOR}._domainkey" TXT "${dkim}" \
        _dmarc            TXT "${DMARC}" \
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

# Dynu answers 503 or 429 when calls come too fast: pace them and retry those.
# Any other refusal is final and shown.
dynu() {
    local m="$1" p="$2" i out code; shift 2
    for i in 1 2 3 4; do
        sleep 2
        out="$(curl -sS -X "${m}" -H "API-Key: ${DYNU_API_KEY}" -H 'Accept: application/json' -H 'Content-Type: application/json' \
                -w '\n%{http_code}' "https://api.dynu.com/v2${p}" "$@" 2>/dev/null)" || out=$'\n000'
        code="${out##*$'\n'}"; out="${out%$'\n'*}"
        case "${code}" in
            2*) printf '%s' "${out}"; return 0 ;;
            429|503|000) sleep $((i * 5)) ;;
            *) error "    Dynu answered ${code}: $(jq -r '.exception.message // .message // empty' <<<"${out}" 2>/dev/null | cut -c1-200)" >&2; return 1 ;;
        esac
    done
    error "    Dynu kept answering ${code} (throttled)" >&2
    return 1
}

publish_dynu() {
    [[ -s "${ACME_ENV}" ]] || die "no ${ACME_ENV} with DYNU_API_KEY"
    # shellcheck disable=SC1090
    DYNU_API_KEY="$(. "${ACME_ENV}"; echo "${DYNU_API_KEY:-}")"
    [[ -n "${DYNU_API_KEY}" ]] || die "DYNU_API_KEY is not in ${ACME_ENV}"
    local id have name type value node body rec rc=0 full=""
    id="$(dynu GET /dns | jq -r --arg d "${DOMAIN}" '.domains[] | select(.name == $d) | .id')"
    [[ -n "${id}" ]] || die "${DOMAIN} is not a domain of this Dynu account"
    have="$(dynu GET "/dns/${id}/record")"
    while IFS=$'\t' read -r name type value; do
        node="${name}"; [[ "${node}" == "@" ]] && node=""
        case "${type}" in
            A)   body="$(jq -n --arg v "${value}" '{ipv4Address: $v}')" ;;
            MX)  body="$(jq -n --arg v "${value}" '($v | split(" ")) as $p | {priority: ($p[0] | tonumber), host: $p[1]}')" ;;
            TXT) body="$(jq -n --arg v "${value}" '{textData: $v}')" ;;
            SRV) body="$(jq -n --arg v "${value}" '($v | split(" ")) as $p | {priority: ($p[0]|tonumber), weight: ($p[1]|tonumber), port: ($p[2]|tonumber), host: $p[3]}')" ;;
            *)   error "  ✗ not published: ${name} ${type} (not offered through Dynu's API here)"; rc=1; continue ;;
        esac
        body="$(jq -c --arg n "${node}" --arg t "${type}" '. + {nodeName: $n, recordType: $t, ttl: 300, state: true, group: ""}' <<<"${body}")"
        # One record per name and type; the domain's own TXT is matched as the SPF record.
        rec="$(jq -c --arg n "${node}" --arg t "${type}" '[.dnsRecords[] | select(.nodeName == $n and .recordType == $t)
                | select($t != "TXT" or $n != "" or ((.textData // "") | startswith("v=spf1")))][0] // empty' <<<"${have}")"
        if [[ -z "${rec}" ]]; then
            if [[ -n "${full}" ]]; then error "  ✗ not published: ${name} ${type}"
            elif dynu POST "/dns/${id}/record" -d "${body}" >/dev/null 2>&1; then info "  created  ${name} ${type}"
            else
                # Dynu's free plan answers 503 to every record beyond its limit (four of
                # ours, seen 2026-11): say it once and do not retry the rest.
                error "  ✗ Dynu refuses more records for ${DOMAIN} (its free plan stops at four): not published: ${name} ${type}"
                full=1; rc=1
            fi
        elif jq -e --argjson b "${body}" '. as $r | $b | to_entries | all(.key == "ttl" or .key == "group" or ($r[.key] == .value))' <<<"${rec}" >/dev/null; then
            info "  in place ${name} ${type}"
        else
            if dynu POST "/dns/${id}/record/$(jq -r .id <<<"${rec}")" -d "${body}" >/dev/null; then info "  updated  ${name} ${type}"
            else error "  ✗ could not update ${name} ${type}"; rc=1; fi
        fi
    done < <(records)
    return ${rc}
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
    local zone="" zname="${DOMAIN}" have name type value fq body rec id rc=0 stale
    while [[ "${zname}" == *.* ]]; do
        zone="$(cf GET "/zones?name=${zname}" | jq -r '.result[0].id // empty')" || true
        [[ -n "${zone}" ]] && break
        zname="${zname#*.}"
    done
    [[ -n "${zone}" ]] || die "no Cloudflare zone for ${DOMAIN} that this token can see"
    have="$(cf GET "/zones/${zone}/dns_records?per_page=1000")" || die "cannot list the zone's records"

    # Records that would contradict ours: any other MX of the domain, a second SPF, a second DMARC.
    stale="$(jq -c --arg d "${DOMAIN}" --arg mx "mail.${DOMAIN}" --arg spf "${SPF}" --arg dmarc "${DMARC}" '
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

    jq -r --arg d "._domainkey.${DOMAIN}" --arg ours "${SELECTOR}._domainkey.${DOMAIN}" \
        '.result[] | select(.type == "TXT" and (.name | endswith($d)) and .name != $ours) | .name' <<<"${have}" \
        | while IFS= read -r name; do info "  an earlier DKIM key is still published: ${name} — remove it at the DNS host a week after the change"; done

    while IFS=$'\t' read -r name type value; do
        fq="${name}.${DOMAIN}"; [[ "${name}" == "@" ]] && fq="${DOMAIN}"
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
        rec="$(jq -c --arg n "${fq}" --arg t "${type}" --arg d "${DOMAIN}" '[.result[] | select(.name == $n and .type == $t)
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
    return ${rc}
}

# Publishing is what makes the server send and receive real mail: not from a
# domain or an address that receivers already refuse.
publish_gate() {
    local findings level text worst
    # Gate G3: nothing with a generated test password goes public.
    [[ "$(get_config_value 'authBackend' 'ldap')" != local ]] \
        || die "not publishing: authBackend is local (test accounts). Switch to ldap first"
    findings="$(bl_domain "${DOMAIN}"; bl_ip "$(public_ip)")"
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
        fq="${name}.${DOMAIN}"; [[ "${name}" == "@" ]] && fq="${DOMAIN}"
        got="$("${dig}" +short "${type}" "${fq}" @1.1.1.1 | sed -e 's/" "//g' -e 's/"//g' -e 's/\.$//')"
        # dig prints the TLSA digest in capitals and in two parts
        if [[ "${type}" == TLSA ]]; then got="$(tr 'A-F' 'a-f' <<<"${got}" | tr -d ' ')"; value="${value// /}"; fi
        if grep -qxF -- "${value//\"/}" <<<"${got}"; then info "  ${GN}✓${CL} ${name} ${type}"
        else error "  ✗ ${name} ${type}: public DNS has '$(head -1 <<<"${got}" | cut -c1-60)'"; rc=1; fi
    done < <(records)
    # Reverse DNS is cached for a day: after a change one public resolver may lag another.
    local other
    got="$("${dig}" +short -x "$(public_ip)" @1.1.1.1 | sed 's/\.$//')"
    other="$("${dig}" +short -x "$(public_ip)" @8.8.8.8 | sed 's/\.$//')"
    if [[ "${got}" == "mail.${DOMAIN}" && "${other}" == "${got}" ]]; then info "  ${GN}✓${CL} reverse DNS"
    elif [[ "${got}" == "mail.${DOMAIN}" || "${other}" == "mail.${DOMAIN}" ]]; then
        info "  ${GN}✓${CL} reverse DNS (changed recently: one public resolver still answers '$([[ "${got}" == "mail.${DOMAIN}" ]] && echo "${other}" || echo "${got}")')"
    else error "  ✗ reverse DNS of $(public_ip) is '${got}', not mail.${DOMAIN}"; rc=1; fi
    return ${rc}
}

case "${CMD}" in
    print)   records | awk -F'\t' '{printf "%-18s %-4s %s\n", $1, $2, $3}' ;;
    publish) info "${BOLD}mailserver: DNS records of ${DOMAIN} at ${PROVIDER}${CL}"
             case "${PROVIDER}" in
                 dynu)       publish_gate; publish_dynu ;;
                 cloudflare) publish_gate; publish_cloudflare ;;
                 *) die "publish knows dynu and cloudflare (dnsHost is '${PROVIDER}') — publish what 'print' shows by hand" ;;
             esac ;;
    check)   info "${BOLD}mailserver: DNS records of ${DOMAIN} in public DNS${CL}"; check ;;
    *)       die "usage: $0 print|publish|check [vmname] [--force] [--replace]" ;;
esac
