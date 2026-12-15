#!/usr/bin/env bash
#
# tests/e2e-crawlers.sh — crawler visibility and control (D27) on a live cluster, with one
# throwaway site (cr-a, content from the module's static fixture). Crawlers are
# recognised and named in the access log; one from its operator's published
# addresses is verified, one from elsewhere is refused; a policy set through a
# portal request keeps AI training crawlers out and writes robots.txt; the
# statistics reach the portal's file. Then the policy is lifted again.
#
# Usage: tests/e2e-crawlers.sh [log-dir]

# shellcheck disable=SC2319  # $? after [[ ]] is the check's result, on purpose
set -uo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
LOGS="${1:-$(mktemp -d)}"
mkdir -p "${LOGS}"
CFG=/home/tappaas/config
M="${ROOT}/manager/webhost-manager/webhost-manager"
# shellcheck source=_identities.sh
. "${ROOT}/tests/_identities.sh"
# The same lookup as the module's own (lib/common.sh), so the tests use its names.
BASE="$(WEBHOST_CONFIG_DIR="${CFG}" INSTANCE=webhost bash -c '. "$1/lib/common.sh" && webhost_base_domain' _ "${ROOT}")"
[[ -n "${BASE}" ]] || { echo "no base domain: neither the webhost's environment nor the default one has domains.primary" >&2; exit 2; }
S=cr-a
PASS=0
FAIL=0

# shellcheck source=/dev/null
. /home/tappaas/bin/common-install-routines.sh
export WEBHOST_CONFIG_DIR="${CFG}"
# shellcheck source=../lib/common.sh
. "${ROOT}/lib/common.sh"
# shellcheck source=../lib/webhost.sh
. "${ROOT}/lib/webhost.sh"
error() { :; }
webhost_locate

res() { if [[ "$2" == 0 ]]; then printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); else printf '  FAIL: %s%s\n' "$1" "${3:+ ($3)}"; FAIL=$((FAIL + 1)); fi; }
hex6() { printf '%06x' $(( (RANDOM << 9 ^ RANDOM) & 0xffffff )); }
gx() { local v n; v="$(jq -r .vmid "${CFG}/${S}.json")"; n="$(resolve_lxc_node "${v}")" || return 1; ssh -o BatchMode=yes "root@${n}" "pct exec ${v} -- $1"; }
request() {
    local id
    id="$(date -u +%Y%m%dT%H%M%SZ)-$(hex6)"
    webhost_sh "${id}" "$(jq -c --arg id "${id}" '. + {id: $id, status: "new", created: (now | todate)}' <<<"$1")" <<'EOF'
printf '%s\n' "$2" > "/srv/webhost/portal/requests/$1.json"; chown webhost-portal:webhost-portal "/srv/webhost/portal/requests/$1.json"
EOF
    echo "${id}" >>"${LOGS}/requests"
    echo "${id}"
}
status() { webhost_sh "$1" <<'EOF'
jq -r '.status + " " + (.message // "")' "/srv/webhost/portal/requests/$1.json"
EOF
}
# settle <request-id> [log] — run the sync until the request has an outcome. The
# portal's own timer may take the request first, so one sync is not enough.
settle() {
    local _ st
    for _ in $(seq 1 120); do
        "${M}" portal sync >>"${2:-${LOGS}/sync.log}" 2>&1 || true
        st="$(status "$1" | cut -d' ' -f1)"
        case "${st}" in new|checking|inspecting|creating|applying|restoring|deleting|"") sleep 5 ;; *) return 0 ;; esac
    done
    return 1
}
# get <user-agent> <forwarded-for|-> [path] — the status the site answers, asked from the webhost container's side of the proxy
get() {
    local xff=(); [[ "$2" == - ]] || xff=(-H "X-Forwarded-For: $2")
    gx "curl -s -o /dev/null -w %{http_code} -A '$1' ${xff[*]@Q} http://127.0.0.1${3:-/}"
}
RANGES="${CFG}/webhost-crawler-ranges.json"

[[ ! -f "${CFG}/${S}.json" ]] || { echo "${S} already exists — delete it first"; exit 2; }
[[ -s "${RANGES}" ]] || { echo "no crawler ranges yet — run the webhost update first"; exit 2; }
# An address inside GPTBot's published ranges: the first address of its first IPv4 range.
IN="$(jq -r '[.ranges.gptbot[] | select(test(":") | not)][0] | split("/")[0]' "${RANGES}")"

echo "a site"
jq -n --arg d "${S}.${BASE}" '{template: "static", runtime: "static", source: {fixture: "static"},
    public: {domain: $d}, size: {cores: 1, memory: 512, diskSize: "4G"}}' >"${LOGS}/site.json"
"${M}" site add "${S}" "${LOGS}/site.json" >"${LOGS}/add.log" 2>&1; res "the site is created" $? "${LOGS}/add.log"
"${M}" site modify "${S}" --set owner=ann >/dev/null 2>&1

