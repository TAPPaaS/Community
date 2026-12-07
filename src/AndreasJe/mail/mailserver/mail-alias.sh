#!/usr/bin/env bash
# TAPPaaS Module: mailserver — shared addresses (aliases) as Authentik groups (SPEC.md, Aliases)
#
# With mailAliases on, the Authentik group mail-alias-<name> (mail-<environment>-alias-<name>
# for the instance mailserver-<environment>) is the address <name>@<every domain of the
# server>. Mail to it goes to its members who have a mailbox here; they may send as it.
# This script is a shortcut for Authentik's admin interface (Directory > Groups), where
# the same groups can be made and edited. The mail server sees a change within the LDAP
# outpost's cache time; no module update is needed.
#
# Usage:
#   ./mail-alias.sh list                         [--instance <vmname>]
#   ./mail-alias.sh add <name> <username>...     [--instance <vmname>]   makes the group if needed
#   ./mail-alias.sh remove <name> <username>...  [--instance <vmname>]
#   ./mail-alias.sh delete <name>                [--instance <vmname>]   the address stops existing
#
# Example: ./mail-alias.sh add security lars erik

set -euo pipefail

INSTANCE="mailserver"; ARGS=()
while [[ $# -gt 0 ]]; do
    case "$1" in --instance) INSTANCE="${2:-}"; shift 2 || true ;; *) ARGS+=("$1"); shift ;; esac
done

. "${TAPPAAS_BIN:-/home/tappaas/bin}/common-install-routines.sh" "${INSTANCE}" >/dev/null
# shellcheck source=lib/authentik-ldap.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/authentik-ldap.sh"

usage() { die "usage: $0 list | add <name> <username>... | remove <name> <username>... | delete <name>  [--instance <vmname>]"; }
VERB="${ARGS[0]:-}"; NAME="${ARGS[1]:-}"
[[ -n "${VERB}" ]] || usage

VMNAME="$(get_config_value 'vmname' "${INSTANCE}")"
ak_ldap_names "${VMNAME}"
PREFIX="mail${AK_LDAP_GROUP#mail-users}-alias-"
DOMAINS="$(get_config_value 'mailDomain' 'invalid.example') $(get_config_value 'extraDomains' '[]' | jq -r '.[]?' 2>/dev/null | tr '\n' ' ')"
[[ "$(get_config_value 'mailAliases' 'false')" == "true" ]] \
    || warn "mailAliases is not on for ${VMNAME}: these groups take effect once it is (./set-field.sh mailAliases true, then module-manager update ${VMNAME})"

_ak_init || die "cannot reach Authentik"

# Groups by exact name, with their members' usernames.
groups_json() { _ak GET "/core/groups/?search=$(jq -rn --arg s "${PREFIX}" '$s|@uri')&include_users=true&page_size=500"; }
group_pk() { groups_json | jq -r --arg n "$1" '[.results[] | select(.name == $n)][0].pk // empty'; }
user_pk() { _ak GET "/core/users/?username=$(jq -rn --arg s "$1" '$s|@uri')&page_size=50" | jq -r --arg u "$1" '[.results[] | select(.username == $u)][0].pk // empty'; }
mail_users() { _ak GET "/core/groups/?search=$(jq -rn --arg s "${AK_LDAP_GROUP}" '$s|@uri')&include_users=true&page_size=50" \
    | jq -r --arg n "${AK_LDAP_GROUP}" '.results[] | select(.name == $n) | .users_obj[]?.username'; }

check_name() {
    [[ "${NAME}" =~ ^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$ ]] || die "'${NAME}' is not an alias name: lower-case letters, digits, '.', '_' and '-', e.g. security"
    case "${NAME}" in postmaster|abuse) die "${NAME}@ goes to postmasterTarget; set that field instead" ;; esac
    if mail_users | grep -qx -- "${NAME}"; then die "${NAME} is a mailbox: an alias of that name would take its mail"; fi
}

case "${VERB}" in
    list)
        info "${BOLD}Aliases of ${VMNAME}${CL} (each at: ${DOMAINS% })"
        members="$(mail_users)"
        groups_json | jq -r --arg p "${PREFIX}" '.results[] | select(.name | startswith($p))
            | [(.name | ltrimstr($p)), ([.users_obj[]?.username] | join(" "))] | @tsv' \
            | while IFS=$'\t' read -r a us; do
                note=""; for u in ${us}; do grep -qx -- "${u}" <<<"${members}" || note+=" ${u}"; done
                printf '  %-20s %s%s\n' "${a}" "${us:-(no members: does not exist)}" "${note:+   (no mailbox:${note})}"
            done ;;
    add)
        check_name; [[ ${#ARGS[@]} -ge 3 ]] || usage
        pk="$(group_pk "${PREFIX}${NAME}")"
        [[ -n "${pk}" ]] || pk="$(_ak POST /core/groups/ -d "$(jq -cn --arg n "${PREFIX}${NAME}" '{name: $n}')" | jq -r .pk)"
        [[ -n "${pk}" && "${pk}" != null ]] || die "could not make the group ${PREFIX}${NAME}"
        members="$(mail_users)"
        for u in "${ARGS[@]:2}"; do
            upk="$(user_pk "${u}")"; [[ -n "${upk}" ]] || { error "  no user ${u}"; continue; }
            _ak POST "/core/groups/${pk}/add_user/" -d "{\"pk\":${upk}}" >/dev/null || { error "  could not add ${u}"; continue; }
            if grep -qx -- "${u}" <<<"${members}"; then info "  ${u} receives ${NAME}@ and may send as it"
            else warn "  ${u} is in the alias but has no mailbox (not in ${AK_LDAP_GROUP}): receives nothing until they are"; fi
        done ;;
    remove)
        [[ -n "${NAME}" && ${#ARGS[@]} -ge 3 ]] || usage
        pk="$(group_pk "${PREFIX}${NAME}")"; [[ -n "${pk}" ]] || die "no alias ${NAME}"
        for u in "${ARGS[@]:2}"; do
            upk="$(user_pk "${u}")"; [[ -n "${upk}" ]] || { error "  no user ${u}"; continue; }
            _ak POST "/core/groups/${pk}/remove_user/" -d "{\"pk\":${upk}}" >/dev/null && info "  ${u} removed from ${NAME}" || error "  could not remove ${u}"
        done ;;
    delete)
        [[ -n "${NAME}" ]] || usage
        pk="$(group_pk "${PREFIX}${NAME}")"; [[ -n "${pk}" ]] || die "no alias ${NAME}"
        _ak DELETE "/core/groups/${pk}/" >/dev/null || die "could not delete ${PREFIX}${NAME}"
        info "  ${NAME}@ no longer exists: mail to it is refused" ;;
    *) usage ;;
esac
