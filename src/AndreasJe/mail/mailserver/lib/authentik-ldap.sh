#!/usr/bin/env bash
# TAPPaaS Module: mailserver — Authentik objects for mail login (SPEC.md, Identity and login)
#
# Ensures, idempotently, on the site's Authentik, named after the instance <inst>
# (mailserver, or mailserver-<environment>) so every environment has its own:
#   group mail-users[-<environment>]; bind flow <inst>-bind whose password stage
#   accepts app passwords only; LDAP provider + application <inst> (direct bind,
#   cached search) usable by the group and the service account; service account
#   <inst>-bind with a non-expiring app password and a role that may search the
#   directory; LDAP outpost <inst>.
# Never deletes. Objects are found by exact name, filtered in jq: Authentik
# ignores unknown list filters, and caches the application list per user.
#
# Sourced by update.sh and test.sh. ak_ldap_names <inst> sets the names;
# ak_ldap_ensure <inst> <identity-url> <secrets-dir> writes
#   <secrets-dir>/mailserver-ldap.env      AUTHENTIK_HOST, AUTHENTIK_TOKEN (outpost)
#   <secrets-dir>/mailserver-ldap-bind.pw  the service account's app password
# for update.sh to install on the VM. Prints the LDAP base DN.

AK_LDAP_BASE_DN="dc=mail,dc=tappaas"

# ak_ldap_names <inst>: AK_LDAP_INST, AK_LDAP_GROUP, AK_LDAP_SVC (as mailserver.nix derives them)
ak_ldap_names() {
    AK_LDAP_INST="${1:?usage: ak_ldap_names <instance>}"
    local suffix="-${AK_LDAP_INST}"
    [[ "${AK_LDAP_INST}" == mailserver* ]] && suffix="${AK_LDAP_INST#mailserver}"
    AK_LDAP_GROUP="mail-users${suffix}"
    AK_LDAP_SVC="${AK_LDAP_INST}-bind"
}

_ak_init() {
    local c="${HOME}/.authentik-credentials.txt"
    [[ -f "${c}" ]] || { error "no ${c}"; return 1; }
    AK_URL="$(grep '^url=' "${c}" | cut -d= -f2-)"
    AK_TOK="$(grep '^token=' "${c}" | cut -d= -f2-)"
}
_ak() { local m="$1" p="$2"; shift 2; curl -fsS -X "${m}" -H "Authorization: Bearer ${AK_TOK}" -H 'Content-Type: application/json' "${AK_URL}/api/v3${p}" "$@"; }
# _ak_find <list-path> <field> <value> [key]: key (default pk) of the one object whose field equals value
_ak_find() { _ak GET "$1" | jq -r --arg f "$2" --arg v "$3" --arg k "${4:-pk}" '[.results[] | select(.[$f] == $v)][0][$k] // empty'; }
# _ak_ensure <collection> <field> <value> <create-json> [key]
_ak_ensure() {
    local key; key="$(_ak_find "$1?page_size=500" "$2" "$3" "${5:-pk}")"
    [[ -n "${key}" ]] || key="$(_ak POST "$1" -d "$4" | jq -r ".${5:-pk}")"
    [[ -n "${key}" && "${key}" != null ]] || { error "could not ensure $1 $2=$3"; return 1; }
    echo "${key}"
}

