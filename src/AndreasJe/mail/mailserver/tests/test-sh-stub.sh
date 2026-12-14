#!/usr/bin/env bash
# Offline check (SPEC.md, Tests) of test.sh itself: what a quick run and a deep run do,
# how long they wait, and that a deep run leaves nothing behind in Authentik or on the
# VM, also when it is stopped half way. Every outside command is a stub: ssh, swaks,
# openssl, curl (Authentik's API and the IMAP login), and a fake clock behind sleep
# and date, so a deep run's minutes of waiting take seconds. A stub Authentik shows
# new objects to the server only after a cache delay; a stub Rspamd greylists the
# first message to each recipient for 300 s. Nothing leaves this machine.
# Usage: tests/test-sh-stub.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
mkdir -p "${W}/bin" "${W}/cfg"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
REAL_DATE="$(command -v gdate || command -v date)"
REAL_SLEEP="$(command -v sleep)"

cat > "${W}/bin/common-install-routines.sh" <<'EOF'
info(){ echo "$*"; }; warn(){ echo "WARN $*"; }; error(){ echo "ERR $*"; }; die(){ echo "DIE $*"; exit 1; }; debug(){ :; }
GN=; CL=; BOLD=
get_config_value() { local v; v="$(jq -r --arg k "$1" 'if has($k) then .[$k] else empty end | if type == "string" then . else tojson end' "${CONFIG_DIR}/mailserver.json")"; printf '%s' "${v:-$2}"; }
EOF
jq -n '{vmname:"mailserver", zone0:"dmz", node:"n1", vmid:330, mailDomain:"invalid.example",
        authBackend:"ldap", mailAliases:true, recipientDelimiter:"+-"}' > "${W}/cfg/mailserver.json"

# The fake clock: sleep moves it on, date +%s reads it. STUB_BLOCK=1 makes a long
# sleep (over a minute) a real one, for the stop test.
cat > "${W}/bin/sleep" <<EOF
#!/usr/bin/env bash
n="\${1%.*}"; echo "\${n}" >> "\${STUB}/sleeps"
if [[ -n "\${STUB_BLOCK:-}" && "\${n}" -gt 60 ]]; then touch "\${STUB}/blocked"; exec "${REAL_SLEEP}" 30; fi
c=\$(<"\${STUB}/clock"); echo \$((c + n)) > "\${STUB}/clock"
EOF
cat > "${W}/bin/date" <<EOF
#!/usr/bin/env bash
case "\$*" in
    +%s) cat "\${STUB}/clock" ;;
    +%s%N) echo "\$(<"\${STUB}/clock")000000000" ;;
    *) exec "${REAL_DATE}" "\$@" ;;
esac
EOF

# Authentik (curl to /api/v3) and the IMAP login (curl imaps://). A user or group is
# seen by the mail server once the clock passes its creation + STUB_CACHE_S.
cat > "${W}/bin/curl" <<'EOF'
#!/usr/bin/env bash
m=GET; url=""; user=""; data=""
while [[ $# -gt 0 ]]; do case "$1" in -X) m="$2"; shift 2 ;; --user) user="$2"; shift 2 ;; -d) data="$2"; shift 2 ;; -H|-o|-w|--max-time) shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
now=$(<"${STUB}/clock")
case "${url}" in
    */api/v3/*)
        p="${url#*/api/v3}"; echo "${m} ${p}" >> "${STUB}/ak.log"
        case "${m} ${p}" in
            "GET /admin/version/") echo '{"version_current":"2026.8.5"}' ;;
            "GET /core/groups/?page_size=500") echo '{"results":[{"pk":"g-mail","name":"mail-users"}]}' ;;
            "POST /core/users/")
                n=$(( $(cat "${STUB}/users" 2>/dev/null || echo 0) + 1 )); echo "${n}" > "${STUB}/users"
                [[ -f "${STUB}/seen_at" ]] || echo $((now + STUB_CACHE_S)) > "${STUB}/seen_at"
                printf '{"pk":%s,"uid":"%064d"}\n' "$((100 + n))" "${n}" ;;
            "POST /core/groups/") echo '{"pk":"g-alias"}'; echo $((now + STUB_CACHE_S)) > "${STUB}/alias_at" ;;
            "POST /core/groups/g-mail/remove_user/") echo "${data}" >> "${STUB}/removed"; echo '{}' ;;
            "GET /core/tokens/"*"/view_key/") t="${p#/core/tokens/}"; echo "{\"key\":\"pw-${t%%-app/*}\"}" ;;
            *) echo '{}' ;;
        esac ;;
    imaps://*)
        u="${user%%:*}"; pw="${user#*:}"; u="${u%@*}"
        [[ -f "${STUB}/seen_at" && ${now} -ge $(<"${STUB}/seen_at") && "${pw}" == "pw-${u}" && "${u}" != *c ]] || exit 67
        [[ "${u}" == *a && -s "${STUB}/removed" ]] && exit 67
        echo 000 ;;
    *) exit 7 ;;
