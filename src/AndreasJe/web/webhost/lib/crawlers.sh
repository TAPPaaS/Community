#!/usr/bin/env bash
# lib/crawlers.sh — crawler visibility and control (SPEC D27): the pinned list
# website/crawlers.json, the operators' published IP ranges, and the per-policy
# Caddy rules and robots.txt block. Sourced; needs jq and curl.

CRAWLERS_JSON="${CRAWLERS_JSON:-${WEBHOST_ROOT:-.}/website/crawlers.json}"
CRAWLER_RANGES="${CRAWLER_RANGES:-${WEBHOST_CONFIG_DIR:-/home/tappaas/config}/webhost-crawler-ranges.json}"

# crawlers_policy_blocks <policy> — prints the blocked categories, one per line.
crawlers_policy_blocks() {
    case "${1:-}" in
        allow) ;;
        no-training) echo "ai-training" ;;
        no-ai) printf '%s\n' "ai-training" "ai-answers" ;;
        *) return 1 ;;
    esac
}

# _crawlers_state — the ranges file as compact JSON; an empty state when missing or broken.
_crawlers_state() {
    jq -c 'if type == "object" then {fetched: (.fetched // {}), ranges: (.ranges // {})} else error("shape") end' \
        "${CRAWLER_RANGES}" 2>/dev/null || echo '{"fetched":{},"ranges":{}}'
}

# crawlers_refresh — fetches every published range list; a failure keeps the old list. Always 0.
crawlers_refresh() {
    local state id url body list n now tmp
    state="$(_crawlers_state)"
    now="$(date +%s)"
    while IFS=$'\t' read -r id url; do
        if body="$(curl -fsSL --max-time 30 -A 'tappaas-webhost' -- "${url}" 2>/dev/null)" \
            && list="$(jq -c "$(_crawlers_cidr_program)" <<<"${body}" 2>/dev/null)" \
            && n="$(jq 'length' <<<"${list}")" && ((n >= 1 && n <= 5000)); then
            state="$(jq -c --arg id "${id}" --argjson l "${list}" --argjson t "${now}" \
                '.ranges[$id] = $l | .fetched[$id] = $t' <<<"${state}")"
            echo "${id}: ${n} ranges"
        else
            n="$(jq --arg id "${id}" '(.ranges[$id] // []) | length' <<<"${state}")"
            echo "${id}: fetch failed, kept ${n}"
        fi
    done < <(jq -r '.crawlers[] | select(.ranges != null) | [.id, .ranges] | @tsv' "${CRAWLERS_JSON}")
    mkdir -p -- "$(dirname -- "${CRAWLER_RANGES}")"
    tmp="$(mktemp "${CRAWLER_RANGES}.XXXXXX")" || return 0
    if jq . <<<"${state}" >"${tmp}" && chmod 0644 "${tmp}" && mv -f -- "${tmp}" "${CRAWLER_RANGES}"; then :; else rm -f -- "${tmp}"; fi
    return 0
}