ak_ldap_ensure() {
    local identity_url="$2" out="$3" i
    ak_ldap_names "$1"; i="${AK_LDAP_INST}"
    _ak_init || return 1

    local group ident pass login flow inval prov app svc role outpost
    group="$(_ak_ensure /core/groups/ name "${AK_LDAP_GROUP}" "{\"name\":\"${AK_LDAP_GROUP}\"}")" || return 1

    ident="$(_ak_ensure /stages/identification/ name "${i}-identification" \
        "{\"name\":\"${i}-identification\",\"user_fields\":[\"username\",\"email\"]}")" || return 1
    pass="$(_ak_ensure /stages/password/ name "${i}-password" \
        "{\"name\":\"${i}-password\",\"backends\":[\"authentik.core.auth.TokenBackend\"],\"failed_attempts_before_cancel\":5}")" || return 1
    login="$(_ak_ensure /stages/user_login/ name "${i}-login" "{\"name\":\"${i}-login\"}")" || return 1
    flow="$(_ak_ensure /flows/instances/ slug "${i}-bind" \
        "{\"name\":\"${i}-bind\",\"slug\":\"${i}-bind\",\"title\":\"Mail login\",\"designation\":\"authentication\"}")" || return 1
    local bound; bound="$(_ak GET "/flows/bindings/?target=${flow}&page_size=100" | jq -c --arg t "${flow}" '[.results[] | select(.target == $t) | .stage]')"
    local o=10 s
    for s in "${ident}" "${pass}" "${login}"; do
        jq -e --arg s "${s}" 'index($s) != null' <<<"${bound}" >/dev/null \
            || _ak POST /flows/bindings/ -d "{\"target\":\"${flow}\",\"stage\":\"${s}\",\"order\":${o}}" >/dev/null
        o=$((o + 10))
    done

    inval="$(_ak GET /flows/instances/default-provider-invalidation-flow/ | jq -r .pk)"
    prov="$(_ak_ensure /providers/ldap/ name "${i}" \
        "{\"name\":\"${i}\",\"authorization_flow\":\"${flow}\",\"invalidation_flow\":\"${inval}\",\"base_dn\":\"${AK_LDAP_BASE_DN}\",\"bind_mode\":\"direct\",\"search_mode\":\"cached\"}")" || return 1
    app="$(_ak GET '/core/applications/?superuser_full_list=true&page_size=500' | jq -r --arg s "${i}" '[.results[] | select(.slug == $s)][0].pk // empty')"
    [[ -n "${app}" ]] || app="$(_ak POST /core/applications/ -d "{\"name\":\"Mail (${i})\",\"slug\":\"${i}\",\"provider\":${prov},\"meta_launch_url\":\"blank://blank\"}" | jq -r .pk)"

    # Service account: its app password is shown only when created, so it is
    # (re)issued when the VM has none — update.sh passes the current one back in.
    svc="$(_ak_find '/core/users/?page_size=500' username "${AK_LDAP_SVC}")"
    local bindpw=""
    if [[ -z "${svc}" ]]; then
        local r; r="$(_ak POST /core/users/service_account/ -d "{\"name\":\"${AK_LDAP_SVC}\",\"create_group\":false,\"expiring\":false}")" || return 1
        svc="$(jq -r .user_pk <<<"${r}")"; bindpw="$(jq -r .token <<<"${r}")"
    fi

    # Who may bind through the provider: mail-users, and the service account.
    local bindings; bindings="$(_ak GET "/policies/bindings/?target=${app}&page_size=100" | jq -c --arg t "${app}" '[.results[] | select(.target == $t)]')"
    jq -e --arg g "${group}" 'any(.[]; .group == $g)' <<<"${bindings}" >/dev/null \
        || _ak POST /policies/bindings/ -d "{\"target\":\"${app}\",\"group\":\"${group}\",\"order\":0}" >/dev/null
    jq -e --argjson u "${svc}" 'any(.[]; .user == $u)' <<<"${bindings}" >/dev/null \
        || _ak POST /policies/bindings/ -d "{\"target\":\"${app}\",\"user\":${svc},\"order\":1}" >/dev/null

    role="$(_ak_ensure /rbac/roles/ name "${i}-ldap-search" "{\"name\":\"${i}-ldap-search\"}")" || return 1
    _ak POST "/rbac/permissions/assigned_by_roles/${role}/assign/" \
        -d "{\"permissions\":[\"authentik_providers_ldap.search_full_directory\"],\"model\":\"authentik_providers_ldap.ldapprovider\",\"object_pk\":\"${prov}\"}" >/dev/null 2>&1 || true
    _ak POST "/rbac/roles/${role}/add_user/" -d "{\"pk\":${svc}}" >/dev/null 2>&1 || true

    outpost="$(_ak_ensure /outposts/instances/ name "${i}" \
        "{\"name\":\"${i}\",\"type\":\"ldap\",\"providers\":[${prov}],\"config\":{\"authentik_host\":\"${identity_url}\"}}")" || return 1

    umask 077
    printf 'AUTHENTIK_HOST=%s\nAUTHENTIK_INSECURE=false\nAUTHENTIK_TOKEN=%s\n' "${identity_url}" \
        "$(_ak GET "/core/tokens/ak-outpost-${outpost}-api/view_key/" | jq -r .key)" > "${out}/mailserver-ldap.env"
    [[ -n "${bindpw}" ]] && printf '%s' "${bindpw}" > "${out}/mailserver-ldap-bind.pw"
    echo "${AK_LDAP_BASE_DN}"
}

# ak_ldap_reissue_bind <inst> <secrets-dir>: a new app password for the service account
# (the old token is replaced). For a VM that lost its copy.
ak_ldap_reissue_bind() {
    ak_ldap_names "$1"
    local out="$2" svc ident="service-account-${AK_LDAP_SVC}-password"
    _ak_init || return 1
    svc="$(_ak_find '/core/users/?page_size=500' username "${AK_LDAP_SVC}")"
    [[ -n "${svc}" ]] || { error "no service account ${AK_LDAP_SVC}"; return 1; }
    # A non-expiring token is not held to Authentik's default_token_duration cap.
    if [[ -z "$(_ak_find '/core/tokens/?page_size=500' identifier "${ident}" identifier)" ]]; then
        _ak POST /core/tokens/ -d "{\"identifier\":\"${ident}\",\"intent\":\"app_password\",\"user\":${svc},\"expiring\":false}" >/dev/null || return 1
    else
        _ak POST "/core/tokens/${ident}/set_key/" -d "{\"key\":\"$(head -c 45 /dev/urandom | base64 | tr -d '/+=' | head -c 60)\"}" >/dev/null || return 1
    fi
    umask 077
    _ak GET "/core/tokens/${ident}/view_key/" | jq -r .key | tr -d '\n' > "${out}/mailserver-ldap-bind.pw"
}
