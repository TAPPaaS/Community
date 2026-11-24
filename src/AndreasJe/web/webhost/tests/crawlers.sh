#!/usr/bin/env bash
#
# tests/crawlers.sh — crawler list, Caddy rules, robots.txt, range refresh and
# log statistics (SPEC D27) without a cluster.
#
# Usage: tests/crawlers.sh        (exit 0 when every check passes)

set -uo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
WORK="$(mktemp -d)"
SRV=""
trap '[[ -n "${SRV}" ]] && kill "${SRV}" 2>/dev/null; rm -rf -- "${WORK:?}"' EXIT
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "${d}"; else bad "${d}"; fi; }

export WEBHOST_ROOT="${ROOT}"
export CRAWLER_RANGES="${WORK}/ranges.json"
# shellcheck source=../lib/crawlers.sh
source "${ROOT}/lib/crawlers.sh"

NOW=1800000000
FRESH=$((NOW - 3600))
STALE=$((NOW - 8 * 86400))
write_ranges() { # <epoch>
    cat >"${CRAWLER_RANGES}" <<JSON
{"fetched": {"gptbot": $1, "googlebot": $1}, "ranges": {"gptbot": ["1.2.3.0/24", "2001:db8::/32"], "googlebot": ["66.249.64.0/27"]}}
JSON
}

echo "crawlers.json"
check "parses" jq -e '.crawlers | length > 20' "${CRAWLERS_JSON}"
check "ids unique and well-formed" jq -e '[.crawlers[].id] as $i | ($i | length) == ($i | unique | length) and all($i[]; test("^[a-z0-9-]+$"))' "${CRAWLERS_JSON}"
check "categories valid" jq -e 'all(.crawlers[]; .category | IN("ai-training", "ai-answers", "search", "other"))' "${CRAWLERS_JSON}"
check "every entry has a ua or is robotsOnly with a token" jq -e 'all(.crawlers[]; (.ua | type == "string") or (.robotsOnly == true and (.robots | type == "string")))' "${CRAWLERS_JSON}"
check "ranges are https URLs or null" jq -e 'all(.crawlers[]; .ranges == null or (.ranges | startswith("https://")))' "${CRAWLERS_JSON}"
check "catalog is valid JSON with verifiable flag" bash -c "$(declare -f crawlers_catalog); CRAWLERS_JSON='${CRAWLERS_JSON}'; crawlers_catalog | jq -e '.gptbot.verifiable == true and .claudebot.verifiable == false'"

echo "policy"
[[ -z "$(crawlers_policy_blocks allow)" ]] && ok "allow blocks nothing" || bad "allow blocks nothing"
[[ "$(crawlers_policy_blocks no-training)" == "ai-training" ]] && ok "no-training blocks ai-training" || bad "no-training blocks ai-training"
[[ "$(crawlers_policy_blocks no-ai | paste -sd,)" == "ai-training,ai-answers" ]] && ok "no-ai blocks training and answers" || bad "no-ai blocks training and answers"
crawlers_policy_blocks bogus >/dev/null 2>&1 && bad "unknown policy fails" || ok "unknown policy fails"

echo "caddy rules"
write_ranges "${FRESH}"
out="$(crawlers_caddy allow "${NOW}")"
grep -q '^	@cr_gptbot header_regexp User-Agent (?i)GPTBot$' <<<"${out}" && ok "named matcher per crawler" || bad "named matcher per crawler"
grep -q 'log_append @crv_gptbot crawler gptbot:verified' <<<"${out}" && ok "fresh ranges log verified" || bad "fresh ranges log verified"
grep -q 'log_append @crc_gptbot crawler gptbot:claimed' <<<"${out}" && ok "fresh ranges log claimed" || bad "fresh ranges log claimed"
grep -q 'client_ip 1.2.3.0/24 2001:db8::/32$' <<<"${out}" && ok "client_ip on one line" || bad "client_ip on one line"
grep -q 'log_append @cr_claudebot crawler claudebot:unverified' <<<"${out}" && ok "no ranges logs unverified" || bad "no ranges logs unverified"
grep -q 'respond @cri_gptbot 403' <<<"${out}" && ok "allow still refuses impostors" || bad "allow still refuses impostors"
grep -q 'respond @crx_' <<<"${out}" && bad "allow has no policy refusal" || ok "allow has no policy refusal"
[[ "${out}" == "$(crawlers_caddy allow "${NOW}")" ]] && ok "output deterministic" || bad "output deterministic"

