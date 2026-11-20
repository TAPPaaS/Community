#!/usr/bin/env bash
# Deletes exactly the objects setup.sh recorded in <state-file>, newest first.
# Usage: teardown.sh <state-file>
set -uo pipefail

STATE="${1:?usage: teardown.sh <state-file>}"
C="${HOME}/.authentik-credentials.txt"
U="$(grep '^url=' "$C" | cut -d= -f2-)"
T="$(grep '^token=' "$C" | cut -d= -f2-)"

rc=0
while read -r path; do
    [[ "${path}" =~ ^/[a-z_/]+/[A-Za-z0-9_-]+/$ ]] || { echo "skip malformed: ${path}" >&2; rc=1; continue; }
    code="$(curl -sS -o /dev/null -w '%{http_code}' -X DELETE -H "Authorization: Bearer ${T}" "${U}/api/v3${path}")"
    case "${code}" in
        204) echo "deleted ${path}" ;;
        404) echo "gone    ${path}" ;;
        *)   echo "FAILED  ${path} (${code})" >&2; rc=1 ;;
    esac
done < <(tac "${STATE}")
[[ ${rc} -eq 0 ]] && : > "${STATE}"
exit ${rc}
