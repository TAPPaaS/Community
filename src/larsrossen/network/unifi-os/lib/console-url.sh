# shellcheck shell=bash
#
# console-url.sh — which URL the module advertises for the UniFi OS console.
#
# The friendly name (https://<proxy domain>) only when Caddy routes it to this
# VM; otherwise the VM's own address on 11443. A name that resolves is no
# evidence of a route: under a wildcard DNS record every name resolves.
#
#   uos_route_exists <domain> <vmname> <port>
#       0 when Caddy has the domain, enabled, with an enabled handler to
#       <vmname>.<anything>:<port>. Reads `caddy-manager list --json`, or the
#       file UOS_CADDY_LIST_JSON names (the offline tests).
#   uos_console_url <domain> <vmname> <port> <direct url>
#       prints https://<domain> when the route exists, else <direct url>.

uos_route_exists() {
    local domain="${1,,}" vmname="$2" port="$3" list
    [[ -n "${domain}" && -n "${vmname}" ]] || return 1
    if [[ -n "${UOS_CADDY_LIST_JSON:-}" ]]; then
        list="$(cat "${UOS_CADDY_LIST_JSON}" 2>/dev/null)" || return 1
    else
        command -v caddy-manager >/dev/null 2>&1 || return 1
        list="$(caddy-manager --no-ssl-verify list --json 2>/dev/null)" || return 1
    fi
    jq -e --arg d "${domain}" --arg v "${vmname}." --arg p "${port}" '
        [(.domains // [])[] | select(.enabled == true and ((.domain // "") | ascii_downcase) == $d) | .uuid] as $ids
        | any((.handlers // [])[]; .enabled == true and (.domain_uuid as $u | $ids | index($u))
              and ((.upstream_domain // "") | startswith($v)) and ((.upstream_port // "") | tostring) == $p)
    ' <<<"${list}" >/dev/null 2>&1
}

uos_console_url() {
    local domain="$1" vmname="$2" port="$3" direct="$4"
    if uos_route_exists "${domain}" "${vmname}" "${port}"; then
        printf 'https://%s\n' "${domain}"
    else
        printf '%s\n' "${direct}"
    fi
}