for when in stale missing; do
    if [[ "${when}" == stale ]]; then write_ranges "${STALE}"; else rm -f "${CRAWLER_RANGES}"; fi
    out="$(crawlers_caddy allow "${NOW}")"
    grep -q 'crawler gptbot:unverified' <<<"${out}" && ok "${when} ranges give unverified" || bad "${when} ranges give unverified"
    grep -q 'respond @cri_\|:verified\|:claimed' <<<"${out}" && bad "${when} ranges give no impostor refusal" || ok "${when} ranges give no impostor refusal"
done

write_ranges "${FRESH}"
out="$(crawlers_caddy no-training "${NOW}")"
for id in gptbot ccbot claudebot; do
    grep -q "respond @crx_${id} 403" <<<"${out}" && ok "no-training blocks ${id}" || bad "no-training blocks ${id}"
done
for id in googlebot oai-searchbot; do
    grep -q "respond @crx_${id} 403" <<<"${out}" && bad "no-training allows ${id}" || ok "no-training allows ${id}"
done
out="$(crawlers_caddy no-ai "${NOW}")"
for id in gptbot oai-searchbot chatgpt-user claude-user; do
    grep -q "respond @crx_${id} 403" <<<"${out}" && ok "no-ai blocks ${id}" || bad "no-ai blocks ${id}"
done
grep -q "respond @crx_googlebot 403" <<<"${out}" && bad "no-ai allows googlebot" || ok "no-ai allows googlebot"

# every respond matcher must carry "not path /robots.txt"
robots_safe=1
for pol in allow no-training no-ai; do
    out="$(crawlers_caddy "${pol}" "${NOW}")"
    while read -r m; do
        awk -v m="${m}" '$1 == m && $2 == "{" {f = 1; next} f && /not path \/robots.txt/ {ok = 1} f && /^\t}/ {exit} END {exit !ok}' <<<"${out}" || robots_safe=0
    done < <(grep -o 'respond @[a-z0-9_-]*' <<<"${out}" | cut -d' ' -f2)
done
((robots_safe)) && ok "robots.txt is never refused" || bad "robots.txt is never refused"

echo "robots.txt"
[[ -z "$(crawlers_robots allow)" ]] && ok "allow gives no robots block" || bad "allow gives no robots block"
out="$(crawlers_robots no-training)"
head -n1 <<<"${out}" | grep -qx '# Managed by webhost: crawler policy no-training' && ok "robots header" || bad "robots header"
for t in GPTBot CCBot Google-Extended Applebot-Extended ClaudeBot; do
    grep -qx "User-agent: ${t}" <<<"${out}" && ok "no-training lists ${t}" || bad "no-training lists ${t}"
done
grep -qx 'User-agent: OAI-SearchBot\|User-agent: Googlebot' <<<"${out}" && bad "no-training spares answers and search" || ok "no-training spares answers and search"
crawlers_robots no-training >"${WORK}/robots.txt"
[[ "$(tail -n2 "${WORK}/robots.txt" | head -n1)" == "Disallow: /" && -z "$(tail -n1 "${WORK}/robots.txt")" ]] && ok "robots block ends Disallow and blank line" || bad "robots block ends Disallow and blank line"
out="$(crawlers_robots no-ai)"
grep -qx 'User-agent: OAI-SearchBot' <<<"${out}" && grep -qx 'User-agent: Google-Extended' <<<"${out}" && ok "no-ai lists answers and Google-Extended" || bad "no-ai lists answers and Google-Extended"

echo "refresh"
mkdir "${WORK}/srv"
printf '{"prefixes":[{"ipv4Prefix":"10.0.0.0/8"},{"ipv6Prefix":"2001:db8::/32"},{"ipv4Prefix":"999.1.1.1/24"},{"ipv4Prefix":"1.2.3.4/33"},{"ipv6Prefix":"zz::/12"},{"ipv4Prefix":"192.168.0.0/16"}]}' >"${WORK}/srv/a.json"
printf '{"prefixes":[]}' >"${WORK}/srv/empty.json"
(cd "${WORK}/srv" && exec python3 -I -m http.server 18765 --bind 127.0.0.1 >/dev/null 2>&1) &
SRV=$!
for _ in $(seq 20); do curl -fs -o /dev/null http://127.0.0.1:18765/a.json && break; sleep 0.2; done
jq -n '{crawlers: [
    {id: "alpha", name: "Alpha", operator: "T", category: "search", ua: "Alpha", ranges: "http://127.0.0.1:18765/a.json"},
    {id: "beta", name: "Beta", operator: "T", category: "search", ua: "Beta", ranges: "http://127.0.0.1:18765/missing.json"},
    {id: "gamma", name: "Gamma", operator: "T", category: "search", ua: "Gamma", ranges: "http://127.0.0.1:18765/empty.json"},
    {id: "delta", name: "Delta", operator: "T", category: "search", ua: "Delta", ranges: null}]}' >"${WORK}/c.json"
