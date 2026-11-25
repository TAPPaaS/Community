#!/usr/bin/env bash
# TAPPaaS Module: mailserver — the webmail's own login (SPEC.md, The webmail's own login)
#
# Nextcloud's Mail app creates its users' mail accounts by itself only with a
# login that opens any mailbox. Each Nextcloud with the webmail opening gets one:
# a master user webmail-<module> on the mail server, accepted from that VM's
# address alone, and the matching account settings in the Mail app.
#
# The password is made here and handed to both sides in one go. The mail server
# keeps a hash, Nextcloud the password, the mothership nothing.
#
# Sourced by update.sh and test.sh. Needs on_vm, VMNAME and the mail domain.

WM_FILE=/var/lib/mail-webmail/master
WM_LIB="$(dirname "${BASH_SOURCE[0]}")/webmail-nextcloud.sh"
WM_CFG="${CONFIG_DIR:-/home/tappaas/config}"

# Modules with the webmail opening (port 4190) in the deployed config.
wm_modules() {
    jq -r '[.config["network:rules"].ingress[]? | select((.ports // []) | index(4190)) | .from] | unique[]' "${WM_CFG}/${VMNAME}.json" 2>/dev/null
}
wm_host() {
    local z; z="$(jq -r '.zone0 // empty' "${WM_CFG}/$1.json" 2>/dev/null)"
    [[ -n "${z}" ]] && echo "$1.${z}.internal"
}
# wm_remote <host> <action> <args>: run lib/webmail-nextcloud.sh there. WM_PW, when
# set, travels as the first line of the script, over SSH and into no command line.
wm_remote() {
    local host="$1"; shift
    { [[ -z "${WM_PW:-}" ]] || printf "PW='%s'\n" "${WM_PW}"; cat "${WM_LIB}"; echo 'main "$@" </dev/null'; } \
        | ssh -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR "tappaas@${host}" "bash -s -- $*"
}
wm_line() { on_vm "sudo grep -m1 '^$1:' ${WM_FILE} 2>/dev/null" || true; }

# The settings the Mail app must hold for <domain> and <master user>.
wm_settings_ok() { # <state json> <domain> <master user>
    jq -e --arg u "%USERID%@$2" --arg h "mail.$2" --arg m "*$3" '.row
        | .email_template == $u and .imap_user == $u and .smtp_user == $u and .sieve_user == $u
        and .imap_host == $h and .smtp_host == $h and .sieve_host == $h
        and .imap_port == 993 and .imap_ssl_mode == "ssl" and .smtp_port == 465 and .smtp_ssl_mode == "ssl"
        and .sieve_enabled == true and .sieve_port == 4190 and .sieve_ssl_mode == "tls"
        and .master_password_enabled == true and .master_user == $m' <<<"$1" >/dev/null 2>&1
}

# In step: the mail server's line names the module's current address, the Mail app
# holds the settings, and its password is the one the mail server's hash belongs to.
wm_in_step() { # <host> <master user> <address> <state json> <domain>
    local line; line="$(wm_line "$2")"
    [[ -n "$3" && "${line}" == *"::::::allow_nets=$3" ]] || return 1
    wm_settings_ok "$4" "$5" "$2" || return 1
    wm_remote "$1" password "$5" 2>/dev/null | on_vm "doveadm pw -t '$(cut -d: -f2 <<<"${line}")'" >/dev/null 2>&1
}

wm_issue() { # <host> <master user> <address> <domain>
    local hash
    WM_PW="$(head -c 60 /dev/urandom | base64 | tr -d '/+=\n' | head -c 48)"
    hash="$(printf '%s\n%s\n' "${WM_PW}" "${WM_PW}" | on_vm "doveadm pw -s BLF-CRYPT -r 10" 2>/dev/null | tail -1)"
    # shellcheck disable=SC2016
    [[ "${hash}" == '{BLF-CRYPT}$2'* ]] || { WM_PW=""; return 1; }
    printf '%s:%s::::::allow_nets=%s\n' "$2" "${hash}" "$3" \
        | on_vm "sudo sh -c 'umask 027; { grep -v \"^$2:\" ${WM_FILE} 2>/dev/null; cat; } > ${WM_FILE}.new && chown root:dovecot2 ${WM_FILE}.new && mv ${WM_FILE}.new ${WM_FILE}'" \
        || { WM_PW=""; return 1; }
    local rc=0
    wm_remote "$1" set "$4" "$2" || rc=1
    WM_PW=""
    return ${rc}
}