echo "every crawler let in"
c="$(get 'Mozilla/5.0 (compatible; GPTBot/1.2; +https://openai.com/gptbot)' "${IN}")"; [[ "${c}" == 200 ]]; res "GPTBot from OpenAI's addresses is served" $? "${c}"
c="$(get 'Mozilla/5.0 (compatible; GPTBot/1.2; +https://openai.com/gptbot)' 192.0.2.7)"; [[ "${c}" == 403 ]]; res "GPTBot from elsewhere is refused" $? "${c}"
c="$(get 'Mozilla/5.0 (compatible; GPTBot/1.2)' 192.0.2.7 /robots.txt)"; [[ "${c}" != 403 ]]; res "robots.txt is never refused" $? "${c}"
c="$(get 'Mozilla/5.0 (compatible; ClaudeBot/1.0; +claudebot@anthropic.com)' 192.0.2.8)"; [[ "${c}" == 200 ]]; res "a crawler without published addresses is served" $? "${c}"
c="$(get 'Mozilla/5.0 (X11; Linux x86_64) Firefox/140.0' 192.0.2.9)"; [[ "${c}" == 200 ]]; res "people are served" $? "${c}"
gx "journalctl -u caddy -o cat --since -5min" >"${LOGS}/access.log" 2>/dev/null
grep -q '"crawler":"gptbot:verified"' "${LOGS}/access.log" && grep -q '"crawler":"gptbot:claimed"' "${LOGS}/access.log" && grep -q '"crawler":"claudebot:unverified"' "${LOGS}/access.log"
res "the access log names each crawler and how sure it is" $?

echo "AI training crawlers kept out, from the portal"
id="$(request "$(jq -nc --arg s "${S}" '{kind: "crawlers", user: "ann", groups: ["webhost"], site: $s, policy: "no-training"}')")"
settle "${id}" "${LOGS}/sync-on.log"
st="$(status "${id}")"; [[ "${st}" == done* ]]; res "the request is done" $? "${st}"
c="$(get 'Mozilla/5.0 (compatible; GPTBot/1.2; +https://openai.com/gptbot)' "${IN}")"; [[ "${c}" == 403 ]]; res "a verified training crawler is now refused" $? "${c}"
c="$(get 'Mozilla/5.0 (compatible; ClaudeBot/1.0)' 192.0.2.8)"; [[ "${c}" == 403 ]]; res "so is one without published addresses" $? "${c}"
c="$(get 'Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)' "$(jq -r '[.ranges.bingbot[] | select(test(":") | not)][0] | split("/")[0]' "${RANGES}")")"; [[ "${c}" == 200 ]]
res "a search engine still comes in" $? "${c}"
c="$(get 'Mozilla/5.0 (X11; Linux x86_64) Firefox/140.0' 192.0.2.9)"; [[ "${c}" == 200 ]]; res "people are still served" $? "${c}"
r="$(gx "curl -s http://127.0.0.1/robots.txt")"
grep -q 'User-agent: GPTBot' <<<"${r}" && grep -q 'User-agent: Google-Extended' <<<"${r}" && grep -q '^Disallow: /' <<<"${r}" && ! grep -qi 'User-agent: Googlebot$' <<<"${r}"
res "robots.txt tells training crawlers to stay out, and search engines nothing" $?
"${M}" portal checks >>"${LOGS}/checks.log" 2>&1
n="$(webhost_sh "${S}" <<<'jq -r --arg s "$1" "[.sites[\$s].crawlers[]? | select(.id == \"gptbot\")] | length" /srv/webhost/portal/crawlers.json 2>/dev/null')"
[[ "${n:-0}" -ge 1 ]]; res "the portal's statistics list the crawler" $? "${n}"

echo "policy lifted"
id="$(request "$(jq -nc --arg s "${S}" '{kind: "crawlers", user: "ann", groups: ["webhost"], site: $s, policy: "allow"}')")"
settle "${id}" "${LOGS}/sync-off.log"
st="$(status "${id}")"; [[ "${st}" == done* ]]; res "the request is done" $? "${st}"
c="$(get 'Mozilla/5.0 (compatible; GPTBot/1.2; +https://openai.com/gptbot)' "${IN}")"; [[ "${c}" == 200 ]]; res "the training crawler is served again" $? "${c}"
r="$(gx "curl -s http://127.0.0.1/robots.txt")"; ! grep -q 'Managed by webhost' <<<"${r}"; res "robots.txt is the site's own again" $?
id="$(request "$(jq -nc --arg s "${S}" '{kind: "crawlers", user: "bob", groups: ["webhost"], site: $s, policy: "no-ai"}')")"
settle "${id}" "${LOGS}/sync-off.log"
st="$(status "${id}")"; [[ "${st}" == rejected* ]]; res "someone else cannot change it" $? "${st}"

echo "teardown"
"${M}" site delete "${S}" --remove >"${LOGS}/teardown.log" 2>&1
rm -f "${CFG}/webhost-deleted/${S}.json"
rm -rf "${CFG}/declarations/${S}"
# Only this run's requests: the portal's own history stays.
webhost_sh "$(tr '\n' ' ' <"${LOGS}/requests")" <<'EOF'
for id in $1; do rm -f "/srv/webhost/portal/requests/${id}.json"; done
EOF
"${M}" portal sync >>"${LOGS}/teardown.log" 2>&1
[[ ! -f "${CFG}/${S}.json" ]]; res "nothing left" $?

echo ""
echo "e2e-crawlers: ${PASS} passed, ${FAIL} failed (logs: ${LOGS})"
[[ "${FAIL}" -eq 0 ]]
