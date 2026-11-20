#!/usr/bin/env bash
# Proof P3 (SPEC section 16, B0): creates mail-p3-* objects in Authentik — a bind flow
# whose password stage accepts app passwords only, an LDAP provider/application/outpost,
# a test user with an account password and an app password.
# Every created object's API path is appended to <state-file>; teardown.sh deletes
# exactly those (Authentik ignores unknown list filters, so never delete by name).
# Usage: setup.sh <state-file> <secrets-file>
set -euo pipefail

STATE="${1:?usage: setup.sh <state-file> <secrets-file>}"
OUT="${2:?usage: setup.sh <state-file> <secrets-file>}"
C="${HOME}/.authentik-credentials.txt"
U="$(grep '^url=' "$C" | cut -d= -f2-)"
T="$(grep '^token=' "$C" | cut -d= -f2-)"
api() { local m="$1" p="$2"; shift 2; curl -fsS -X "$m" -H "Authorization: Bearer ${T}" -H 'Content-Type: application/json' "${U}/api/v3${p}" "$@"; }
# create <collection-path> <json> [key]: POST, record "<path><key>/" in STATE, print the key
create() {
    local key; key="$(api POST "$1" -d "$2" | jq -r ".${3:-pk}")"
    [[ -n "${key}" && "${key}" != null ]] || { echo "create $1 returned no ${3:-pk}" >&2; exit 1; }
    echo "$1${key}/" >> "${STATE}"
    echo "${key}"
}

umask 077
: > "${OUT}"
[[ -s "${STATE}" ]] && { echo "${STATE} not empty — run teardown.sh first" >&2; exit 1; }

ident="$(create /stages/identification/ '{"name":"mail-p3-identification","user_fields":["username","email"]}')"
pass="$(create /stages/password/ '{"name":"mail-p3-password","backends":["authentik.core.auth.TokenBackend"],"failed_attempts_before_cancel":5}')"
login="$(create /stages/user_login/ '{"name":"mail-p3-login"}')"
flow="$(create /flows/instances/ '{"name":"mail-p3-bind","slug":"mail-p3-bind","title":"mail-p3-bind","designation":"authentication"}' slug)"
flow_pk="$(api GET "/flows/instances/${flow}/" | jq -r .pk)"
o=10; for s in "$ident" "$pass" "$login"; do
    create /flows/bindings/ "{\"target\":\"${flow_pk}\",\"stage\":\"${s}\",\"order\":${o}}" >/dev/null; o=$((o+10))
done

inval="$(api GET '/flows/instances/default-provider-invalidation-flow/' | jq -r .pk)"
prov="$(create /providers/ldap/ "{\"name\":\"mail-p3\",\"authorization_flow\":\"${flow_pk}\",\"invalidation_flow\":\"${inval}\",\"base_dn\":\"dc=mailp3,dc=example,dc=org\",\"bind_mode\":\"direct\",\"search_mode\":\"cached\"}")"
create /core/applications/ "{\"name\":\"mail-p3\",\"slug\":\"mail-p3\",\"provider\":${prov}}" slug >/dev/null
outpost="$(create /outposts/instances/ "{\"name\":\"mail-p3\",\"type\":\"ldap\",\"providers\":[${prov}],\"config\":{\"authentik_host\":\"${U}\"}}")"

user="$(create /core/users/ '{"username":"mail-p3-user","name":"Mail P3","email":"mail-p3-user@example.org"}')"
acct_pw="$(head -c 24 /dev/urandom | base64)"
api POST "/core/users/${user}/set_password/" -d "{\"password\":\"${acct_pw}\"}" >/dev/null
expires="$(date -u -d '+1 day' +%Y-%m-%dT%H:%M:%SZ)"
create /core/tokens/ "{\"identifier\":\"mail-p3-app\",\"intent\":\"app_password\",\"user\":${user},\"expiring\":true,\"expires\":\"${expires}\"}" identifier >/dev/null
app_pw="$(api GET /core/tokens/mail-p3-app/view_key/ | jq -r .key)"
otok="$(api GET "/core/tokens/ak-outpost-${outpost}-api/view_key/" | jq -r .key)"

{
    echo "AUTHENTIK_HOST=${U}"
    echo "AUTHENTIK_TOKEN=${otok}"
    echo "ACCT_PW=${acct_pw}"
    echo "APP_PW=${app_pw}"
} >> "${OUT}"
echo "created $(wc -l < "${STATE}") objects; outpost ${outpost}, user ${user}"