# _crawlers_cidr_program — jq: published prefixes to a sorted list of valid CIDRs.
_crawlers_cidr_program() {
    cat <<'JQ'
def v4: test("^([0-9]{1,3}\\.){3}[0-9]{1,3}/[0-9]{1,2}$")
    and (split("/") as [$a, $p] | ($p | tonumber) <= 32 and all($a | split(".")[]; tonumber <= 255));
def v6: test("^[0-9a-fA-F:]+/[0-9]{1,3}$")
    and (split("/") as [$a, $p] | ($p | tonumber) <= 128
        and ($a | test(":::") | not) and (($a | split(":") | length) | . >= 3 and . <= 9)
        and all($a | split(":")[]; length <= 4)
        and (($a | test("::")) or (($a | split(":") | length) == 8)));
[.prefixes[]? | (.ipv4Prefix // .ipv6Prefix // empty) | select(type == "string" and (v4 or v6))] | unique
JQ
}

# crawlers_caddy <policy> [now-epoch] — site-block lines: crawler matchers, log tags, refusals.
crawlers_caddy() {
    local blocked state
    blocked="$(crawlers_policy_blocks "${1:-}" | jq -R . | jq -s -c .)" || return 1
    state="$(_crawlers_state)"
    jq -r --argjson blocked "${blocked}" --argjson rg "${state}" --argjson now "${2:-$(date +%s)}" '
        .crawlers[] | select(.robotsOnly != true) | . as $c
        | "(?i)\(.ua)" as $re
        | ($rg.ranges[.id] // []) as $cidrs
        | ((($rg.fetched[.id] // 0) | tonumber? // 0) as $f
            | ($cidrs | length) > 0 and ($now - $f) < 604800) as $fresh
        | (($blocked | index($c.category)) != null) as $blk
        | "\t@cr_\(.id) header_regexp User-Agent \($re)",
          (if $fresh then
              "\t@crv_\(.id) {", "\t\theader_regexp User-Agent \($re)", "\t\tclient_ip \($cidrs | join(" "))", "\t}",
              "\t@crc_\(.id) {", "\t\theader_regexp User-Agent \($re)", "\t\tnot client_ip \($cidrs | join(" "))", "\t}",
              "\t@cri_\(.id) {", "\t\theader_regexp User-Agent \($re)", "\t\tnot client_ip \($cidrs | join(" "))", "\t\tnot path /robots.txt", "\t}",
              "\tlog_append @crv_\(.id) crawler \(.id):verified",
              "\tlog_append @crc_\(.id) crawler \(.id):claimed",
              "\trespond @cri_\(.id) 403"
          else
              "\tlog_append @cr_\(.id) crawler \(.id):unverified"
          end),
          (if $blk then
              "\t@crx_\(.id) {", "\t\theader_regexp User-Agent \($re)", "\t\tnot path /robots.txt", "\t}",
              "\trespond @crx_\(.id) 403"
          else empty end)
    ' "${CRAWLERS_JSON}"
}

# crawlers_robots <policy> — robots.txt block disallowing every blocked crawler; empty for allow.
crawlers_robots() {
    local blocked
    blocked="$(crawlers_policy_blocks "${1:-}" | jq -R . | jq -s -c .)" || return 1
    [[ "${blocked}" == "[]" ]] && return 0
    echo "# Managed by webhost: crawler policy $1"
    jq -r --argjson blocked "${blocked}" '
        .crawlers[] | select(.category as $k | $blocked | index($k)) | "User-agent: \(.robots // .ua)"
    ' "${CRAWLERS_JSON}"
    printf 'Disallow: /\n\n'
}

# crawlers_catalog — compact JSON {id: {name, operator, category, verifiable}} for the portal.
crawlers_catalog() {
    jq -c '[.crawlers[] | {key: .id, value: {name, operator, category, verifiable: (.ranges != null)}}] | from_entries' "${CRAWLERS_JSON}"
}

# crawlers_stats_program — jq program, streaming: journalctl -u caddy -o cat --since -7d | jq -n -R -c "$(crawlers_stats_program)"
crawlers_stats_program() {
    cat <<'JQ'
reduce (inputs | fromjson? | select(type == "object" and (.crawler | type) == "string")) as $l ({};
    ($l.crawler) as $k
    | ($l.request.uri // "") as $uri
    | ($uri | split("?")[0] == "/robots.txt") as $rb
    | .[$k].requests += 1
    | .[$k].refused += (if $l.status == 403 then 1 else 0 end)
    | .[$k].robots = ((.[$k].robots // false) or $rb)
    | .[$k].last = ([.[$k].last // 0, ($l.ts // 0)] | max)
    | if $rb then . else .[$k].pages[$uri] += 1 end)
| {window_days: 7, crawlers: ([to_entries[] | .key as $k | .value as $v
    | ($k | capture("^(?<id>.*):(?<state>[^:]*)$")) as $c
    | {id: $c.id, state: $c.state, requests: $v.requests, refused: $v.refused, robots: $v.robots,
       last: ($v.last | floor),
       pages: [($v.pages // {}) | to_entries | sort_by([-.value, .key])[:5][] | {path: .key, n: .value}]}]
    | sort_by([-.requests, .id, .state]))}
JQ
}
