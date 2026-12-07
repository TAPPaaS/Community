#!/usr/bin/env bash
# TAPPaaS Module: mailserver — is this domain and this address fit for mail?
#
# Run it before installing, with the domain you plan to use and the public IPv4
# mail will come from (the satellite's, or the site's own). It changes nothing.
#
#   preflight.sh <mail-domain> <public-ipv4> [--via <ssh-host>] [--server <name>]
#
# --via tests outbound port 25 from that host (the satellite: root@<address>)
# instead of from this site.
# --server is the mail server's name when it is not mail.<mail-domain>: for one of
# extraDomains, mail.<mailDomain>, which the reverse DNS names.
# Exit: 0 ready · 1 fixable (it says how) · 2 pick another domain or address

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=blocklists.sh
. "${HERE}/blocklists.sh"

DOMAIN="${1:-}"; IP="${2:-}"; VIA=""; SERVER=""
shift 2 2>/dev/null || true
while [[ $# -gt 0 ]]; do
    case "$1" in
        --via) VIA="${2:-}"; shift ;;
        --server) SERVER="${2:-}"; shift ;;
        *) DOMAIN="" ;;
    esac
    shift
done
SERVER="${SERVER:-mail.${DOMAIN}}"
if [[ ! "${DOMAIN}" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ || ! "${IP}" =~ ^[0-9]+(\.[0-9]+){3}$ || ! "${SERVER}" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
    echo "usage: $0 <mail-domain> <public-ipv4> [--via <ssh-host>] [--server <name>]" >&2; exit 2
fi

G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; B=$'\e[1m'; N=$'\e[0m'
[[ -t 1 ]] || { G=""; Y=""; R=""; B=""; N=""; }
WORST=ok
say() {  # say <level> <text>
    case "$1" in
        ok)      echo "  ${G}✓${N} $2" ;;
        warn)    echo "  ${Y}!${N} $2"; [[ "${WORST}" == bad ]] || WORST=warn ;;
        bad)     echo "  ${R}✗${N} $2"; WORST=bad ;;
        unknown) echo "  ? $2" ;;
    esac
}
findings() { local level text; while IFS=$'\t' read -r level text; do say "${level}" "${text}"; done; }

echo "${B}Mail preflight: ${DOMAIN} from ${IP}${N}"

echo "Domain"
findings < <(bl_domain "${DOMAIN}")
# A name under a shared suffix (free dynamic DNS, hosting subdomains) shares its
# reputation with every other customer of that suffix.
psl="$(curl -fsS --max-time 20 https://publicsuffix.org/list/public_suffix_list.dat 2>/dev/null | sed -n '/BEGIN PRIVATE DOMAINS/,$p')"
if [[ -z "${psl}" ]]; then
    say unknown "could not fetch the Public Suffix List to check for a shared suffix"
else
    d="${DOMAIN#*.}"; shared=""
    while [[ "${d}" == *.* ]]; do
        grep -qxF -- "${d}" <<<"${psl}" && { shared="${d}"; break; }
        d="${d#*.}"
    done
    if [[ -n "${shared}" ]]; then
        say warn "${DOMAIN} is a name under ${shared}, a suffix shared by that provider's customers: its reputation is theirs too, and such suffixes are often blocklisted. Use a domain you registered yourself"
    else
        say ok "${DOMAIN} is not under a shared suffix"
    fi
fi

echo "Address"
findings < <(bl_ip "${IP}")
# Asked of a public resolver: the site's own may hold yesterday's answer for a day.
DIG="$(command -v dig || true)"
if [[ -z "${DIG}" ]]; then
    TOOLS="$(mktemp -d)"; trap 'rm -rf "${TOOLS}"' EXIT
    nix --extra-experimental-features 'nix-command flakes' build --out-link "${TOOLS}/dig" nixpkgs#dig.dnsutils >/dev/null 2>&1 \
        && DIG="$(ls -d "${TOOLS}"/dig*/bin/dig 2>/dev/null | head -1)"
fi
if [[ -n "${DIG}" ]]; then
    ptr="$("${DIG}" +short -x "${IP}" @1.1.1.1 | sed 's/\.$//' | head -1)"
    fwd="$("${DIG}" +short A "${SERVER}" @1.1.1.1 | head -1)"
else
    ptr="$(getent hosts "${IP}" | awk '{print $2; exit}')"
    fwd="$(getent ahostsv4 "${SERVER}" | awk '{print $1; exit}')"
fi
if [[ "${ptr}" == "${SERVER}" && "${fwd}" == "${IP}" ]]; then
    say ok "reverse DNS and ${SERVER} point at each other"
else
    say warn "reverse DNS of ${IP} is '${ptr:-none}' and ${SERVER} is '${fwd:-not published}': set the address's reverse DNS to ${SERVER} at its provider, and publish the A record. Receivers refuse mail without the pair"
fi

echo "Outbound port 25"
probe='timeout 10 bash -c "</dev/tcp/gmail-smtp-in.l.google.com/25"'
if [[ -n "${VIA}" ]]; then
    if ssh -o BatchMode=yes -o ConnectTimeout=10 "${VIA}" "${probe}" 2>/dev/null; then say ok "open from ${VIA}"
    else say warn "blocked from ${VIA}: ask the provider to open outbound port 25 (many block it on new accounts)"; fi
else
    if eval "${probe}" 2>/dev/null; then say ok "open from this site: mail can be sent directly, without a satellite"
    else say warn "blocked from this site: its provider blocks outbound mail, so mail must leave through a mail-relay satellite. Test the satellite with --via root@<address>"; fi
fi

echo
case "${WORST}" in
    ok)   echo "${G}${B}Ready.${N} This domain and address are fit for mail."; exit 0 ;;
    warn) echo "${Y}${B}Fixable.${N} Do what the ! lines say, then run this again."; exit 1 ;;
    *)    echo "${R}${B}Not suitable.${N} The ✗ lines cannot be fixed from here: pick another domain or address before going public."; exit 2 ;;
esac