esac
EOF

# The VM over ssh: the commands test.sh sends, answered as a healthy server would.
cat > "${W}/bin/ssh" <<'EOF'
#!/usr/bin/env bash
for a; do c="${a}"; done
echo "$(<"${STUB}/clock") ${c}" >> "${STUB}/ssh.log"
now=$(<"${STUB}/clock")
case "${c}" in
    true) exit 0 ;;
    *"doveadm user -u"*) [[ -f "${STUB}/seen_at" && ${now} -ge $(<"${STUB}/seen_at") ]] && echo ok ;;
    *"doveadm kick"*) touch "${STUB}/kicked" ;;
    *"doveadm who"*) [[ -f "${STUB}/kicked" ]] && echo 0 || echo 1 ;;
    *"configdump greylist"*) echo 300 ;;
    *"journalctl -u rspamd"*) exit 0 ;;
    *"find /var/vmail/"*) echo /var/vmail/ldap/x/new/1 ;;
    *) exit 0 ;;
esac
EOF

# swaks: recipients exist once Authentik's objects are seen; the first message from
# this sender to a recipient is greylisted for 300 s.
cat > "${W}/bin/swaks" <<'EOF'
#!/usr/bin/env bash
port=""; to=""; pw=""; quit=""; from=""; au=""
while [[ $# -gt 0 ]]; do case "$1" in --port) port="$2"; shift 2 ;; --to) to="$2"; shift 2 ;; --from) from="$2"; shift 2 ;; --auth-password) pw="$2"; shift 2 ;; --auth-user) au="$2"; shift 2 ;; --quit-after) quit="$2"; shift 2 ;; --header|--body|--attach|--server|--helo|--timeout|--auth) shift 2 ;; *) shift ;; esac; done
now=$(<"${STUB}/clock"); seen() { [[ -f "${STUB}/$1" && ${now} -ge $(<"${STUB}/$1") ]]; }
if [[ "${quit}" == AUTH ]]; then [[ "${pw}" == pw-* ]] && echo "<-  235 2.7.0 ok" || echo "<** 535 5.7.8 failed"; exit 0; fi
echo "~> RCPT TO:<${to}>"
local_part="${to%@*}"
if [[ "${port}" == 25 ]] && { [[ "${to}" != *@invalid.example ]] || [[ "${local_part}" == nobody-* || "${local_part}" == *c || "${local_part}" == *-noalias ]] \
        || { [[ "${local_part}" == *x ]] && ! seen alias_at; } || { [[ "${local_part}" == mailtest* && "${local_part}" != *x ]] && ! seen seen_at; }; }; then
    echo "<** 550 5.1.1 rejected"; echo "${now} ${port} ${to} 550" >> "${STUB}/swaks.log"; exit 0
fi
# submission: a login, and only as the own address (+/- sub-addresses), or the alias for its member
if [[ "${port}" != 25 ]]; then
    f="${from%@*}"; f="${f%%[+-]*}"; a="${au%@*}"
    if [[ -z "${au}" ]] || ! [[ "${from}" == *@invalid.example && ( "${f}" == "${a}" || ( "${f}" == *x && "${a}" == *a ) ) ]]; then
        echo "<** 553 5.7.1 rejected"; exit 0
    fi
fi
echo "<-  250 2.1.5 Ok"
[[ "${quit}" == RCPT ]] && exit 0
# D11's GTUBE, .exe and EICAR come from outside@example.com: refused for their content
[[ "${from}" == outside@example.com ]] && { echo "<** 550 5.7.1 Attachment not allowed"; exit 0; }
if [[ "${port}" == 25 && "${from}" == probe@mailtest.invalid ]]; then
    k="${STUB}/grey-$(printf '%s' "${to}" | cksum | cut -d' ' -f1)"
    [[ -f "${k}" ]] || echo "${now}" > "${k}"
    if [[ $((now - $(<"${k}"))) -lt 300 ]]; then echo "<** 451 4.7.1 Try again later"; echo "${now} ${port} ${to} 451" >> "${STUB}/swaks.log"; exit 0; fi
fi
echo "<-  250 2.0.0 Ok: queued as X"; echo "${now} ${port} ${to} queued" >> "${STUB}/swaks.log"
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "${W}/bin/openssl"
chmod +x "${W}/bin/"*
printf 'url=https://ak.example\ntoken=t\n' > "${W}/.authentik-credentials.txt"

# run <name> [args...]: test.sh in a fresh stub state ${W}/<name>, its output in out
run() {
    local n="$1"; shift
    S="${W}/${n}"; mkdir -p "${S}"; echo 1800000000 > "${S}/clock"
    ( cd "${HERE}" && env HOME="${W}" PATH="${W}/bin:${PATH}" TAPPAAS_BIN="${W}/bin" CONFIG_DIR="${W}/cfg" STUB="${S}" \
        STUB_CACHE_S="${STUB_CACHE_S:-40}" MAILSERVER_TEST_ADDR=127.0.0.1 "$@" ) > "${S}/out" 2>&1
}
sum_sleeps() { awk '{s+=$1} END {print s+0}' "${S}/sleeps" 2>/dev/null || echo 0; }
# created_deleted: every user, token and group the run made in Authentik, and was it deleted
created_deleted() {
    local made=0 gone=0 pk
    for pk in $(seq 101 $((100 + $(cat "${S}/users" 2>/dev/null || echo 0)))); do
        made=$((made + 1)); grep -qx "DELETE /core/users/${pk}/" "${S}/ak.log" && gone=$((gone + 1))
    done
    made=$((made + $(grep -c '^POST /core/tokens/$' "${S}/ak.log"))); gone=$((gone + $(grep -c '^DELETE /core/tokens/' "${S}/ak.log")))
    made=$((made + $(grep -c '^POST /core/groups/$' "${S}/ak.log"))); gone=$((gone + $(grep -c '^DELETE /core/groups/' "${S}/ak.log")))
    echo "${made} ${gone}"
}

echo "test.sh, quick (what an update runs)"
run quick ./test.sh mailserver
if grep -qE '^(POST|DELETE)' "${S}/ak.log" 2>/dev/null; then bad "a quick run wrote to Authentik: $(grep -E '^(POST|DELETE)' "${S}/ak.log" | head -2 | tr '\n' ' ')"
else ok "a quick run creates nothing in Authentik"; fi
[[ $(sum_sleeps) -le 10 ]] && ok "a quick run waits $(sum_sleeps) s in all" || bad "a quick run waits $(sum_sleeps) s"
[[ ! -s "${S}/swaks.log" ]] || ! grep -q ' 451$\| queued$' "${S}/swaks.log" && ok "a quick run sends no mail" || bad "a quick run sent mail: $(head -2 "${S}/swaks.log")"
for id in "D3 wrong login is an authentication failure" "D6 relay" "D7 submission without login" "D9 unknown recipient"; do
    grep -q "✓ ${id}" "${S}/out" && ok "quick runs ${id%% *}" || bad "quick has no passing ${id}"
done
grep -qE '✓ D(1|2|4|5|8|1[0-24-7]) ' "${S}/out" && bad "quick ran a deep check: $(grep -oE '✓ D(1|2|4|5|8|1[0-24-7]) [^(]*' "${S}/out" | head -1)" || ok "quick runs no check that needs a test account"
grep -q 'SKIP: D' "${S}/out" && bad "quick counts the deep checks as skipped" || ok "quick does not count the deep checks as skipped"
grep -q "quick: --deep adds" "${S}/out" && ok "quick says how to get the rest" || bad "quick does not say it is quick"

echo "test.sh --deep"
run deep ./test.sh --deep mailserver
grep -q "^mailserver tests on mailserver.dmz.internal .*deep" "${S}/out" && ok "--deep is a switch, not the VM's name" || bad "--deep was not taken: $(head -1 "${S}/out")"
read -r made gone <<<"$(created_deleted)"
[[ ${made} -ge 7 && ${made} == "${gone}" ]] && ok "all ${made} Authentik objects it made are deleted" || bad "made ${made} Authentik objects, deleted ${gone}"
grep -q 'rm -rf -- /var/vmail/ldap/' "${S}/ssh.log" && ok "the test users' mailboxes are removed" || bad "the mailboxes are not removed"
[[ $(grep -c "waiting for the outpost" "${S}/out") == 1 ]] && ok "one wait for the directory, for the users and the alias group" || bad "$(grep -c "waiting for the outpost" "${S}/out") directory waits"
n_grey=$(grep -c "greylisted, as first mail" "${S}/out")
[[ ${n_grey} -le 1 ]] && ok "the greylist time is waited out once (${n_grey}x), not per recipient" || bad "the greylist time is waited out ${n_grey} times"
for id in "D16 mail to mailtest[0-9]*b+d16shop" "D16 mail to mailtest[0-9]*b-d16shop" "D17 mail to the alias" "D14 revoke" "D5 login stops" "D1 app password logs in on 993"; do
    grep -q "✓ ${id}" "${S}/out" && ok "deep: ${id/\[0-9\]\*/<n>} passes" || bad "deep: no passing ${id}"
done
[[ $(grep -n '✓ D17 mail to the alias' "${S}/out" | cut -d: -f1) -lt $(grep -n '✓ D5 ' "${S}/out" | cut -d: -f1) ]] \
    && ok "D5 (removal from the group) runs after the alias delivery" || bad "D5 runs before D17's delivery"
t=$(sum_sleeps)
[[ ${t} -le $((300 + 60)) ]] && ok "a deep run waits ${t} s in all (one greylist time and the directory, overlapped)" || bad "a deep run waits ${t} s"

echo "test.sh, deep, TAPPAAS_TEST_DEEP=1 (as test-module.sh --deep sets it)"
run envdeep env TAPPAAS_TEST_DEEP=1 ./test.sh mailserver
grep -q "waiting for the outpost" "${S}/out" && ok "TAPPAAS_TEST_DEEP=1 runs the deep part" || bad "TAPPAAS_TEST_DEEP=1 did not run the deep part"
run envquick env TAPPAAS_TEST_DEEP=0 ./test.sh mailserver
grep -qE '^(POST|DELETE)' "${S}/ak.log" 2>/dev/null && bad "TAPPAAS_TEST_DEEP=0 ran the deep part" || ok "TAPPAAS_TEST_DEEP=0 is quick"

echo "test.sh --deep, stopped during the greylist wait"
S="${W}/stopped"; mkdir -p "${S}"; echo 1800000000 > "${S}/clock"
( cd "${HERE}" && exec env HOME="${W}" PATH="${W}/bin:${PATH}" TAPPAAS_BIN="${W}/bin" CONFIG_DIR="${W}/cfg" STUB="${S}" \
    STUB_CACHE_S=40 STUB_BLOCK=1 MAILSERVER_TEST_ADDR=127.0.0.1 ./test.sh --deep mailserver ) > "${S}/out" 2>&1 &
tpid=$!
for _i in $(seq 1 300); do [[ -f "${S}/blocked" ]] && break; "${REAL_SLEEP}" 0.1; done
t0=$(date +%s); kill -TERM "${tpid}"; wait "${tpid}"; rc=$?; t1=$(date +%s)
[[ -f "${S}/blocked" ]] && ok "the run reached the greylist wait" || bad "the run never reached the greylist wait"
[[ ${rc} -ne 0 && $((t1 - t0)) -le 5 ]] && ok "a TERM ends it at once (exit ${rc}, $((t1 - t0)) s)" || bad "a TERM took $((t1 - t0)) s (exit ${rc})"
read -r made gone <<<"$(created_deleted)"
[[ ${made} -ge 7 && ${made} == "${gone}" ]] && ok "stopped, it still deletes all ${made} Authentik objects it made" || bad "stopped: made ${made}, deleted ${gone}"
grep -q 'rm -rf -- /var/vmail/ldap/' "${S}/ssh.log" && ok "stopped, it still removes the mailboxes" || bad "stopped: the mailboxes are left"

echo ""
echo "test.sh stub checks: ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
