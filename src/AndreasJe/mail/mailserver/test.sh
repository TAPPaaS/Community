#!/usr/bin/env bash
# TAPPaaS Module: mailserver — tests (SPEC section 15)
#
# Build-out phase B1: the local part of the F tier and D6 to D12 with the local
# test accounts, which together with tests/s3-eval.sh make gate G1. Mail is sent
# and read from the mothership against the VM's zone address, so the relay and
# login rules are tested as an outside client meets them.
#
# Usage: ./test.sh [vmname]
# Exit: 0 all passed, 1 a check failed, 2 the VM cannot be reached

set -uo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh"

VMNAME="$(get_config_value 'vmname' "${1:-mailserver}")"
MAIL_HOST="${VMNAME}.$(get_config_value 'zone0' 'dmz').internal"
DOMAIN="$(get_config_value 'mailDomain' 'invalid.example')"
AUTH_BACKEND="$(get_config_value 'authBackend' 'local')"
VIRUS="$(get_config_value 'virusScanning' 'false')"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)

PASS=0; FAIL=0; SKIP=0
pass() { PASS=$((PASS+1)); info "    ${GN}✓${CL} $*"; }
fail() { FAIL=$((FAIL+1)); error "    ✗ $*"; }
skip() { SKIP=$((SKIP+1)); info "    ⊘ SKIP: $*"; }
on_vm() { ssh "${SSH_OPTS[@]}" "tappaas@${MAIL_HOST}" "$@"; }

WORK="$(mktemp -d)"; chmod 700 "${WORK}"
trap 'rm -rf "${WORK}"' EXIT

info "${BOLD}mailserver tests on ${MAIL_HOST} (mail domain ${DOMAIN})${CL}"
on_vm true 2>/dev/null || { error "cannot reach ${MAIL_HOST} over SSH"; exit 2; }
IP="$(getent hosts "${MAIL_HOST}" | awk '{print $1; exit}')"

# tool <name> <nixpkgs attr>: the binary from PATH, else from nixpkgs (the mothership has neither by default)
tool() {
    command -v "$1" 2>/dev/null && return
    local out; out="$(nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths "nixpkgs#$2" 2>/dev/null | tail -1)"
    [[ -x "${out}/bin/$1" ]] && echo "${out}/bin/$1"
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
for p in 110 143 995 4190; do
    if [[ " ${listening} " == *" ${p} "* ]]; then fail "F3 ${p} listening"
    elif timeout 5 bash -c "</dev/tcp/${IP}/${p}" 2>/dev/null; then fail "F3 ${p} reachable"
    else pass "F3 ${p} closed"; fi
done

cert="$(timeout 10 "${OPENSSL}" s_client -connect "${IP}:993" -servername "mail.${DOMAIN}" </dev/null 2>/dev/null | "${OPENSSL}" x509 -noout -subject -enddate 2>/dev/null)"
if [[ "${cert}" == *"mail.${DOMAIN}"* ]]; then
    left=$(( ($(date -d "$(sed -n 's/^notAfter=//p' <<<"${cert}")" +%s) - $(date +%s)) / 86400 ))
    [[ ${left} -gt 14 ]] && pass "F4 certificate for mail.${DOMAIN}, ${left} days left" || fail "F4 certificate expires in ${left} days"
else
    fail "F4 no certificate for mail.${DOMAIN} on 993 (${cert:-none})"
fi

old="$(on_vm "sudo find /var/lib/postfix/queue/deferred -type f -mmin +240 2>/dev/null | wc -l")"
[[ "${old:-1}" -eq 0 ]] && pass "F10 no deferred mail older than 4 hours" || fail "F10 ${old} deferred message(s) older than 4 hours"
use="$(on_vm "df --output=pcent /var/vmail | tail -1 | tr -dc 0-9")"
[[ "${use:-100}" -lt 80 ]] && pass "F11 mail volume at ${use} %" || fail "F11 mail volume at ${use} %"

# ── D6 to D12 with the local test accounts ───────────────────────────────────
if [[ "${AUTH_BACKEND}" != local ]]; then
    skip "D6-D12 here need authBackend local (ldap runs D1-D5 from B2)"
else
    info "  D: relay, submission, delivery, filters (local test accounts)"
    T1="test1@${DOMAIN}"; T2="test2@${DOMAIN}"
    on_vm "sudo cat /etc/secrets/mail-test1.pw" > "${WORK}/t1"; on_vm "sudo cat /etc/secrets/mail-test2.pw" > "${WORK}/t2"
    [[ -s "${WORK}/t1" && -s "${WORK}/t2" ]] || { fail "cannot read the test passwords"; }
    P1="$(<"${WORK}/t1")"
    auth1=(--auth LOGIN --auth-user "${T1}" --auth-password "${P1}")

    out="$(swaks --port 25 --from "${T1}" --to "someone@example.com" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D6 relay on 25 to an outside domain refused" || fail "D6 relay on 25 not refused"

    out="$(swaks --port 587 -tls --from "${T1}" --to "${T2}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D7 submission without login refused" || fail "D7 submission without login accepted"

    out="$(swaks --port 587 -tls "${auth1[@]}" --from "${T2}" --to "${T2}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D8 sending as another user's address refused" || fail "D8 sending as ${T2} while logged in as ${T1} accepted"

    out="$(swaks --port 25 --from "outside@example.com" --to "nobody-$$@${DOMAIN}" --quit-after RCPT)"
    grep -qE "^<(\*\*|~\*) 5[0-9]{2}" <<<"${out}" && pass "D9 unknown recipient refused during SMTP" || fail "D9 unknown recipient not refused"

    subj="d10-$$-$(date +%s)"
    out="$(swaks --port 465 --tlsc "${auth1[@]}" --from "${T1}" --to "${T2}" --header "Subject: ${subj}" --body "round trip")"
    if grep -qE "^<[-~] +250 .*queued" <<<"${out}"; then
        got=""
        for _i in $(seq 1 12); do
            got="$(on_vm "sudo find /var/vmail/${DOMAIN}/test2/ -type f \\( -path '*/cur/*' -o -path '*/new/*' \\) -exec grep -ls 'Subject: ${subj}' {} + 2>/dev/null | head -1")"
            [[ -n "${got}" ]] && break; sleep 5
        done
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

echo ""
info "mailserver: ${PASS} passed, ${FAIL} failed, ${SKIP} skipped"
[[ ${FAIL} -eq 0 ]] && info "${GN}All tests passed for module '${VMNAME}'${CL}"
[[ ${FAIL} -eq 0 ]]
