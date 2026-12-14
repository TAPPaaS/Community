#!/usr/bin/env bash
# TAPPaaS Module: mailserver — tests (SPEC.md, Tests)
#
# The F tier (function, hardening, public path) and the D tier (mail flow and login).
# Mail is sent and read from the mothership against the VM's zone address, so the
# relay and login rules are tested as an outside client meets them.
#
# Two depths, as the platform asks for them (test-module.sh exports TAPPAAS_TEST_DEEP):
# - quick (the default, and what every update runs before and after): the F and N
#   checks, and the D checks that need no test account: a wrong login is a 535,
#   relay, submission without login and an unknown recipient are refused, TLS floor.
#   It creates nothing and waits for nothing; about a minute.
# - deep (TAPPAAS_TEST_DEEP=1 or --deep): also the mail flow and logins end to end
#   with temporary Authentik users. One wait for the directory to see the users and
#   the alias group, one greylist time for every inbound delivery; about ten minutes.
#
# Usage: ./test.sh [--deep] [vmname]
# Exit: 0 all passed, 1 a check failed, 2 the VM cannot be reached

set -uo pipefail

DEEP="${TAPPAAS_TEST_DEEP:-0}"
_args=()
for _a in "$@"; do if [[ "${_a}" == --deep ]]; then DEEP=1; else _args+=("${_a}"); fi; done
set -- "${_args[@]}"
[[ "${DEEP}" == 1 ]] || DEEP=0

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

VMNAME="$(get_config_value 'vmname' "${1:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
DOMAIN="$(get_config_value 'mailDomain' 'invalid.example')"
AUTH_BACKEND="$(get_config_value 'authBackend' 'ldap')"
LOGIN_CACHE="$(get_config_value 'loginCacheSeconds' '0')"
VIRUS="$(get_config_value 'virusScanning' 'true')"
# extraDomains, as the server takes them: lower case, no repeats, never mailDomain.
EXTRA=()
if [[ "${DOMAIN}" != invalid.example ]]; then
    while IFS= read -r _d; do
        [[ -z "${_d}" || "${_d}" == "${DOMAIN}" || " ${EXTRA[*]} " == *" ${_d} "* ]] || EXTRA+=("${_d}")
    done < <(get_config_value 'extraDomains' '[]' | jq -r 'if type == "array" then .[] else empty end' 2>/dev/null | tr '[:upper:]' '[:lower:]')
fi
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)

PASS=0; FAIL=0; SKIP=0
pass() { PASS=$((PASS+1)); info "    ${GN}✓${CL} $*"; }
fail() { FAIL=$((FAIL+1)); error "    ✗ $*"; }
skip() { SKIP=$((SKIP+1)); info "    ⊘ SKIP: $*"; }
on_vm() { ssh "${SSH_OPTS[@]}" "tappaas@${MAIL_HOST}" "$@"; }
# now: the clock every wait is measured against. nap <s>: a wait that a TERM or Ctrl-C
# ends at once (bash runs a trap only after a foreground command, so not plain sleep).
now() { date +%s; }
NAP_PID=""
nap() { sleep "$1" & NAP_PID=$!; wait "${NAP_PID}"; NAP_PID=""; }

WORK="$(mktemp -d)"; chmod 700 "${WORK}"
# Everything the run makes is undone on every way out: a pass, a failed check, an
# exit 2, Ctrl-C or a TERM from the caller. ak_cleanup is set once there is
# something in Authentik to delete.
BG_PIDS=()
cleanup() {
    local p; for p in "${BG_PIDS[@]}" ${NAP_PID}; do kill "${p}" 2>/dev/null || true; done
    declare -F ak_cleanup >/dev/null && ak_cleanup
    rm -rf "${WORK}"
}
trap cleanup EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

info "${BOLD}mailserver tests on ${MAIL_HOST} (mail domain ${DOMAIN}${EXTRA[*]:+, also ${EXTRA[*]}}), $([[ ${DEEP} == 1 ]] && echo deep || echo "quick: --deep adds the mail flow end to end")${CL}"
on_vm true 2>/dev/null || { error "cannot reach ${MAIL_HOST} over SSH"; exit 2; }
# MAILSERVER_TEST_ADDR points the mail checks at another address, e.g. the public one.
# IPv4: the server speaks IPv4 only, and the mothership may have no IPv6 route into its zone.
IP="${MAILSERVER_TEST_ADDR:-$(getent ahostsv4 "${MAIL_HOST}" | awk '{print $1; exit}')}"

# tool <name> <nixpkgs attr>: the binary from PATH, else from nixpkgs (the mothership has neither by default)
tool() {
    command -v "$1" 2>/dev/null && return
    local out="${WORK}/tool-$1"   # an out-link keeps it from the store GC for the run
    nix --extra-experimental-features 'nix-command flakes' build --out-link "${out}" "nixpkgs#$2" >/dev/null 2>&1 || return 1
    local d; for d in "${out}" "${out}-bin"; do [[ -x "${d}/bin/$1" ]] && { echo "${d}/bin/$1"; return 0; }; done; return 1
}
SWAKS="$(tool swaks swaks)" || true; OPENSSL="$(tool openssl openssl.bin)" || true
[[ -n "${SWAKS}" && -n "${OPENSSL}" ]] || { error "swaks or openssl is not available"; exit 2; }
swaks() { "${SWAKS}" --server "${IP}" --helo test.invalid --timeout 20 "$@" 2>&1; }

# ── F: local part ────────────────────────────────────────────────────────────
info "  F: services, ports, certificate, queue, disk"
for unit in postfix dovecot rspamd redis-rspamd; do
    [[ "$(on_vm "systemctl is-active ${unit}" 2>/dev/null)" == active ]] && pass "F1 ${unit} active" || fail "F1 ${unit} not active"
done
[[ "${VIRUS}" == true ]] && { [[ "$(on_vm 'systemctl is-active clamav-daemon' 2>/dev/null)" == active ]] && pass "F1 clamav-daemon active" || fail "F1 clamav-daemon not active"; }

listening="$(on_vm "ss -Hltn | awk '{print \$4}' | sed 's/.*://' | sort -un | tr '\n' ' '")"
for p in 25 465 587 993; do [[ " ${listening} " == *" ${p} "* ]] && pass "F2 ${p} listening" || fail "F2 ${p} not listening"; done
for p in 110 143 995; do
    if [[ " ${listening} " == *" ${p} "* ]]; then fail "F3 ${p} listening"
    elif timeout 5 bash -c "</dev/tcp/${IP}/${p}" 2>/dev/null; then fail "F3 ${p} reachable"
    else pass "F3 ${p} closed"; fi
done

cert="$(timeout 10 "${OPENSSL}" s_client -connect "${IP}:993" -servername "mail.${DOMAIN}" </dev/null 2>/dev/null | "${OPENSSL}" x509 -noout -subject -issuer -enddate 2>/dev/null)"
if [[ "${DOMAIN}" != invalid.example && "${cert}" != *"Let's Encrypt"* ]]; then
    fail "F4 mail.${DOMAIN} is not served a Let's Encrypt certificate ($(sed -n 's/^issuer=//p' <<<"${cert}"))"
elif [[ "${cert}" == *"mail.${DOMAIN}"* ]]; then
    left=$(( ($(date -d "$(sed -n 's/^notAfter=//p' <<<"${cert}")" +%s) - $(date +%s)) / 86400 ))
    [[ ${left} -gt 14 ]] && pass "F4 certificate for mail.${DOMAIN}, ${left} days left" || fail "F4 certificate expires in ${left} days"
else
    fail "F4 no certificate for mail.${DOMAIN} on 993 (${cert:-none})"
fi

old="$(on_vm "sudo find /var/lib/postfix/queue/deferred -type f -mmin +240 2>/dev/null | wc -l")"
[[ "${old:-1}" -eq 0 ]] && pass "F10 no deferred mail older than 4 hours" || fail "F10 ${old} deferred message(s) older than 4 hours"
use="$(on_vm "df --output=pcent /var/vmail | tail -1 | tr -dc 0-9")"
[[ "${use:-100}" -lt 80 ]] && pass "F11 mail volume at ${use} %" || fail "F11 mail volume at ${use} %"