CRAWLERS_JSON="${WORK}/c.json"
echo '{"fetched": {"beta": 5}, "ranges": {"beta": ["8.8.8.0/24"], "gamma": ["9.9.9.0/24"]}}' >"${CRAWLER_RANGES}"
out="$(crawlers_refresh)"; rc=$?
((rc == 0)) && ok "refresh returns 0" || bad "refresh returns 0"
grep -qx 'alpha: 3 ranges' <<<"${out}" && ok "valid CIDRs kept, invalid dropped" || bad "valid CIDRs kept, invalid dropped (${out})"
grep -qx 'beta: fetch failed, kept 1' <<<"${out}" && ok "failing URL keeps previous list" || bad "failing URL keeps previous list"
grep -qx 'gamma: fetch failed, kept 1' <<<"${out}" && ok "empty list rejected" || bad "empty list rejected"
check "alpha ranges stored" jq -e '.ranges.alpha == ["10.0.0.0/8","192.168.0.0/16","2001:db8::/32"] and .fetched.alpha > 1000000000' "${CRAWLER_RANGES}"
check "failed fetch keeps stamp and list" jq -e '.fetched.beta == 5 and .ranges.beta == ["8.8.8.0/24"]' "${CRAWLER_RANGES}"
[[ "$(stat -c %a "${CRAWLER_RANGES}")" == 644 ]] && ok "file mode 0644" || bad "file mode 0644"
[[ -z "$(find "${WORK}" -maxdepth 1 -name 'ranges.json.*')" ]] && ok "no temp file left" || bad "no temp file left"
kill "${SRV}" 2>/dev/null; SRV=""
CRAWLERS_JSON="${ROOT}/website/crawlers.json"

echo "stats"
cat >"${WORK}/log.jsonl" <<'LOG'
{"ts":1795474003.37,"request":{"uri":"/","method":"GET"},"status":200,"crawler":"gptbot:verified"}
{"ts":1795474010.5,"request":{"uri":"/about","method":"GET"},"status":200,"crawler":"gptbot:verified"}
{"ts":1795474020.9,"request":{"uri":"/about","method":"GET"},"status":200,"crawler":"gptbot:verified"}
{"ts":1795474030,"request":{"uri":"/robots.txt","method":"GET"},"status":200,"crawler":"gptbot:verified"}
{"ts":1795474040,"request":{"uri":"/x","method":"GET"},"status":403,"crawler":"gptbot:claimed"}
{"ts":1795474050,"request":{"uri":"/","method":"GET"},"status":403,"crawler":"ccbot:unverified"}
{"ts":1795474060,"request":{"uri":"/","method":"GET"},"status":200}
not json at all
{"ts":1795474070,"request":{"uri":"/","method":"GET"},"status":200,"crawler":"ccbot:unverified"}
LOG
st="$(jq -n -R -c "$(crawlers_stats_program)" <"${WORK}/log.jsonl" 2>&1)"
check "window_days is 7" jq -e '.window_days == 7' <<<"${st}"
check "grouped by id and state, sorted by requests" jq -e '[.crawlers[] | "\(.id):\(.state)"] == ["gptbot:verified","ccbot:unverified","gptbot:claimed"]' <<<"${st}"
check "verified counts" jq -e '.crawlers[0] | .requests == 4 and .refused == 0 and .robots == true and .last == 1795474030' <<<"${st}"
check "pages top by count, robots.txt excluded" jq -e '.crawlers[0].pages == [{"path":"/about","n":2},{"path":"/","n":1}]' <<<"${st}"
check "refused counts 403" jq -e '(.crawlers[] | select(.id == "ccbot")) | .requests == 2 and .refused == 1 and .robots == false' <<<"${st}"

echo "caddy validate"
if command -v caddy >/dev/null 2>&1; then
    write_ranges "${FRESH}"
    { printf ':8099 {\n'; crawlers_caddy no-ai "${NOW}"; printf '\trespond "ok"\n}\n'; } >"${WORK}/Caddyfile"
    check "caddy validate accepts the snippet" caddy validate --config "${WORK}/Caddyfile" --adapter caddyfile
else
    echo "  SKIP: caddy not on PATH, snippet not validated"
fi

echo "crawlers: ${PASS} passed, ${FAIL} failed"
((FAIL == 0))
