#!/usr/bin/env bash
# TAPPaaS Module: mailserver — set one of the module's own fields (INSTALL.md)
#
# module-manager modify takes the platform's fields only. This writes a field of
# fields.json into the installed config and keeps the file's owner and mode.
# Apply it with: module-manager update <vmname>
#
#   ./set-field.sh <field> <value> [vmname]    e.g. webmailLogin false, mailDomain example.org,
#                                              clientZones '["home"]'
#   ./set-field.sh <field> --unset [vmname]    back to the default

set -euo pipefail

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${3:-mailserver}" >/dev/null

FIELD="${1:-}"; VALUE="${2:-}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -n "${FIELD}" && -n "${VALUE}" ]] || die "usage: $0 <field> <value>|--unset [vmname]"
jq -e --arg f "${FIELD}" '(.fields // .) | has($f)' "${HERE}/fields.json" >/dev/null \
    || die "${FIELD} is not a field of this module: $(jq -r '(.fields // .) | keys | join(", ")' "${HERE}/fields.json")"
CFG="${CONFIG_DIR:-/home/tappaas/config}/$(get_config_value 'vmname' "${3:-mailserver}").json"
[[ -f "${CFG}" ]] || die "${CFG} does not exist: install the module first"

# A value that is not JSON (example.org, cloudflare) is taken as text.
jq . >/dev/null 2>&1 <<<"${VALUE}" || VALUE="$(jq -Rn --arg v "${VALUE}" '$v')"
tmp="$(mktemp "${CFG}.XXXXXX")"
trap 'rm -f "${tmp}"' EXIT
if [[ "${2}" == --unset ]]; then jq --arg f "${FIELD}" 'del(.[$f])' "${CFG}" > "${tmp}"
else jq --arg f "${FIELD}" --argjson v "${VALUE}" '.[$f] = $v' "${CFG}" > "${tmp}"; fi
cat "${tmp}" > "${CFG}"
info "${FIELD}: $(jq -c --arg f "${FIELD}" 'if has($f) then .[$f] else "default" end' "${CFG}"). Apply with: module-manager update $(basename "${CFG}" .json)"
