#!/usr/bin/env bash
# Offline check (SPEC.md, Tests) of mail-alias.sh against a stub Authentik API: the
# group names it uses, what it refuses, and what it says. Nothing leaves this machine.
# Usage: tests/alias-stub.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
mkdir -p "${W}/bin" "${W}/cfg"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }

cat > "${W}/bin/common-install-routines.sh" <<'EOF'
info(){ echo "$*"; }; warn(){ echo "WARN $*"; }; error(){ echo "ERR $*"; }; die(){ echo "DIE $*"; exit 1; }; debug(){ :; }
GN=; CL=; BOLD=
get_config_value() { local v; v="$(jq -r --arg k "$1" 'if has($k) then .[$k] else empty end | if type == "string" then . else tojson end' "${CONFIG_DIR}/mailserver.json")"; printf '%s' "${v:-$2}"; }
EOF
printf 'url=https://auth.example\ntoken=t\n' > "${W}/.authentik-credentials.txt"
# Authentik: users lars (1), erik (2), guest (3); groups in ${W}/groups.json
# ({name, pk, users: [usernames]}). lars and erik are in the mail group.
cat > "${W}/bin/curl" <<'EOF'
#!/usr/bin/env bash
m=GET; d=""; url=""
while [[ $# -gt 0 ]]; do case "$1" in -X) m="$2"; shift 2 ;; -d) d="$2"; shift 2 ;; -H) shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
p="${url#*/api/v3}"; echo "${m} ${p} ${d}" >> "${STUB_LOG}"
G="${STUB_DIR}/groups.json"
uname() { case "$1" in 1) echo lars ;; 2) echo erik ;; 3) echo guest ;; esac; }
case "${m} ${p}" in
    "GET /core/users/?username="*) u="${p#*username=}"; u="${u%%&*}"
        case "${u}" in lars) echo '{"results":[{"pk":1,"username":"lars"}]}' ;; erik) echo '{"results":[{"pk":2,"username":"erik"}]}' ;;
                       guest) echo '{"results":[{"pk":3,"username":"guest"}]}' ;; *) echo '{"results":[]}' ;; esac ;;
    "GET /core/groups/?"*) jq '{results: [.[] | {name, pk, users_obj: [.users[] | {username: .}]}]}' "${G}" ;;
    "POST /core/groups/") n="$(jq -r .name <<<"${d}")"; jq --arg n "${n}" '. + [{name: $n, pk: "g-\($n)", users: []}]' "${G}" > "${G}.n" && mv "${G}.n" "${G}"; echo "{\"pk\":\"g-${n}\"}" ;;
    "POST /core/groups/"*"/add_user/") g="${p#/core/groups/}"; g="${g%%/*}"; u="$(uname "$(jq -r .pk <<<"${d}")")"
        jq --arg g "${g}" --arg u "${u}" 'map(if .pk == $g then .users = (if (.users | index($u)) then .users else .users + [$u] end) else . end)' "${G}" > "${G}.n" && mv "${G}.n" "${G}" ;;
    "POST /core/groups/"*"/remove_user/") g="${p#/core/groups/}"; g="${g%%/*}"; u="$(uname "$(jq -r .pk <<<"${d}")")"
        jq --arg g "${g}" --arg u "${u}" 'map(if .pk == $g then .users -= [$u] else . end)' "${G}" > "${G}.n" && mv "${G}.n" "${G}" ;;
    "DELETE /core/groups/"*) g="${p#/core/groups/}"; g="${g%%/*}"; jq --arg g "${g}" 'map(select(.pk != $g))' "${G}" > "${G}.n" && mv "${G}.n" "${G}" ;;
    *) exit 22 ;;
esac
EOF
chmod +x "${W}/bin/"*

reset() { echo '[{"name":"mail-users","pk":"g-mu","users":["lars","erik"]},{"name":"mail-users-acme","pk":"g-mua","users":["lars"]}]' > "${W}/groups.json"; }
run() {
    : > "${W}/log"
    (cd "${W}" && PATH="${W}/bin:${PATH}" TAPPAAS_BIN="${W}/bin" CONFIG_DIR="${W}/cfg" HOME="${W}" STUB_LOG="${W}/log" STUB_DIR="${W}" \
        bash "${HERE}/mail-alias.sh" "$@") > "${W}/out" 2>&1
}
members() { jq -r --arg n "$1" '.[] | select(.name == $n) | .users | join(" ")' "${W}/groups.json"; }

echo "mail-alias.sh against a stub Authentik"
echo '{"vmname":"mailserver","mailDomain":"tappaas.org","extraDomains":["tappaas.biz"],"mailAliases":true}' > "${W}/cfg/mailserver.json"
reset

run add security lars erik
[[ "$(members mail-alias-security)" == "lars erik" ]] && ok "add security lars erik: group mail-alias-security with both" || { bad "group not as expected: $(members mail-alias-security)"; cat "${W}/out"; }
grep -q "lars receives security@ and may send as it" "${W}/out" && ok "  says who receives it" || bad "  no confirmation"
run add security lars
[[ "$(jq '[.[] | select(.name == "mail-alias-security")] | length' "${W}/groups.json")" == 1 ]] && ok "add again: the same group, not a second" || bad "a second group was made"
run add security guest
grep -q "guest is in the alias but has no mailbox" "${W}/out" && ok "a member without a mailbox is named" || bad "no warning for a member without a mailbox"
run list
grep -q "each at: tappaas.org tappaas.biz" "${W}/out" && grep -qE "security +lars erik guest +\(no mailbox: guest\)" "${W}/out" \
    && ok "list: the alias, its members, its domains" || { bad "list output"; cat "${W}/out"; }
run remove security guest
[[ "$(members mail-alias-security)" == "lars erik" ]] && ok "remove guest" || bad "remove did not"
run add lars erik
grep -q "DIE lars is a mailbox" "${W}/out" && ok "refuses an alias named like a mailbox" || bad "accepted an alias that shadows a mailbox"
run add postmaster lars
grep -q "DIE postmaster@ goes to postmasterTarget" "${W}/out" && ok "refuses postmaster (postmasterTarget's)" || bad "accepted postmaster"
run add 'Bad Name' lars
grep -q "DIE 'Bad Name' is not an alias name" "${W}/out" && ok "refuses a malformed name" || bad "accepted a malformed name"
run delete security
[[ -z "$(members mail-alias-security)" ]] && ! grep -q '"mail-alias-security"' "${W}/groups.json" && ok "delete removes the group" || bad "delete left the group"
grep -q '^DELETE /core/groups/g-mu/' "${W}/log" && bad "the mail group itself was touched" || ok "the mail group is never deleted"

echo '{"vmname":"mailserver","mailDomain":"tappaas.org"}' > "${W}/cfg/mailserver.json"
run add info lars
grep -q "WARN mailAliases is not on" "${W}/out" && ok "mailAliases off: says the group takes effect once it is on" || bad "no warning with mailAliases off"

echo '{"vmname":"mailserver-acme","mailDomain":"acme.example","mailAliases":true}' > "${W}/cfg/mailserver.json"
run add info lars --instance mailserver-acme
[[ "$(members mail-acme-alias-info)" == "lars" ]] && ok "an environment's instance: mail-acme-alias-info" || { bad "environment instance group: $(jq -c . "${W}/groups.json")"; cat "${W}/out"; }

echo
echo "alias stubs: ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
