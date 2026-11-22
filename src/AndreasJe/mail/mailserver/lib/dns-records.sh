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
# else MAILSERVER_PUBLIC_IP. The DKIM key is read from the VM. `publish` speaks
# Dynu's API (acmeDnsProvider "dynu", key in the module's ACME env file); with
# another DNS host, publish what `print` shows by hand.
# Not here: reverse DNS (set at the address's provider) and MTA-STS (phase B5).

set -euo pipefail

FORCE=no; ARGS=()
for _a in "$@"; do [[ "${_a}" == --force ]] && FORCE=yes || ARGS+=("${_a}"); done
set -- "${ARGS[@]}"

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${2:-mailserver}" >/dev/null
# shellcheck source=blocklists.sh
. "$(dirname "${BASH_SOURCE[0]}")/blocklists.sh"

CMD="${1:-print}"
VMNAME="$(get_config_value 'vmname' "${2:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
DOMAIN="$(get_config_value 'mailDomain' '')"
PROVIDER="$(get_config_value 'acmeDnsProvider' 'desec')"
ACME_ENV="${MAILSERVER_ACME_ENV:-/home/tappaas/secrets/mailserver-acme-dns.env}"
[[ -n "${DOMAIN}" ]] || die "mailDomain is not set — there is nothing to publish for the placeholder domain"

public_ip() {
    local ip; ip="$(mail_public_ip "${VMNAME}")"
    [[ -n "${ip}" ]] || die "no public address: no mail-relay satellite carries ${VMNAME}, and MAILSERVER_PUBLIC_IP is not set"
    echo "${ip}"
}

dkim_value() {
    ssh -o BatchMode=yes -o ConnectTimeout=15 -o LogLevel=ERROR "tappaas@${MAIL_HOST}" "sudo cat /var/dkim/${DOMAIN}.mail.txt" \
        | grep -o '"[^"]*"' | tr -d '"\n'
}

# name (relative to the domain, @ for the domain itself) <TAB> type <TAB> value
records() {
    local ip dkim; ip="$(public_ip)"; dkim="$(dkim_value)"
    [[ "${dkim}" == v=DKIM1* ]] || die "could not read the DKIM key from ${MAIL_HOST}"
    printf '%s\t%s\t%s\n' \
        mail              A   "${ip}" \
        @                 MX  "10 mail.${DOMAIN}" \
        @                 TXT "v=spf1 mx ~all" \
        mail._domainkey   TXT "${dkim}" \
        _dmarc            TXT "v=DMARC1; p=none; rua=mailto:postmaster@${DOMAIN}" \
        _smtp._tls        TXT "v=TLSRPTv1; rua=mailto:postmaster@${DOMAIN}" \
        _imaps._tcp       SRV "0 1 993 mail.${DOMAIN}" \
        _submissions._tcp SRV "0 1 465 mail.${DOMAIN}" \
        _submission._tcp  SRV "0 1 587 mail.${DOMAIN}"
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

# Publishing is what makes the server send and receive real mail: not from a
# domain or an address that receivers already refuse.
publish_gate() {
    local findings level text worst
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
    local dig name type value fq got rc=0
    dig="$(command -v dig || true)"
    if [[ -z "${dig}" ]]; then
        local out; out="$(mktemp -d)"; trap 'rm -rf "${out}"' RETURN
        nix --extra-experimental-features 'nix-command flakes' build --out-link "${out}/dig" nixpkgs#dig.dnsutils >/dev/null 2>&1 || die "dig is not available"
        dig="$(ls -d "${out}"/dig*/bin/dig | head -1)"
    fi
    while IFS=$'\t' read -r name type value; do
        fq="${name}.${DOMAIN}"; [[ "${name}" == "@" ]] && fq="${DOMAIN}"
        got="$("${dig}" +short "${type}" "${fq}" @1.1.1.1 | sed -e 's/" "//g' -e 's/^"//' -e 's/"$//' -e 's/\.$//')"
        if grep -qxF -- "${value}" <<<"${got}"; then info "  ${GN}✓${CL} ${name} ${type}"
        else error "  ✗ ${name} ${type}: public DNS has '$(head -1 <<<"${got}" | cut -c1-60)'"; rc=1; fi
    done < <(records)
    got="$("${dig}" +short -x "$(public_ip)" @1.1.1.1 | sed 's/\.$//')"
    [[ "${got}" == "mail.${DOMAIN}" ]] && info "  ${GN}✓${CL} reverse DNS" || { error "  ✗ reverse DNS of $(public_ip) is '${got}', not mail.${DOMAIN}"; rc=1; }
    return ${rc}
}

case "${CMD}" in
    print)   records | awk -F'\t' '{printf "%-18s %-4s %s\n", $1, $2, $3}' ;;
    publish) [[ "${PROVIDER}" == dynu ]] || die "publish knows Dynu only (acmeDnsProvider is '${PROVIDER}') — publish what 'print' shows by hand"
             info "${BOLD}mailserver: DNS records of ${DOMAIN} at Dynu${CL}"; publish_gate; publish_dynu ;;
    check)   info "${BOLD}mailserver: DNS records of ${DOMAIN} in public DNS${CL}"; check ;;
    *)       die "usage: $0 print|publish|check [vmname] [--force]" ;;
esac
