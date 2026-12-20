#!/usr/bin/env bash
#
# controller-settings.sh — the UniFi OS controller settings TAPPaaS keeps.
#
#   mgmt.auto_upgrade = false   Devices take new firmware only when an operator
#                               says so. Left on, the controller upgrades and
#                               reboots switches on its own schedule, and a
#                               cluster whose links run through them loses quorum.
#   rsyslogd.enabled = true     The devices' syslog goes to this module's VM,
#   rsyslogd.ip = <the VM>      UDP 514, whose relay passes it into the VM's
#   rsyslogd.port = 514         journal and on to the site's logging. Otherwise
#   rsyslogd.this_controller    device events stay on the devices. With
#     = false                   this_controller on (the controller's own log
#                               capture, on by default) the devices ignore ip
#                               and port and send nothing to the VM.
#
# Each run reads the controller's settings and writes only what differs, then
# reads them back. It logs in as the local admin in the credentials file
# (setup-credentials.sh): before the owner setup there is nobody to log in as,
# so it says so and changes nothing. update.sh runs it on every update and
# setup-credentials.sh as soon as the login is stored; test.sh runs --check.
#
# Usage: controller-settings.sh [--check] [--syslog-ip IP] [--instance NAME]
#   --check          report only: exit 1 when a setting differs
#   --syslog-ip IP   where the devices send their syslog: the VM's address
#                    (update.sh and test.sh know it). Without it, the address of
#                    <vmname>.mgmt.internal of --instance (default unifi-os).
# Exit: 0 as wanted (or set now, or no credentials yet); 1 differs or could not be set.
#
# UOS_CRED names the credentials file; UOS_PLUGIN the controller logic
# (controller/unifi-controller/unifi.sh) and UOS_GETENT the name lookup, which
# the offline tests replace.

set -uo pipefail
if [[ -f /home/tappaas/bin/common-install-routines.sh ]]; then
    # shellcheck source=/dev/null
    . /home/tappaas/bin/common-install-routines.sh
fi
# Fallbacks by function name: `command -v info` finds GNU info on NixOS.
declare -F info >/dev/null || info() { echo "$*"; }
declare -F warn >/dev/null || warn() { echo "[Warning] $*" >&2; }
declare -F error >/dev/null || error() { echo "[Error] $*" >&2; }
declare -F debug >/dev/null || debug() { :; }

HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
CHECK=0; SYSLOG_IP=""; INSTANCE="unifi-os"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) CHECK=1; shift ;;
        --syslog-ip) SYSLOG_IP="${2:-}"; shift 2 ;;
        --instance) INSTANCE="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

if [[ -z "${SYSLOG_IP}" ]]; then
    vmname="$(jq -r '.vmname // empty' "${CONFIG_DIR:-/home/tappaas/config}/${INSTANCE}.json" 2>/dev/null)"
    SYSLOG_IP="$("${UOS_GETENT:-getent}" ahostsv4 "${vmname:-${INSTANCE}}.mgmt.internal" 2>/dev/null | awk 'NR == 1 { print $1 }')"
fi

# The settings TAPPaaS keeps: {"<setting key>": {<field>: <value>, ...}}.
WANT='{"mgmt": {"auto_upgrade": false}}'
if [[ "${SYSLOG_IP}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
    WANT="$(jq -c --arg ip "${SYSLOG_IP}" '. + {rsyslogd: {enabled: true, this_controller: false, ip: $ip, port: 514}}' <<<"${WANT}")"
else
    warn "  controller settings: no address for the device syslog (${SYSLOG_IP:-none found}) — device events stay on the devices; pass --syslog-ip"
    [[ "${CHECK}" -eq 0 ]] || SYSLOG_MISSING=1
fi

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
[[ -z "${SYSLOG_MISSING:-}" ]] || rc=1
exit "${rc}"