# F14: blocklists. Told, never failed — a listing is not a fault of this module,
# and must not roll an update back.
if [[ "${DOMAIN}" != invalid.example ]]; then
    # shellcheck source=lib/blocklists.sh
    . "$(dirname "${BASH_SOURCE[0]}")/lib/blocklists.sh"
    PUBLIC_IP="$(mail_public_ip "${VMNAME}")"
    listed=0
    while IFS=$'\t' read -r _level _text; do
        case "${_level}" in
            bad)     warn "    ! F14 ${_text}"; listed=1 ;;
            warn)    info "    ! F14 ${_text}"; listed=1 ;;
            unknown) info "    ? F14 ${_text}" ;;
        esac
    done < <(for _d in "${DOMAIN}" "${EXTRA[@]}"; do bl_domain "${_d}"; done; [[ -n "${PUBLIC_IP}" ]] && bl_ip "${PUBLIC_IP}")
    [[ ${listed} -eq 0 ]] && pass "F14 ${DOMAIN}${EXTRA[*]:+ ${EXTRA[*]}}${PUBLIC_IP:+ and ${PUBLIC_IP}} are on no blocklist"
fi

# The public address is the site's own WAN address, and this machine sits behind that
# same firewall: a probe to it from here never reaches the mail server, because the
# firewall does not loop its own WAN address back inside (no hairpin NAT). The checks
# that probe the public address skip then, or use the server's own log instead.
ME=""; OWN_WAN=""; OWN_WAN_WHY=""
if [[ -n "${PUBLIC_IP:-}" ]]; then
    ME="$(curl -fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)"
    [[ "${ME}" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || ME=""
    if [[ -n "${ME}" && "${ME}" == "${PUBLIC_IP}" ]]; then
        OWN_WAN=1; OWN_WAN_WHY="${PUBLIC_IP} is this site's own WAN address, and the firewall does not loop it back inside, so it cannot be probed from here"
    elif [[ -z "${ME}" && "$(jq -r '.config["network:nat"].natVia // .natVia // empty' "${CONFIG_DIR:-/home/tappaas/config}/${VMNAME}.json" 2>/dev/null)" == wan ]]; then
        OWN_WAN=1; OWN_WAN_WHY="${PUBLIC_IP} is this site's own WAN address (natVia wan), and the firewall does not loop it back inside, so it cannot be probed from here"
    fi
fi
# seen_from_internet: connections to Postfix from public addresses in the last day.
# They show both that the internet reaches port 25 and that the client address
# arrives unchanged (were it rewritten, every client would be an inside address).
seen_from_internet() {
    on_vm "sudo journalctl -u postfix --since '-24 hours' --no-pager 2>/dev/null | grep -E 'postfix/smtpd\[[0-9]+\]: connect from ' | grep -vcE '\[(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'" 2>/dev/null || true
}

# F12: the outpost is the site's Authentik version (ldap only).
if [[ "${AUTH_BACKEND}" == ldap ]]; then
    ak_ver="$(curl -fsS --max-time 15 -H "Authorization: Bearer $(grep '^token=' "${HOME}/.authentik-credentials.txt" | cut -d= -f2-)" \
        "$(grep '^url=' "${HOME}/.authentik-credentials.txt" | cut -d= -f2-)/api/v3/admin/version/" 2>/dev/null | jq -r '.version_current // empty')"
    # The image's own version label: a digest-pinned image carries no tag.
    op_ver="$(on_vm "sudo podman inspect authentik-ldap --format '{{index .Config.Labels \"org.opencontainers.image.version\"}}'" 2>/dev/null | tr -d '[:space:]')"
    if [[ -z "${ak_ver}" || -z "${op_ver}" ]]; then fail "F12 cannot read the versions (Authentik '${ak_ver}', outpost '${op_ver}')"
    elif [[ "${ak_ver}" == "${op_ver}" ]]; then pass "F12 outpost ${op_ver} matches Authentik"
    else fail "F12 outpost is ${op_ver}, Authentik is ${ak_ver} — set outpostImage to the same version"; fi
fi

# F13: the last backup is younger than 26 hours.
NODE="$(get_config_value 'node' '')"; VMID="$(get_config_value 'vmid' '')"
last="$(ssh "${SSH_OPTS[@]}" "root@${NODE}.mgmt.internal" "pvesm list tappaas_backup --vmid ${VMID} 2>/dev/null" 2>/dev/null | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z' | sort | tail -1)"
if [[ -z "${last}" ]]; then fail "F13 no backup of VM ${VMID} found"
else
    age=$(( ($(date +%s) - $(date -d "${last}" +%s)) / 3600 ))
    [[ ${age} -lt 26 ]] && pass "F13 last backup ${age} h ago" || fail "F13 last backup is ${age} h old (${last})"
fi

# F18: the hardening this module promises is what runs.
hard="$(on_vm 'echo "fwd=$(cat /proc/sys/net/ipv4/ip_forward)"; echo "sshfwd=$(sudo sshd -T 2>/dev/null | grep -ci "^allowtcpforwarding no")"; echo "secrets=$(sudo find /etc/secrets -type f ! -perm 600 | wc -l)"; echo "testpw=$(sudo ls /etc/secrets | grep -c "^mail-test")"; echo "authrate=$(sudo postconf -h smtpd_client_auth_rate_limit)"; echo "ratelimit=$(sudo rspamadm configdump ratelimit 2>/dev/null | grep -c "rate = ")"; echo "ctr=$(sudo podman inspect authentik-ldap --format "{{.Config.User}} {{.HostConfig.ReadonlyRootfs}} {{.EffectiveCaps}} {{.ImageName}}" 2>/dev/null)"')"
val() { sed -n "s/^$1=//p" <<<"${hard}"; }
[[ "$(val fwd)" == 0 ]] && pass "F18 the VM does not forward packets" || fail "F18 IP forwarding is on"
[[ "$(val sshfwd)" == 1 ]] && pass "F18 SSH on the VM forwards no connections" || fail "F18 SSH TCP forwarding is on"
[[ "$(val secrets)" == 0 ]] && pass "F18 every secret file is readable by root only" || fail "F18 $(val secrets) file(s) in /etc/secrets are readable by others"
if [[ "${AUTH_BACKEND}" != local ]]; then
    [[ "$(val testpw)" == 0 ]] && pass "F18 no bring-up test passwords left on the VM" || fail "F18 test account passwords are still in /etc/secrets"
    [[ "$(val ctr)" == "65532:65532 true [] "* ]] \
        && pass "F18 the outpost runs unprivileged: own uid, read-only, no capabilities" || fail "F18 the outpost container is not confined ($(val ctr))"
    [[ "$(val ctr)" == *"@sha256:"* ]] && pass "F18 the outpost image is pinned by digest" || fail "F18 the outpost image is not pinned by digest ($(val ctr))"
fi
if [[ "$(get_config_value 'smtpLimits' 'true')" == true ]]; then
    [[ "$(val authrate)" =~ ^[1-9] ]] && pass "F18 per-client connection and login limits are on" || fail "F18 no per-client limits in Postfix"
fi
if [[ "$(get_config_value 'sendLimitPerHour' '200')" != 0 ]]; then
    [[ "$(val ratelimit)" -gt 0 ]] && pass "F18 the per-user sending limit is on" || fail "F18 no sending limit in Rspamd"
fi

# F18, continued: SSH takes keys only and no root login.
ssh_set="$(on_vm 'sudo sshd -T 2>/dev/null | grep -ciE "^(passwordauthentication no|permitrootlogin no|kbdinteractiveauthentication no)$"' 2>/dev/null || true)"
[[ "${ssh_set}" == 3 ]] && pass "F18 SSH on the VM takes keys only and no root login" || fail "F18 SSH on the VM allows a password or a root login (${ssh_set:-0} of 3 settings)"

# F23: mail is IPv4 only, so that SPF and reverse DNS hold for every delivery.
[[ "$(on_vm 'sudo postconf -h inet_protocols' 2>/dev/null)" == ipv4 ]] && pass "F23 Postfix speaks IPv4 only" || fail "F23 Postfix is not limited to IPv4"
if [[ "${DOMAIN}" != invalid.example ]]; then
    aaaa="$(curl -fsS --max-time 10 -H 'accept: application/dns-json' "https://1.1.1.1/dns-query?name=mail.${DOMAIN}&type=AAAA" 2>/dev/null | jq '[.Answer[]? | select(.type == 28)] | length' 2>/dev/null || true)"
    if [[ "${aaaa}" == 0 ]]; then pass "F23 no IPv6 address is published for mail.${DOMAIN}"
    elif [[ -z "${aaaa}" ]]; then skip "F23 cannot ask public DNS for an IPv6 address of mail.${DOMAIN}"
    else fail "F23 mail.${DOMAIN} has an IPv6 address in public DNS: senders that use it fail SPF"; fi
fi

# F24: the limits the documents state.
lim="$(on_vm 'sudo postconf -h message_size_limit maximal_queue_lifetime bounce_queue_lifetime delay_warning_time | tr "\n" " "' 2>/dev/null)"
[[ "${lim}" == "20971520 2d 2d 4h " ]] && pass "F24 message size 20 MB, queue lifetime two days, delay warning after four hours" || fail "F24 limits differ from the documents: ${lim:-unreadable}"

# F25: a renewal keeps the certificate's key, so the published DANE record stays true.
# With certificateSource platform, ca-manager holds the certificate (issued with
# --reuse-key) and has it delivered here, so its renewals reach the VM. F27: the VM
# then holds no DNS credential.
CERT_SOURCE="$(get_config_value 'certificateSource' 'vm')"
if [[ "${DOMAIN}" != invalid.example && "${CERT_SOURCE}" == platform ]]; then
    # shellcheck source=lib/platform.sh
    . "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"
    "${PF_CA}" status --json 2>/dev/null | jq -e --arg n "${VMNAME}" --arg h "${MAIL_HOST}" \
        '.certificates[$n].deliveries // [] | any(.host == $h)' >/dev/null \
        && pass "F25 ca-manager holds the certificate of mail.${DOMAIN} and delivers its renewals to ${MAIL_HOST}" \
        || fail "F25 ca-manager has no certificate of mail.${DOMAIN} delivered to ${MAIL_HOST} (module-manager update ${VMNAME})"
    on_vm "sudo test -e /etc/secrets/acme-dns-credentials.env" 2>/dev/null \
        && fail "F27 the VM holds a DNS credential although ca-manager issues its certificate" \
        || pass "F27 the VM holds no DNS credential: ca-manager issues its certificate"
elif [[ "${DOMAIN}" != invalid.example ]]; then
    rk="$(on_vm 'u=$(systemctl list-units --all --no-legend "acme-order-renew-mail.*" | awk "{print \$1}" | head -1); n=0; for s in $(systemctl cat "$u" 2>/dev/null | grep -oE "/nix/store/[^ \"]+" | sort -u); do sudo grep -q -- "--reuse-key" "$s" 2>/dev/null && n=1; done; echo $n' 2>/dev/null || true)"
    [[ "${rk}" == 1 ]] && pass "F25 certificate renewals keep the key" || fail "F25 the certificate renewal does not keep the key: the DANE record would go stale"
fi

# F26: publishing refuses a server that runs with test accounts. Run against a copy
# of the config, with no DNS credential in reach.
if [[ "${DOMAIN}" != invalid.example ]]; then
    mkdir -p "${WORK}/cfg" && cp -p "${CONFIG_DIR:-/home/tappaas/config}"/*.json "${WORK}/cfg/" 2>/dev/null
    jq '.authBackend = "local" | .dnsHost = "cloudflare"' "${CONFIG_DIR:-/home/tappaas/config}/${VMNAME}.json" > "${WORK}/cfg/${VMNAME}.json"
    gate="$(CONFIG_DIR="${WORK}/cfg" TAPPAAS_CONFIG="${WORK}/cfg" MAILSERVER_DNS_ENV=/dev/null "$(dirname "${BASH_SOURCE[0]}")/lib/dns-records.sh" publish "${VMNAME}" 2>&1 || true)"
    grep -q 'not publishing: authBackend is local' <<<"${gate}" && pass "F26 publishing refuses a server with test accounts" || fail "F26 publishing did not refuse a server with test accounts"
fi

# F19: the VM's resolver sees the site's internal names and the domain's own public records.
if [[ "${DOMAIN}" != invalid.example ]]; then
    on_vm "getent hosts ${MAIL_HOST} >/dev/null" && pass "F19 the VM resolves the site's internal names" || fail "F19 the VM cannot resolve ${MAIL_HOST}"
    for _d in "${DOMAIN}" "${EXTRA[@]}"; do
        on_vm "sudo rspamadm dnstool spf -d ${_d} 2>/dev/null | grep -q '^Original: '" \
            && pass "F19 the VM sees the SPF record of ${_d}" || fail "F19 the VM cannot see the SPF record of ${_d} (its resolver hides the domain's public records)"
    done
fi

# F22: inside the site the mail name leads to this VM (network:nat natDomain).
if [[ -n "$(jq -r '.config["network:nat"].natDomain // empty' "${CONFIG_DIR:-/home/tappaas/config}/${VMNAME}.json" 2>/dev/null)" ]]; then
    [[ "$(getent ahostsv4 "mail.${DOMAIN}" | awk '{print $1; exit}')" == "${IP}" ]] \
        && pass "F22 mail.${DOMAIN} leads to the mail server from inside the site" \
        || fail "F22 mail.${DOMAIN} does not lead to the mail server from inside the site"
fi

# N1: ManageSieve answers exactly where a module of the site has an opening for it.
if jq -e '[.config["network:rules"].ingress[]?.ports[]?] | index(4190)' "${CONFIG_DIR:-/home/tappaas/config}/${VMNAME}.json" >/dev/null 2>&1; then
    greeting="$(on_vm "timeout 8 bash -c 'exec 3<>/dev/tcp/127.0.0.1/4190; timeout 3 cat <&3'" 2>/dev/null || true)"
    grep -q 'STARTTLS' <<<"${greeting}" \
        && pass "N1 ManageSieve answers and offers STARTTLS (filters and vacation replies for the site's webmail)" \
        || fail "N1 ManageSieve does not answer on port 4190 although a module has an opening for it"
    if [[ -n "${OWN_WAN}" ]]; then
        skip "N1 ManageSieve on the public address: ${OWN_WAN_WHY}"
    elif [[ -n "${PUBLIC_IP:-}" ]]; then
        timeout 5 bash -c "</dev/tcp/${PUBLIC_IP}/4190" 2>/dev/null \
            && fail "N1 ManageSieve is reachable on the public address" \
            || pass "N1 ManageSieve is not reachable on the public address"
    fi
else
    on_vm "timeout 4 bash -c '</dev/tcp/127.0.0.1/4190'" 2>/dev/null \
        && fail "N1 ManageSieve is running although no module has an opening for it" \
        || pass "N1 ManageSieve is off: no module has an opening for it"
fi

# F5 to F9: the public path (a real mail domain with a known public address).
if [[ "${DOMAIN}" != invalid.example && -n "${PUBLIC_IP:-}" ]]; then
    info "  F: the public path through ${PUBLIC_IP}"
    open_port() { timeout 8 bash -c "</dev/tcp/$1/$2" 2>/dev/null; }
    if [[ -n "${OWN_WAN}" ]]; then
        # From inside, the server's own log is the only view of the public path.
        for p in 465 587 993; do skip "F5 ${p} on the public address: ${OWN_WAN_WHY}"; done
        seen25="$(seen_from_internet)"
        if [[ "${seen25:-0}" -gt 0 ]]; then pass "F5 25 is reached from the internet (${seen25} connections in the last day; ${PUBLIC_IP} cannot be probed from inside the site)"
        else skip "F5 port 25: ${OWN_WAN_WHY}, and the log shows no connection from outside in the last day"; fi
        skip "F8 the closed ports on the public address: ${OWN_WAN_WHY}"
    else
        for p in 465 587 993; do open_port "${PUBLIC_IP}" "${p}" && pass "F5 ${p} answers on the public address" || fail "F5 ${p} does not answer on ${PUBLIC_IP}"; done
        if open_port "${PUBLIC_IP}" 25; then pass "F5 25 answers on the public address"
        elif open_port gmail-smtp-in.l.google.com 25; then fail "F5 25 does not answer on ${PUBLIC_IP}"
        else
            # Outbound port 25 is blocked from this site, so the port cannot be probed from
            # here. The server's own log shows whether the internet reaches it.
            seen25="$(seen_from_internet)"
            if [[ "${seen25:-0}" -gt 0 ]]; then pass "F5 25 is reached from the internet (${seen25} connections in the last day; it cannot be probed from this site)"
            else skip "F5 port 25: outbound port 25 is blocked from here, and the log shows no connection from outside in the last day"; fi
        fi
        for p in 110 143 995 4190 80 443; do open_port "${PUBLIC_IP}" "${p}" && fail "F8 ${p} is reachable on ${PUBLIC_IP}" || pass "F8 ${p} closed on the public address"; done
    fi

    if [[ -n "${OWN_WAN}" ]]; then
        # A probe from here does not arrive, so read the log: clients from public
        # addresses there mean the address is not rewritten on the way in.
        seen="$(seen_from_internet)"
        if [[ "${seen:-0}" -gt 0 ]]; then pass "F6 the server logs the real client address (${seen} connections from public addresses in the last day)"
        else skip "F6 the client address: ${OWN_WAN_WHY}, and the log shows no connection from outside in the last day"; fi
    elif [[ -n "${ME}" ]]; then
        open_port "${PUBLIC_IP}" 587; _seen=""
        for _i in 1 2 3 4 5; do
            on_vm "sudo journalctl -u postfix --since '-1 min' --no-pager | grep -q 'connect from .*\\[${ME}\\]'" && { _seen=1; break; }
            sleep 2
        done
        [[ -n "${_seen}" ]] && pass "F6 the server logs the real client address" || fail "F6 no connection from ${ME} in the server's log — the client address is being rewritten"
    else skip "F6 cannot tell the public address this machine leaves from"; fi

    seen="$(on_vm 'timeout 20 bash -c "exec 3<>/dev/tcp/gmail-smtp-in.l.google.com/25; head -1 <&3 >/dev/null; printf \"EHLO probe.invalid\r\n\" >&3; head -1 <&3; printf \"QUIT\r\n\" >&3"' 2>/dev/null | grep -oE '\[[0-9.]+\]' | tr -d '[]')"
    if [[ -z "${seen}" ]]; then skip "F7 the outside server did not tell which address it sees"
    elif [[ "${seen}" == "${PUBLIC_IP}" ]]; then pass "F7 outbound mail leaves as ${PUBLIC_IP}"
    else fail "F7 outbound mail leaves as ${seen}, not ${PUBLIC_IP} (SPF and reverse DNS will fail)"; fi

    _f9=${FAIL}; _tlsa=""
    while IFS= read -r line; do
        [[ "${line}" == *" TLSA"* ]] && _tlsa=1
        case "${line}" in
            *"✓"*) : ;;
            *"✗ _dmarc"*|*"✗ _smtp._tls"*|*"✗ _imaps"*|*"✗ _submission"*|*"✗ mail CAA"*)
                if [[ "${line}" == *"public DNS has ''"* ]]; then info "    ! F9 not published: $(sed -E 's/.*✗ ([^:]+):.*/\1/' <<<"${line}")"
                else fail "F9 published but different: $(sed -E 's/.*✗ //' <<<"${line}")"; fi ;;
            *"✗"*) fail "F9 $(sed -E 's/.*✗ //' <<<"${line}")" ;;
        esac
    done < <("$(dirname "${BASH_SOURCE[0]}")/lib/dns-records.sh" check "${VMNAME}" 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
    [[ ${FAIL} -eq ${_f9} ]] && pass "F9 address, MX, SPF, DKIM and reverse DNS are public and match"

    # F21: the MTA-STS policy is served under the domain's name with a certificate
    # that verifies, and names this server. Its DNS record is part of F9.
    _mode="$(get_config_value 'mtaStsMode' 'enforce')"
    if [[ "${_mode}" != none ]]; then
        # An extra domain's policy names the same server, mail.<mailDomain>.
        for _d in "${DOMAIN}" "${EXTRA[@]}"; do
            _pol="$(curl -fsS --max-time 15 "https://mta-sts.${_d}/.well-known/mta-sts.txt" 2>/dev/null | tr -d '\r' || true)"
            if [[ "${_pol}" == *"version: STSv1"* && "${_pol}" == *"mode: ${_mode}"* && "${_pol}" == *"mx: mail.${DOMAIN}"* ]]; then
                pass "F21 MTA-STS policy of ${_d} is published: mode ${_mode}, mx mail.${DOMAIN}"
            else fail "F21 no valid MTA-STS policy at https://mta-sts.${_d}/.well-known/mta-sts.txt"; fi
        done
    fi

    # F20: in a signed zone the server publishes its key (DANE), and its own resolver
    # validates DNSSEC, which verifying other servers' DANE records depends on.
    if [[ -n "${_tlsa}" ]]; then
        on_vm "sudo postfix-tlspol -config /etc/postfix-tlspol/config.yaml -query ${DOMAIN} 2>/dev/null | grep -q '\"dane\":{\"policy\":\"dane'" \
            && pass "F20 the server validates DNSSEC and finds the DANE record of ${DOMAIN}" \
            || fail "F20 the server does not find the DANE record of ${DOMAIN}: its resolver does not validate DNSSEC, so it verifies no other server's DANE record either"
    fi
fi

# ── Test accounts ────────────────────────────────────────────────────────────
# local: the VM's generated test1@/test2@, at either depth. ldap, deep only: two
# temporary Authentik users in mail-users and one outside it, each with a 25-minute
# app password, and with mailAliases a temporary alias group; every object is
# recorded by pk and deleted on exit (never by name: see lib/authentik-ldap.sh).
T1=""; T2=""; T3=""; P1=""; P2=""; P3=""; A1=""; U1_PK=""; U3_PK=""; tag=""
ALIAS=""; ALIAS_ADDR=""; ALIAS_PK=""
ALIASES="$(get_config_value 'mailAliases' 'false')"
DELIMS="$(get_config_value 'recipientDelimiter' '+')"
if [[ "${AUTH_BACKEND}" == local ]]; then
    T1="test1@${DOMAIN}"; T2="test2@${DOMAIN}"
    on_vm "sudo cat /etc/secrets/mail-test1.pw" > "${WORK}/t1"
    [[ -s "${WORK}/t1" ]] && P1="$(<"${WORK}/t1")" || fail "cannot read the test passwords"
elif [[ "${AUTH_BACKEND}" == ldap && "${DEEP}" == 1 ]]; then
    # shellcheck source=lib/authentik-ldap.sh
    . "$(dirname "${BASH_SOURCE[0]}")/lib/authentik-ldap.sh"
    ak_ldap_names "${VMNAME}"; _ak_init || exit 2
    AK_CREATED=(); AK_HOMES=()
    ak_cleanup() {
        local p; for p in "${AK_CREATED[@]}"; do _ak DELETE "${p}" >/dev/null 2>&1 || true; done
        # their mailboxes too: a directory named after each temporary user's uid
        [[ ${#AK_HOMES[@]} -eq 0 ]] || on_vm "sudo rm -rf -- ${AK_HOMES[*]}" 2>/dev/null || true
        AK_CREATED=(); AK_HOMES=()
    }
    GROUP_PK="$(_ak_find '/core/groups/?page_size=500' name "${AK_LDAP_GROUP}")"
    [[ -n "${GROUP_PK}" ]] || { error "no ${AK_LDAP_GROUP} group in Authentik — run update.sh"; exit 2; }
    tag="mailtest$$$(date +%s | tail -c 5)"
    # ak_user <suffix> <in-group yes|no>: creates the user and an app password; sets AU_PK AU_MAIL AU_PW AU_ACCT (no subshell, so AK_CREATED keeps the pks)
    ak_user() {
        local name="${tag}$1" pk acct exp pw
        # The Authentik e-mail is deliberately in another domain: the mailbox address is <username>@<mailDomain>.
        local made uid
        made="$(_ak POST /core/users/ -d "{\"username\":\"${name}\",\"name\":\"${name}\",\"email\":\"${name}@elsewhere.example\"}")"
        pk="$(jq -r .pk <<<"${made}")"; uid="$(jq -r .uid <<<"${made}")"
        [[ "${pk}" =~ ^[0-9]+$ ]] || return 1
        AK_CREATED+=("/core/users/${pk}/")
        [[ "${uid}" =~ ^[0-9a-f]{64}$ ]] && AK_HOMES+=("/var/vmail/ldap/${uid}")
        acct="$(head -c 24 /dev/urandom | base64 | tr -d '/+=')"
        _ak POST "/core/users/${pk}/set_password/" -d "{\"password\":\"${acct}\"}" >/dev/null
        [[ "$2" == yes ]] && _ak POST "/core/groups/${GROUP_PK}/add_user/" -d "{\"pk\":${pk}}" >/dev/null
        exp="$(date -u -d '+25 min' +%Y-%m-%dT%H:%M:%SZ)"
        _ak POST /core/tokens/ -d "{\"identifier\":\"${name}-app\",\"intent\":\"app_password\",\"user\":${pk},\"expiring\":true,\"expires\":\"${exp}\"}" >/dev/null
        AK_CREATED=("/core/tokens/${name}-app/" "${AK_CREATED[@]}")
        pw="$(_ak GET "/core/tokens/${name}-app/view_key/" | jq -r .key)"
        AU_PK="${pk}"; AU_MAIL="${name}@${DOMAIN}"; AU_PW="${pw}"; AU_ACCT="${acct}"
    }
    ak_user a yes && { U1_PK="${AU_PK}"; T1="${AU_MAIL}"; P1="${AU_PW}"; A1="${AU_ACCT}"; }
    ak_user b yes && { T2="${AU_MAIL}"; P2="${AU_PW}"; }
    ak_user c no && { T3="${AU_MAIL}"; P3="${AU_PW}"; U3_PK="${AU_PK}"; }
    [[ -n "${P1}" && -n "${T2}" && -n "${P3}" ]] || { fail "could not create the temporary Authentik test users"; }
    # D17's alias group now, with the users, so that one wait covers both: a temporary
    # group mail-alias-<tag> with the first test user and the one outside mail-users.
    if [[ "${ALIASES}" == true && -n "${P1}" && -n "${P2}" ]]; then
        ALIAS="${tag}x"; ALIAS_ADDR="${ALIAS}@${DOMAIN}"
        ALIAS_PK="$(_ak POST /core/groups/ -d "{\"name\":\"mail${AK_LDAP_GROUP#mail-users}-alias-${ALIAS}\"}" | jq -r .pk)"
        if [[ -z "${ALIAS_PK}" || "${ALIAS_PK}" == null ]]; then ALIAS_PK=""; ALIAS_ADDR=""
        else
            AK_CREATED=("/core/groups/${ALIAS_PK}/" "${AK_CREATED[@]}")
            _ak POST "/core/groups/${ALIAS_PK}/add_user/" -d "{\"pk\":${U1_PK}}" >/dev/null
            [[ -n "${U3_PK}" ]] && _ak POST "/core/groups/${ALIAS_PK}/add_user/" -d "{\"pk\":${U3_PK}}" >/dev/null
        fi
    fi
fi

# deliver25 <to> <subject> <body>: an inbound message on port 25, as a stranger's server
# sends it. Its sender's domain publishes no SPF or DMARC that it could fail, and it
# carries its own Message-ID and charset, so it is scored as plain unknown mail. That
# is still greylisted here (no reverse DNS for this machine), as all first mail from an
# unknown server is: then the 451 must be the greylist's, as Rspamd's log names it,
# and the same message, sent again once the greylist time is over, must be taken.
# d25_prime sends a first message to a recipient as soon as the server takes it, so
# that the greylist time of every recipient runs at once, during the other checks,
# and the messages proper wait out at most one greylist time between them.
# Returns 0 when it is queued; D25_OUT holds the last answer, D25_GREY=1 after a greylist.
PROBE_FROM="probe@mailtest.invalid"
declare -A D25_T0=()
_d25() {   # <to> <message-id> <subject> <body>
    swaks --port 25 --from "${PROBE_FROM}" --to "$1" --header "Message-Id: <$2>" \
        --header "Content-Type: text/plain; charset=us-ascii" --header "Subject: $3" --body "$4"
}
_queued() { grep -qE "^<[-~] +250 .*queued" <<<"$1"; }
_greyed() { grep -qE "^<(\*\*|~\*) 451 " <<<"$1"; }
# d25_prime <to>: 0 once the recipient was taken (the 451 came after the message, not at RCPT)
d25_prime() {
    local out t
    t=$(date +%s)
    out="$(_d25 "$1" "prime-$$-$(date +%s%N)@mailtest.invalid" "greylist prime" "first contact")"
    grep -qE "^<[-~] +250 " <<<"$(grep -A1 'RCPT TO' <<<"${out}")" || return 1
    _queued "${out}" || _greyed "${out}" || return 1
    D25_T0["$1"]="${t}"
}
deliver25() {
    local to="$1" subj="$2" body="$3" mid t0 tmo end wait_s
    mid="${subj}.$$@mailtest.invalid"; D25_GREY=""
    t0="${D25_T0[${to}]:-$(date +%s)}"; D25_OUT="$(_d25 "${to}" "${mid}" "${subj}" "${body}")"
    _queued "${D25_OUT}" && return 0
    _greyed "${D25_OUT}" || return 1
    on_vm "sudo journalctl -u rspamd --since '-5 min' --no-pager 2>/dev/null | grep -F '<${mid}>: set pre-result to ' | grep -q 'from greylist'" || return 1
    D25_GREY=1
    tmo="$(on_vm "sudo rspamadm configdump greylist 2>/dev/null | sed -n 's/^timeout = \\([0-9]*\\).*/\\1/p'" 2>/dev/null)"
    [[ "${tmo}" =~ ^[0-9]+$ ]] || tmo=300
    # Again once the greylist time is over, then every 10 s for up to a minute more:
    # this machine's clock and the VM's may differ a little.
    end=$(( t0 + tmo + 60 ))
    wait_s=$(( t0 + tmo + 5 - $(now) ))
    if [[ ${wait_s} -gt 0 ]]; then
        info "    greylisted, as first mail from an unknown server is: sending it again in ${wait_s} s"
        nap "${wait_s}"
    fi
    while :; do
        D25_OUT="$(_d25 "${to}" "${mid}" "${subj}" "${body}")"
        _queued "${D25_OUT}" && return 0
        _greyed "${D25_OUT}" || return 1
        [[ $(now) -lt ${end} ]] || return 1
        nap 10
    done
}
# d25_refusal: the answer that refused the message, for a fail line
d25_refusal() { grep -E '^<(\*\*|~\*)' <<<"${D25_OUT}" | tail -1; }
d25_note() { [[ -n "${D25_GREY}" ]] && echo " (taken on the second try, after the greylist)"; }

# The one wait of a deep run. The outpost's cached search has to see the new users and
# the alias group; each recipient of D15, D16 and D17 is primed as soon as the server
# takes it, so its greylist time starts then.
if [[ "${DEEP}" == 1 && -n "${P1}" && -n "${T2}" ]]; then
    _prime=()
    for X in "${EXTRA[@]}"; do _prime+=("${T2%@*}@${X}"); done
    for (( i=0; i<${#DELIMS}; i++ )); do _prime+=("${T2%@*}${DELIMS:i:1}d16shop@${DOMAIN}"); done
    [[ -n "${ALIAS_ADDR}" ]] && _prime+=("${ALIAS_ADDR}")
    _seen=""; [[ "${AUTH_BACKEND}" == ldap ]] || _seen=1
    [[ -z "${_seen}" ]] && info "  waiting for the outpost's cached search to see the new users${ALIAS_ADDR:+ and the alias group} (up to 6 minutes)"
    _t0=$(now)
    while :; do
        if [[ -z "${_seen}" ]] && curl -s --max-time 15 -k --user "${T1}:${P1}" "imaps://${IP}/" -o /dev/null 2>/dev/null \
            && [[ "$(on_vm "sudo doveadm user -u ${T2} >/dev/null 2>&1 && echo ok")" == ok ]]; then _seen=1; fi
        _left=0
        for _to in "${_prime[@]}"; do [[ -n "${D25_T0[${_to}]:-}" ]] || d25_prime "${_to}" || _left=$((_left+1)); done
        [[ -n "${_seen}" && ${_left} -eq 0 ]] && break
        if [[ $(( $(now) - _t0 )) -ge 360 ]]; then info "    still not seen after 6 minutes: the checks below tell what is missing"; break; fi
        nap 5
    done
    [[ "${AUTH_BACKEND}" == ldap ]] && info "    seen after $(( $(now) - _t0 )) s"
fi

# ── D1 to D4, D14: login through Authentik (ldap, deep) ──────────────────────
imap_login() { curl -s --max-time 20 -k --user "$1:$2" "imaps://${IP}/" -o /dev/null -w '%{http_code}' 2>/dev/null; echo " rc=$?"; }
smtp_auth() { swaks --port 587 -tls --auth LOGIN --auth-user "$1" --auth-password "$2" --from "$1" --to "$1" --quit-after AUTH; }
if [[ "${AUTH_BACKEND}" == ldap && -n "${P1}" ]]; then
    info "  D: login with app passwords (Authentik)"
    [[ "$(imap_login "${T1}" "${P1}")" == *"rc=0"* ]] && pass "D1 app password logs in on 993" || fail "D1 app password refused on 993"
    [[ "$(imap_login "${T1%@*}" "${P1}")" == *"rc=0"* ]] && pass "D1 the bare username logs in to the same account" || fail "D1 bare username refused on 993"
    out="$(smtp_auth "${T1}" "${P1}")"
    grep -qE "^<[-~] +235" <<<"${out}" && pass "D1 app password logs in on 587" || fail "D1 app password refused on 587: $(grep -E "^<(\*\*|~\*)" <<<"${out}" | tail -1)"
    [[ "$(imap_login "${T1}" "${A1}")" != *"rc=0"* ]] && pass "D2 account password refused on 993" || fail "D2 account password accepted on 993"
    out="$(smtp_auth "${T1}" "wrong-${P1:0:8}")"
    if grep -qE "^<(\*\*|~\*) 535" <<<"${out}"; then pass "D3 wrong password is an authentication failure (535)"
    else fail "D3 wrong password answered: $(grep -E '^<(\*\*|~\*)' <<<"${out}" | tail -1)"; fi
    [[ "$(imap_login "${T3}" "${P3}")" != *"rc=0"* ]] && pass "D4 user outside mail-users refused on 993" || fail "D4 user outside mail-users logged in"
    out="$(swaks --port 25 --from "outside@example.com" --to "${T3}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D4 mail to a user outside mail-users refused" || fail "D4 mail to a user outside mail-users accepted"
    # D14: revoke-sessions.sh ends a session that is open.
    # The login can be slow here: the failed attempts above delay this address.
    ( printf 'a LOGIN "%s" "%s"\r\n' "${T1}" "${P1}"; sleep 50 ) | timeout 55 "${OPENSSL}" s_client -quiet -connect "${IP}:993" >/dev/null 2>&1 &
    _sess=$!; BG_PIDS+=("${_sess}")
    held=0
    for _i in $(seq 1 15); do
        held="$(on_vm "sudo doveadm who 2>/dev/null | grep -c '${T1}'" 2>/dev/null || true)"
        [[ "${held:-0}" -ge 1 ]] && break
        sleep 2
    done
    "$(dirname "${BASH_SOURCE[0]}")/revoke-sessions.sh" "${T1}" "${VMNAME}" >/dev/null 2>&1 || true
    left="$(on_vm "sudo doveadm who 2>/dev/null | grep -c '${T1}'" 2>/dev/null || true)"
    kill "${_sess}" 2>/dev/null || true; wait "${_sess}" 2>/dev/null || true
    if [[ "${held:-0}" -lt 1 ]]; then skip "D14 could not hold a session open to end"
    elif [[ "${left:-1}" == 0 ]]; then pass "D14 revoke-sessions.sh ends a user's open session"
    else fail "D14 a session of ${T1} is still open after revoke-sessions.sh"; fi
    # D5 (removal from mail-users) runs last: it changes what the directory says.
fi

# ── N2: the webmail's own login ──────────────────────────────────────────────
# A master user per Nextcloud with the opening, bound to that VM's address, in step
# with what Nextcloud holds; and none on the mail server where no module is to have one.
# shellcheck source=lib/webmail-login.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/webmail-login.sh"
WM_ON=no
if [[ "$(get_config_value 'webmailLogin' 'false')" == true && "${DOMAIN}" != invalid.example ]]; then
    for m in $(wm_modules); do
        h="$(wm_host "${m}")" || continue
        st="$(wm_remote "${h}" state "${DOMAIN}" 2>/dev/null)" || { skip "N2 cannot reach ${h}"; WM_ON=unknown; continue; }
        [[ "$(jq -r '.mail' <<<"${st}")" == true && "$(jq -r '.uniqueUid' <<<"${st}")" == 0 ]] || continue
        [[ "${WM_ON}" == unknown ]] || WM_ON=yes
        n="webmail-${m}"; a="$(getent ahostsv4 "${h}" 2>/dev/null | awk '{print $1; exit}')"
        wm_in_step "${h}" "${n}" "${a}" "${st}" "${DOMAIN}" \
            && pass "N2 the webmail login of ${m} is bound to ${a}, and Nextcloud holds the password its hash belongs to" \
            || fail "N2 the webmail login of ${m} is out of step between the mail server and Nextcloud (update the module)"
        if [[ -n "${T2}" ]]; then
            [[ "$(wm_remote "${h}" login "${DOMAIN}" "${n}" "${T2}" 2>/dev/null)" == ok ]] \
                && pass "N2 from ${m}, the webmail login opens a member's mailbox" \
                || fail "N2 from ${m}, the webmail login does not open a member's mailbox"
        fi
        if [[ -n "${T1}" && -n "${T2}" ]]; then
            code="$(wm_remote "${h}" sender "${DOMAIN}" "${n}" "${T2}" "${T1}" 2>/dev/null || true)"
            case "${code}" in
                55*) pass "N2 logged in to one mailbox, it cannot send as another's address" ;;
                2*)  fail "N2 the webmail login could send as another mailbox's address" ;;
                *)   skip "N2 sender check: the webmail login did not get as far as sending (answer ${code:-none})" ;;
            esac
        fi
        if [[ -n "${T3:-}" ]]; then
            [[ "$(wm_remote "${h}" login "${DOMAIN}" "${n}" "${T3}" 2>/dev/null)" != ok ]] \
                && pass "N2 it opens no mailbox for a user outside mail-users" \
                || fail "N2 the webmail login opened a mailbox for a user outside mail-users"
        fi
    done
fi
if [[ "${WM_ON}" == yes ]]; then
    perm="$(on_vm "sudo stat -c '%a %U:%G' ${WM_FILE} 2>/dev/null" || true)"
    bad="$(on_vm "sudo grep -cvE '^webmail-[a-z0-9-]+:[{]BLF-CRYPT[}][^:]{60}::::::allow_nets=[0-9.]+\$' ${WM_FILE} 2>/dev/null" || true)"
    [[ "${perm}" == "640 root:dovecot2" && "${bad}" == 0 ]] \
        && pass "N2 the mail server keeps hashes only, each bound to one address, readable by root and Dovecot alone" \
        || fail "N2 ${WM_FILE} is not as expected (mode ${perm:-missing}, ${bad:-?} unexpected lines)"
elif [[ "${WM_ON}" == no ]]; then
    [[ "$(on_vm "sudo grep -c . ${WM_FILE} 2>/dev/null" || true)" =~ ^0?$ ]] \
        && pass "N2 no master login on the mail server: no Nextcloud of the site is to have one" \
        || fail "N2 the mail server holds a master login that no module is to have (update the module)"
fi

# in_mailbox <subject>: the file of the delivered message, looked for every 2 s for up to a minute
in_mailbox() {
    local f="" end=$(( $(now) + 60 ))
    while :; do
        f="$(on_vm "sudo find /var/vmail/ -type f \\( -path '*/cur/*' -o -path '*/new/*' \\) -exec grep -ls 'Subject: $1' {} + 2>/dev/null | head -1")"
        [[ -n "${f}" || $(now) -ge ${end} ]] && break; nap 2
    done
    echo "${f}"
}

# ── D6 to D12 ────────────────────────────────────────────────────────────────
if [[ -z "${P1}" && "${DEEP}" == 1 ]]; then
    skip "D6-D12 need test accounts"
elif [[ -z "${P1}" ]]; then
    # Quick: the checks that need no account. Each one asks the directory as a real
    # client's would, so a dead outpost shows here as a 4xx instead of the 5xx.
    info "  D: login, relay and lookup without test accounts (quick; --deep runs the mail flow end to end)"
    NOBODY="mailtest$$$(date +%s | tail -c 5)a@${DOMAIN}"   # the login-failed alert leaves this name out
    out="$(smtp_auth "${NOBODY}" "wrong-$$")"
    if grep -qE "^<(\*\*|~\*) 535" <<<"${out}"; then pass "D3 wrong login is an authentication failure (535): the directory answers"
    else fail "D3 wrong login answered: $(grep -E '^<(\*\*|~\*)' <<<"${out}" | tail -1)"; fi
    out="$(swaks --port 25 --from "postmaster@${DOMAIN}" --to "someone@example.com" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D6 relay on 25 to an outside domain refused" || fail "D6 relay on 25 not refused"
    out="$(swaks --port 587 -tls --from "postmaster@${DOMAIN}" --to "postmaster@${DOMAIN}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D7 submission without login refused" || fail "D7 submission without login accepted"
    out="$(swaks --port 25 --from "outside@example.com" --to "nobody-$$@${DOMAIN}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D9 unknown recipient refused during SMTP" || fail "D9 unknown recipient not refused: $(grep -E '^<(\*\*|~\*)' <<<"${out}" | tail -1)"
else
    info "  D: relay, submission, delivery, filters (${AUTH_BACKEND} test accounts)"
    auth1=(--auth LOGIN --auth-user "${T1}" --auth-password "${P1}")

    out="$(swaks --port 25 --from "${T1}" --to "someone@example.com" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D6 relay on 25 to an outside domain refused" || fail "D6 relay on 25 not refused"

    out="$(swaks --port 587 -tls --from "${T1}" --to "${T2}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D7 submission without login refused" || fail "D7 submission without login accepted"

    out="$(swaks --port 587 -tls "${auth1[@]}" --from "${T2}" --to "${T2}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D8 sending as another user's address refused" || fail "D8 sending as ${T2} while logged in as ${T1} accepted"
    if [[ "${AUTH_BACKEND}" == ldap ]]; then
        out="$(swaks --port 587 -tls "${auth1[@]}" --from "${T1%@*}@elsewhere.example" --to "${T2}" --quit-after RCPT)"
        grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D8 sending as the own name at another domain refused" || fail "D8 sending as ${T1%@*}@elsewhere.example accepted"
    fi

    out="$(swaks --port 25 --from "outside@example.com" --to "nobody-$$@${DOMAIN}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D9 unknown recipient refused during SMTP" || fail "D9 unknown recipient not refused"

    subj="d10-$$-$(date +%s)"
    out="$(swaks --port 465 --tlsc "${auth1[@]}" --from "${T1}" --to "${T2}" --header "Subject: ${subj}" --body "round trip")"
    if grep -qE "^<[-~] +250 .*queued" <<<"${out}"; then
        got="$(in_mailbox "${subj}")"
        if [[ -z "${got}" ]]; then fail "D10 message to ${T2} not delivered within a minute"
        elif on_vm "sudo grep -q '^DKIM-Signature:.*d=${DOMAIN}' '${got}'"; then pass "D10 local round trip delivered, DKIM-signed"
        else fail "D10 delivered without a DKIM signature for ${DOMAIN}"; fi
    else
        fail "D10 submission on 465 refused: $(grep -E '^<(\*\*|~\*)' <<<"${out}" | tail -1)"
    fi

    gtube='XJS*C4JDBQADN1.NSBN3*2IDNEN*GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X'
    out="$(swaks --port 25 --from "outside@example.com" --to "${T2}" --body "${gtube}")"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D11 GTUBE refused" || fail "D11 GTUBE accepted"
    printf 'MZ' > "${WORK}/invoice.exe"
    out="$(swaks --port 25 --from "outside@example.com" --to "${T2}" --attach "@${WORK}/invoice.exe")"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}.*(Attachment|not allowed)" <<<"${out}" && pass "D11 .exe attachment refused" || fail "D11 .exe attachment not refused"
    if [[ "${VIRUS}" == true ]]; then
        eicar='X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*'
        printf '%s' "${eicar}" > "${WORK}/eicar.txt"
        out="$(swaks --port 25 --from "outside@example.com" --to "${T2}" --attach "@${WORK}/eicar.txt")"
        grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D11 EICAR refused" || fail "D11 EICAR accepted"
    fi

    q="$(on_vm "sudo doveadm quota get -u ${T2} 2>/dev/null | awk '/STORAGE/{print \$(NF-1); exit}'")"
    [[ "${q}" =~ ^[0-9]+$ && "${q}" -gt 0 ]] && pass "D12 quota enforced for ${T2} (limit ${q} KiB)" || fail "D12 no storage quota on ${T2}"
fi

# ── D15: the extra domains (extraDomains) ────────────────────────────────────
# Each member has the same mailbox under every domain: mail to <user>@<extra> lands
# in it, the owner may send as that address, signed with the extra domain's own
# DKIM key, and nobody else may. postmaster@ exists there too; strangers do not.
if [[ "${DEEP}" == 1 && ${#EXTRA[@]} -gt 0 && -n "${P1}" ]]; then
    info "  D: the extra domains ${EXTRA[*]}"
    auth1=(--auth LOGIN --auth-user "${T1}" --auth-password "${P1}")
    for X in "${EXTRA[@]}"; do
        X1="${T1%@*}@${X}"; X2="${T2%@*}@${X}"
        subj="d15-in-$$-$(date +%s)"
        if deliver25 "${X2}" "${subj}" "to the extra domain"; then
            [[ -n "$(in_mailbox "${subj}")" ]] && pass "D15 mail to ${X2} lands in the mailbox of ${T2}$(d25_note)" \
                || fail "D15 mail to ${X2} accepted, but not delivered within a minute"
        else fail "D15 mail to ${X2} refused: $(d25_refusal)"; fi

        out="$(swaks --port 25 --from "outside@example.com" --to "nobody-$$@${X}" --quit-after RCPT)"
        grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D15 unknown recipient at ${X} refused during SMTP" || fail "D15 unknown recipient at ${X} not refused"
        if [[ -n "${T3:-}" ]]; then
            out="$(swaks --port 25 --from "outside@example.com" --to "${T3%@*}@${X}" --quit-after RCPT)"
            grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D15 mail to a user outside mail-users at ${X} refused" || fail "D15 mail to a user outside mail-users at ${X} accepted"
        fi
        if [[ -n "$(get_config_value 'postmasterTarget' '')" || "${AUTH_BACKEND}" == local ]]; then
            out="$(swaks --port 25 --from "outside@example.com" --to "postmaster@${X}" --quit-after RCPT)"
            grep -qE "^<[-~] +250 " <<<"$(grep -A1 'RCPT TO' <<<"${out}")" && pass "D15 postmaster@${X} takes mail" || fail "D15 postmaster@${X} refused"
        fi

        out="$(swaks --port 587 -tls "${auth1[@]}" --from "${X2}" --to "${T2}" --quit-after RCPT)"
        grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D15 sending as another user's address at ${X} refused" || fail "D15 sending as ${X2} while logged in as ${T1} accepted"
        subj="d15-out-$$-$(date +%s)"
        out="$(swaks --port 465 --tlsc "${auth1[@]}" --from "${X1}" --to "${T2}" --header "From: ${X1}" --header "Subject: ${subj}" --body "from the extra domain")"
        if grep -qE "^<[-~] +250 .*queued" <<<"${out}"; then
            got="$(in_mailbox "${subj}")"
            if [[ -z "${got}" ]]; then fail "D15 message from ${X1} not delivered within a minute"
            elif on_vm "sudo grep -q '^DKIM-Signature:.*d=${X}' '${got}'"; then pass "D15 ${T1} sends as ${X1}, DKIM-signed for ${X}"
            else fail "D15 message from ${X1} delivered without a DKIM signature for ${X}"; fi
        else fail "D15 ${T1} may not send as ${X1}: $(grep -E '^<(\*\*|~\*)' <<<"${out}" | tail -1)"; fi
    done
fi

# ── D16: throwaway addresses (recipient delimiter) ───────────────────────────
# <user>+<anything> reaches <user>'s mailbox (filed in the folder <anything>), and the
# owner may send as it; with recipientDelimiter "+-", <user>-<anything> as well.
if [[ "${DEEP}" == 1 && -n "${P1}" ]]; then
    info "  D: throwaway addresses"
    auth1=(--auth LOGIN --auth-user "${T1}" --auth-password "${P1}")
    for (( i=0; i<${#DELIMS}; i++ )); do
        c="${DELIMS:i:1}"; sub_addr="${T2%@*}${c}d16shop@${DOMAIN}"; subj="d16-$$-${i}-$(date +%s)"
        if deliver25 "${sub_addr}" "${subj}" "throwaway"; then
            [[ -n "$(in_mailbox "${subj}")" ]] && pass "D16 mail to ${sub_addr} lands in the mailbox of ${T2}$(d25_note)" \
                || fail "D16 mail to ${sub_addr} accepted, but not delivered within a minute"
        else fail "D16 mail to ${sub_addr} refused: $(d25_refusal)"; fi
        out="$(swaks --port 587 -tls "${auth1[@]}" --from "${T1%@*}${c}d16shop@${DOMAIN}" --to "${T2}" --quit-after RCPT)"
        grep -qE "^<[-~] +250 " <<<"$(grep -A1 'RCPT TO' <<<"${out}")" && pass "D16 ${T1} may send as ${T1%@*}${c}d16shop@${DOMAIN}" \
            || fail "D16 ${T1} may not send as its own throwaway address: $(grep -E '^<(\*\*|~\*)' <<<"${out}" | tail -1)"
    done
fi

# ── D17: aliases (mailAliases) ───────────────────────────────────────────────
# The temporary group mail-alias-<tag>, made with the test users: the first test user
# and the one outside mail-users. Mail to <tag>@<each domain> reaches the first, its
# member may send as it, a user outside the group may not. Deleted on exit with the users.
if [[ "${DEEP}" == 1 && "${AUTH_BACKEND}" == ldap && "${ALIASES}" == true && -n "${P1}" && -n "${P2}" ]]; then
    info "  D: aliases"
    if [[ -z "${ALIAS_PK}" ]]; then fail "D17 could not make the temporary alias group"
    else
        auth1=(--auth LOGIN --auth-user "${T1}" --auth-password "${P1}")
        for X in "${EXTRA[@]}"; do
            out="$(swaks --port 25 --from "outside@example.com" --to "${ALIAS}@${X}" --quit-after RCPT)"
            grep -qE "^<[-~] +250 " <<<"$(grep -A1 'RCPT TO' <<<"${out}")" && pass "D17 the alias exists at ${X} too" || fail "D17 ${ALIAS}@${X} refused"
        done
        out="$(swaks --port 587 -tls "${auth1[@]}" --from "${ALIAS_ADDR}" --to "${T2}" --quit-after RCPT)"
        grep -qE "^<[-~] +250 " <<<"$(grep -A1 'RCPT TO' <<<"${out}")" && pass "D17 the member ${T1} may send as ${ALIAS_ADDR}" \
            || fail "D17 the member may not send as the alias: $(grep -E '^<(\*\*|~\*)' <<<"${out}" | tail -1)"
        out="$(swaks --port 587 -tls --auth LOGIN --auth-user "${T2}" --auth-password "${P2}" --from "${ALIAS_ADDR}" --to "${T1}" --quit-after RCPT)"
        grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D17 ${T2}, not a member, may not send as the alias" || fail "D17 a non-member could send as ${ALIAS_ADDR}"
        out="$(swaks --port 25 --from "outside@example.com" --to "${tag}-noalias@${DOMAIN}" --quit-after RCPT)"
        grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D17 an alias without a group does not exist" || fail "D17 ${tag}-noalias@${DOMAIN} accepted"
        subj="d17-in-$$-$(date +%s)"
        if deliver25 "${ALIAS_ADDR}" "${subj}" "to the alias"; then
            [[ -n "$(in_mailbox "${subj}")" ]] && pass "D17 mail to the alias ${ALIAS_ADDR} reaches its member ${T1}$(d25_note)" \
                || fail "D17 mail to ${ALIAS_ADDR} accepted, but not delivered within a minute"
        else fail "D17 mail to the alias ${ALIAS_ADDR} refused: $(d25_refusal)"; fi
    fi
elif [[ "${DEEP}" == 1 && "${ALIASES}" == true ]]; then
    skip "D17 aliases need Authentik test users"
fi

# ── D5: removal from mail-users (ldap, deep) ─────────────────────────────────
# Last of the account checks: for a moment the first test user is out of the group,
# and the directory the checks above rely on says so.
if [[ "${AUTH_BACKEND}" == ldap && -n "${P1}" && -n "${U1_PK}" ]]; then
    _ak POST "/core/groups/${GROUP_PK}/remove_user/" -d "{\"pk\":${U1_PK}}" >/dev/null
    if [[ "${LOGIN_CACHE}" =~ ^[0-9]+$ && "${LOGIN_CACHE}" -gt 0 ]]; then
        # With loginCacheSeconds a removed user keeps access until the cache runs out: by design.
        info "    ! D5 loginCacheSeconds=${LOGIN_CACHE}: a removed user can still log in for up to that long"
        _t0=$(now); _in=1
        while :; do
            [[ "$(imap_login "${T1}" "${P1}")" != *"rc=0"* ]] && { _in=""; break; }
            [[ $(( $(now) - _t0 )) -lt $((LOGIN_CACHE + 5)) ]] || break
            nap 5
        done
        [[ -z "${_in}" ]] && pass "D5 login stops within ${LOGIN_CACHE} s of removal from mail-users (login cache; after $(( $(now) - _t0 )) s)" \
            || fail "D5 login still works ${LOGIN_CACHE} s after removal from mail-users"
    else
        [[ "$(imap_login "${T1}" "${P1}")" != *"rc=0"* ]] && pass "D5 login stops at once when removed from mail-users" || fail "D5 login still works after removal from mail-users"
    fi
fi

# D13: TLS 1.0 and 1.1 are refused; 1.2 is accepted.
for p in 465 993; do
    for v in tls1 tls1_1; do
        if timeout 10 "${OPENSSL}" s_client "-${v}" -cipher 'DEFAULT@SECLEVEL=0' -connect "${IP}:${p}" </dev/null 2>/dev/null | grep -q "Cipher is [A-Z]"; then
            fail "D13 ${p} accepts ${v/tls1_1/TLS 1.1}"; else pass "D13 ${p} refuses $([[ ${v} == tls1 ]] && echo 'TLS 1.0' || echo 'TLS 1.1')"; fi
    done
    timeout 10 "${OPENSSL}" s_client -tls1_2 -connect "${IP}:${p}" </dev/null 2>/dev/null | grep -q "Cipher is [A-Z]" \
        && pass "D13 ${p} accepts TLS 1.2" || fail "D13 ${p} refuses TLS 1.2"
done

echo ""
info "mailserver: ${PASS} passed, ${FAIL} failed, ${SKIP} skipped"
[[ ${FAIL} -eq 0 ]] && info "${GN}All tests passed for module '${VMNAME}'${CL}"
[[ ${FAIL} -eq 0 ]]