# Nextcloud makes the account for a user whose e-mail address is at the mail domain.
# A member of the mail group with no address in Authentik gets the mailbox's own, there
# and in each Nextcloud that knows the user already; one with another address is
# named and left alone. <hosts>: the Nextcloud VMs that have the login.
wm_member_addresses() { # <domain> <hosts>
    local domain="$1" hosts="$2" gpk rows pk u mail addr h other=""
    declare -F _ak >/dev/null || return 0
    ak_ldap_names "${VMNAME}"
    _ak_init || { warn "  webmail: cannot reach Authentik to look at the members' e-mail addresses"; return 0; }
    gpk="$(_ak_find '/core/groups/?page_size=500' name "${AK_LDAP_GROUP}")" || return 0
    [[ -n "${gpk}" ]] || return 0
    rows="$(_ak GET '/core/users/?page_size=500' | jq -r --arg g "${gpk}" '.results[]
        | select(.is_active and (.type | test("service_account") | not) and (.groups | index($g)))
        | [(.pk | tostring), .username, .email] | @tsv')" || return 0
    while IFS=$'\t' read -r pk u mail; do
        [[ "${u}" =~ ^[A-Za-z0-9._-]+$ ]] || continue
        addr="${u,,}@${domain}"
        if [[ -n "${mail}" ]]; then
            [[ "${mail,,}" == *"@${domain,,}" ]] || other+=" ${u}"
            continue
        fi
        if identity-manager user show "${u}" >/dev/null 2>&1; then identity-manager user modify "${u}" --email "${addr}" >/dev/null 2>&1
        else _ak PATCH "/core/users/${pk}/" -d "{\"email\":\"${addr}\"}" >/dev/null; fi \
            || { warn "  webmail: could not set the e-mail address of ${u} in Authentik"; continue; }
        info "  webmail: ${u} had no e-mail address in Authentik; it is now ${addr}"
        for h in ${hosts}; do wm_remote "${h}" address "${domain}" "${u}" || true; done
    done <<<"${rows}"
    [[ -z "${other}" ]] || info "  webmail: no mail account by itself in Nextcloud for${other}: their e-mail address in Authentik is not at ${domain}"
}

# wm_converge <domain>: every Nextcloud with the opening has its login, and no other
# master user is left on the mail server. webmailLogin false removes both sides.
wm_converge() {
    local domain="$1" want m host addr name state keep='^$' hosts=""
    want="$(get_config_value 'webmailLogin' 'true')"
    [[ -n "${domain}" ]] || return 0
    for m in $(wm_modules); do
        host="$(wm_host "${m}")" || continue
        name="webmail-${m}"
        if [[ "${want}" == false ]]; then
            # Off: the mail server's side goes below whatever Nextcloud answers.
            state="$(wm_remote "${host}" state "${domain}" 2>/dev/null)" \
                || { warn "  webmail: cannot reach ${host} to remove its mail settings; the login itself is removed from the mail server"; continue; }
            [[ "$(jq -r '.row.master_user // empty' <<<"${state}")" != "*${name}" ]] \
                || { wm_remote "${host}" remove "${domain}" && info "  webmail: ${m} no longer has its own login; users add their mail account by hand"; }
            continue
        fi
        state="$(wm_remote "${host}" state "${domain}" 2>/dev/null)" || { warn "  webmail: cannot reach ${host}; its login stays as it is"; keep+="|^${name}:"; continue; }
        [[ "$(jq -r '.mail' <<<"${state}")" == true ]] || continue
        if [[ "$(jq -r '.uniqueUid' <<<"${state}")" != 0 ]]; then
            warn "  webmail: ${m} does not use the Authentik user names as its user ids, so it cannot create mail accounts itself; users add theirs by hand"
            continue
        fi
        keep+="|^${name}:"; hosts+=" ${host}"
        addr="$(getent ahostsv4 "${host}" 2>/dev/null | awk '{print $1; exit}')" || addr=""
        wm_in_step "${host}" "${name}" "${addr}" "${state}" "${domain}" && continue
        if [[ -n "${addr}" ]] && wm_issue "${host}" "${name}" "${addr}" "${domain}"; then
            info "  webmail: ${m} has its own login, accepted from ${addr} only; its users get their mail account when they open Mail"
        else
            warn "  webmail: could not set up the login of ${m}: update again, or see docs/runbooks.md"
        fi
    done
    [[ -z "${hosts}" ]] || wm_member_addresses "${domain}" "${hosts}"
    # No master user without a module that is to have one.
    on_vm "sudo test -s ${WM_FILE}" 2>/dev/null || return 0
    on_vm "sudo sh -c 'umask 027; grep -E \"${keep}\" ${WM_FILE} > ${WM_FILE}.new; chown root:dovecot2 ${WM_FILE}.new; cmp -s ${WM_FILE}.new ${WM_FILE} && rm -f ${WM_FILE}.new || mv ${WM_FILE}.new ${WM_FILE}'" \
        || warn "  webmail: could not tidy ${WM_FILE} on the mail server"
}
