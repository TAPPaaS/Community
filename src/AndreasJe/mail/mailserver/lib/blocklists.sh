#!/usr/bin/env bash
# TAPPaaS Module: mailserver — blocklist lookups (test F14)
#
# Sourced by preflight.sh, dns-records.sh, update.sh and test.sh. Each function
# prints one line per finding: <level><TAB><text>, level being
#   ok       not listed
#   warn     listed, and the owner can have it removed
#   bad      listed for abuse: mail from here is refused or junked by many receivers
#   unknown  the list did not give a usable answer
# Lookups go through the site's resolver. Spamhaus answers 127.255.255.x instead
# of a result when asked through a large public resolver; that is "unknown".

_bl_lookup() { getent ahostsv4 "$1" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' '; }
_bl_rev() { awk -F. '{print $4"."$3"."$2"."$1}' <<<"$1"; }

# bl_ip <ipv4>
bl_ip() {
    local ip="$1" r a codes found
    r="$(_bl_rev "${ip}")"
    codes="$(_bl_lookup "${r}.zen.spamhaus.org")"
    if [[ -z "${codes}" ]]; then printf 'ok\tSpamhaus: %s is not listed\n' "${ip}"; fi
    found=""
    for a in ${codes}; do
        case "${a}" in
            127.255.255.*) printf 'unknown\tSpamhaus did not answer through this resolver (%s)\n' "${a}"; found=1 ;;
            127.0.0.10|127.0.0.11) [[ "${found}" == *pbl* ]] || printf 'warn\tSpamhaus PBL: %s is in a range not meant to send mail directly. Not a spam listing, but Gmail and Microsoft refuse all mail from it until it is removed: the owner does that at check.spamhaus.org ("I am running my own mail server"), valid one year\n' "${ip}"; found+="pbl" ;;
            127.0.0.2|127.0.0.3|127.0.0.9) printf 'bad\tSpamhaus SBL: %s is listed as a spam source. Only the provider can have it removed: ask for another address\n' "${ip}"; found+="x" ;;
            127.0.0.4|127.0.0.5|127.0.0.6|127.0.0.7) printf 'bad\tSpamhaus XBL: %s was seen sending from an infected or abused machine. Ask the provider for another address\n' "${ip}"; found+="x" ;;
        esac
    done
    codes="$(_bl_lookup "${r}.b.barracudacentral.org")"
    if [[ "${codes}" == *127.0.0.2* ]]; then
        printf 'bad\tBarracuda: %s has a poor reputation, usually from an earlier tenant. Removal needs a Barracuda customer; a new address from the provider is quicker\n' "${ip}"
    else
        printf 'ok\tBarracuda: %s is not listed\n' "${ip}"
    fi
    codes="$(_bl_lookup "${r}.bl.spamcop.net")"
    if [[ "${codes}" == *127.0.0.2* ]]; then printf 'bad\tSpamCop: %s was reported for spam in the last day; it expires by itself when the reports stop\n' "${ip}"
    else printf 'ok\tSpamCop: %s is not listed\n' "${ip}"; fi
}

# bl_domain <domain>: the domain and every parent of it down to two labels.
# A listed parent covers every name under it, so the highest listed one is the
# finding; the names below it are not reported again.
bl_domain() {
    local d="$1" a codes what out="" unknown="" names=()
    while [[ "${d}" == *.* ]]; do names=("${d}" "${names[@]}"); d="${d#*.}"; done
    for d in "${names[@]}"; do
        codes="$(_bl_lookup "${d}.dbl.spamhaus.org")"
        what=""
        for a in ${codes}; do
            case "${a}" in
                127.255.255.*|127.0.1.255) unknown="${a}"; continue ;;
                127.0.1.2) what+="${what:+, }spam" ;;
                127.0.1.4) what+="${what:+, }phishing" ;;
                127.0.1.5) what+="${what:+, }malware" ;;
                127.0.1.6) what+="${what:+, }botnet control" ;;
                127.0.1.10?) what+="${what:+, }abuse of a legitimate domain" ;;
                *) what+="${what:+, }abuse (${a})" ;;
            esac
        done
        [[ -n "${what}" ]] || continue
        if [[ "${d}" == "$1" ]]; then out="$(printf 'bad\tSpamhaus DBL: %s is listed for %s. Mail from this domain is refused or junked' "${d}" "${what}")"
        else out="$(printf 'bad\tSpamhaus DBL: %s is listed for %s, and that covers every name under it, %s included. Use a domain of your own' "${d}" "${what}" "$1")"; fi
        break
    done
    if [[ -n "${out}" ]]; then printf '%s\n' "${out}"
    elif [[ -n "${unknown}" ]]; then printf 'unknown\tSpamhaus DBL did not answer through this resolver (%s)\n' "${unknown}"
    else printf 'ok\tSpamhaus DBL: %s and its parents are not listed\n' "$1"; fi
}

# mail_public_ip <instance>: the address mail comes from — the mail-relay satellite's
# that carries the instance, else the site's WAN address when its ports are on the WAN
# (natVia wan), else MAILSERVER_PUBLIC_IP. Empty when none is known.
mail_public_ip() {
    local f ip=""
    for f in "${CONFIG_DIR:-/home/tappaas/config}"/*.json; do
        ip="$(jq -r --arg m "$1" 'select((.roles // []) | index("mail-relay")) | select((.mailRelay.modules // []) | index($m)) | .address // empty' "${f}" 2>/dev/null)"
        [[ -n "${ip}" ]] && break
    done
    # Ports straight on the site's WAN (natVia wan): the site's own public IPv4,
    # site.json network.publicIp, or with "auto" what the firewall's WAN holds.
    if [[ -z "${ip}" ]]; then
        local cfgdir="${CONFIG_DIR:-/home/tappaas/config}" via pub
        via="$(jq -r '.config["network:nat"].natVia // .natVia // empty' "${cfgdir}/$1.json" 2>/dev/null)"
        if [[ "${via}" == wan ]]; then
            pub="$(jq -r '.network.publicIp // empty' "${cfgdir}/site.json" 2>/dev/null)"
            [[ "${pub}" =~ ^[0-9]+(\.[0-9]+){3}$ ]] && ip="${pub}"
            [[ -n "${ip}" ]] || ip="$(jq -r 'select(.private != true) | .ipv4 // empty' \
                "${TAPPAAS_WAN_ADDRESS_FILE:-/var/lib/tappaas/wan-address.json}" 2>/dev/null)"
        fi
    fi
    ip="${ip:-${MAILSERVER_PUBLIC_IP:-}}"
    [[ "${ip}" =~ ^[0-9]+(\.[0-9]+){3}$ ]] && echo "${ip}"
    return 0
}

# bl_worst: reads findings on stdin, prints the worst level (bad > warn > unknown > ok)
bl_worst() { awk -F'\t' 'BEGIN{r["ok"]=0;r["unknown"]=1;r["warn"]=2;r["bad"]=3;w="ok"} {if(r[$1]>r[w])w=$1} END{print w}'; }
