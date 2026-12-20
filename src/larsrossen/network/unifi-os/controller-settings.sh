#!/usr/bin/env bash
#
# controller-settings.sh — the UniFi OS controller settings TAPPaaS keeps.
#
#   mgmt.auto_upgrade = false   Devices take new firmware only when an operator
#                               says so. Left on, the controller upgrades and
#                               reboots switches on its own schedule, and a
#                               cluster whose links run through them loses quorum.
#
# Each run reads the controller's settings and writes only what differs, then
# reads them back. It logs in as the local admin in the credentials file
# (setup-credentials.sh): before the owner setup there is nobody to log in as,
# so it says so and changes nothing. update.sh runs it on every update and
# setup-credentials.sh as soon as the login is stored; test.sh runs --check.
#
# Usage: controller-settings.sh [--check]
#   --check   report only: exit 1 when a setting differs
# Exit: 0 as wanted (or set now, or no credentials yet); 1 differs or could not be set.
#
# UOS_CRED names the credentials file; UOS_PLUGIN the controller logic
# (controller/unifi-controller/unifi.sh), which the offline tests replace.

set -uo pipefail
if [[ -f /home/tappaas/bin/common-install-routines.sh ]]; then
    # shellcheck source=/dev/null
    . /home/tappaas/bin/common-install-routines.sh
fi
command -v info >/dev/null 2>&1 || info() { echo "$*"; }
command -v error >/dev/null 2>&1 || error() { echo "[Error] $*" >&2; }
command -v debug >/dev/null 2>&1 || debug() { :; }

HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
CHECK=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) CHECK=1; shift ;;
        -h|--help) sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) error "controller-settings.sh: unknown argument: $1"; exit 1 ;;
    esac
done

export UNIFI_CRED="${UOS_CRED:-/home/tappaas/.unifi-os-credentials.txt}"
# shellcheck source-path=SCRIPTDIR source=controller/unifi-controller/unifi.sh
. "${UOS_PLUGIN:-${HERE}/controller/unifi-controller/unifi.sh}"

cred() { awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "${UNIFI_CRED}" 2>/dev/null; }
if [[ -z "$(cred url)" || -z "$(cred username)" || -z "$(cred password)" ]]; then
    info "  controller settings: no local admin yet — they are set when setup-credentials.sh stores one"
    exit 0
fi

# The settings TAPPaaS keeps: {"<setting key>": {<field>: <value>, ...}}.
WANT='{"mgmt": {"auto_upgrade": false}}'

_unifi_login || { error "  controller settings: cannot log in to the controller"; exit 1; }
settings() { _unifi_get /rest/setting; }
current="$(settings)"
[[ -n "${current}" ]] || { error "  controller settings: the controller did not return its settings"; exit 1; }

# The fields of one setting that differ from what is wanted, one per line.
differs() {
    jq -r --arg k "$1" --argjson w "$2" '
        ([(.data // [])[] | select(.key == $k)][0] // {}) as $o
        | $w | to_entries[] as $e | select($o[$e.key] != $e.value)
        | "\($k).\($e.key) is \(if ($o | has($e.key)) then ($o[$e.key] | tojson) else "unset" end), wanted \($e.value | tojson)"' <<<"$3"
}

rc=0
while IFS= read -r key; do
    want="$(jq -c --arg k "${key}" '.[$k]' <<<"${WANT}")"
    diff="$(differs "${key}" "${want}" "${current}")"
    if [[ -z "${diff}" ]]; then
        debug "  ${GN:-}✓${CL:-} controller ${key}: as wanted"
        continue
    fi
    if [[ "${CHECK}" -eq 1 ]]; then
        while IFS= read -r d; do error "  controller setting ${d}"; done <<<"${diff}"
        rc=1; continue
    fi
    id="$(jq -r --arg k "${key}" '[(.data // [])[] | select(.key == $k)][0]._id // empty' <<<"${current}")"
    if [[ -z "${id}" ]]; then
        error "  controller settings: the controller has no '${key}' setting to change"
        rc=1; continue
    fi
    body="$(jq -c --arg k "${key}" --arg id "${id}" '. + {key: $k, _id: $id}' <<<"${want}")"
    out="$(_unifi_send PUT "/rest/setting/${key}/${id}" "${body}")"
    if [[ "$(jq -r '.meta.rc // empty' <<<"${out}" 2>/dev/null)" != "ok" ]]; then
        error "  controller settings: the controller refused ${key}: $(jq -r '.meta.msg // empty' <<<"${out}" 2>/dev/null || head -c 80 <<<"${out}")"
        rc=1; continue
    fi
    after="$(differs "${key}" "${want}" "$(settings)")"
    if [[ -n "${after}" ]]; then
        while IFS= read -r d; do error "  controller setting ${d} after it was set"; done <<<"${after}"
        rc=1; continue
    fi
    info "  ${GN:-}✓${CL:-} controller setting ${key}: $(jq -r 'to_entries | map("\(.key) = \(.value | tojson)") | join(", ")' <<<"${want}") (was: ${diff//$'\n'/; })"
done < <(jq -r 'keys[]' <<<"${WANT}")
exit "${rc}"
