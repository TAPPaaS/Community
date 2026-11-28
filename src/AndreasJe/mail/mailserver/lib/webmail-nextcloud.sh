#!/usr/bin/env bash
# TAPPaaS Module: mailserver — the part of the webmail's own login that runs on a
# Nextcloud VM. lib/webmail-login.sh sends this file over SSH and calls main.
#
# Reads come from Nextcloud's database, writes go through the Mail app's own
# interface, with an administrator token that exists for the length of the call.
# A new password arrives in PW, set by the caller in front of this file.
#
#   state    <domain>                     what is set up, as JSON
#   password <domain>                     the password the Mail app holds
#   set      <domain> <master user>       create or update the settings, with PW
#   remove   <domain>                     remove the settings and the accounts made from them
#   login    <domain> <master> <mailbox>  open that mailbox from here; prints "ok"
#   address  <domain> <user id>           give a user without an e-mail address the mailbox's own
#   sender   <domain> <master> <mailbox> <address>   try to send as <address> from that mailbox;
#                                         prints the server's answer code

main() {
    set -euo pipefail
    local action="${1:-}" domain="${2:-}" master="${3:-}" mailbox="${4:-}" sender="${5:-}"
    [[ "${domain}" =~ ^[A-Za-z0-9.-]+$ && "${master}" =~ ^[A-Za-z0-9._-]*$ && "${mailbox}" =~ ^[A-Za-z0-9._@-]*$ && "${sender}" =~ ^[A-Za-z0-9._@-]*$ ]] || { echo "bad arguments" >&2; return 2; }
    occ() { sudo nextcloud-occ --no-interaction "$@" 2>/dev/null; }

    if ! occ app:getpath mail >/dev/null; then
        [[ "${action}" == state ]] && echo '{"mail":false}'
        return 0
    fi
    local db pfx
    db="$(occ config:system:get dbname)"
    pfx="$(occ config:system:get dbtableprefix || true)"; pfx="${pfx:-oc_}"
    sql() { sudo -u postgres psql -d "${db}" -tAc "$1"; }
    local row="from ${pfx}mail_provisionings where provisioning_domain = '${domain}' order by id limit 1"

    # Not local: the token is removed by a trap that runs after main has returned.
    admin=""; tok=""; host=""
    drop_token() {
        local i
        [[ -n "${admin:-}" ]] || return 0
        for i in $(occ user:auth-tokens:list "${admin}" --output=json | jq -r '.[] | select(.name == "tappaas-mailserver") | .id'); do
            occ user:auth-tokens:delete "${admin}" "${i}" >/dev/null || true
        done
    }
    api() { # <method> <path>, a JSON body on stdin where there is one
        local body=(); [[ "$1" == GET || "$1" == DELETE ]] || body=(-d @-)
        curl -fsS --max-time 300 -o /dev/null -X "$1" -K <(printf 'user = "%s:%s"\n' "${admin}" "${tok}") \
            -H "Host: ${host}" -H 'X-Forwarded-Proto: https' -H 'OCS-APIRequest: true' \
            -H 'Content-Type: application/json' -H 'Accept: application/json' \
            "${body[@]}" "http://127.0.0.1/apps/mail$2"
    }
    with_token() {
        admin="$(occ group:list --output=json | jq -r '.admin[0] // empty')"
        [[ -n "${admin}" ]] || { echo "Nextcloud has no administrator" >&2; return 1; }
        host="$(occ config:system:get overwrite.cli.url | sed -E 's|^https?://||; s|/.*||')"
        trap drop_token EXIT
        drop_token
        tok="$(occ user:auth-tokens:add --name tappaas-mailserver "${admin}" | tail -1 | tr -d '[:space:]')"
        [[ -n "${tok}" ]] || { echo "could not make an administrator token" >&2; return 1; }
    }

    case "${action}" in
        state)
            # user_oidc's default hashes the user id; then it is not the mailbox's name.
            local pid uu=0
            pid="$(occ user_oidc:provider --output=json | jq -r '.[0].id // empty' 2>/dev/null || true)"
            if [[ -n "${pid}" ]]; then uu="$(occ config:app:get user_oidc "provider-${pid}-uniqueUid" || true)"; uu="${uu:-1}"; fi
            local r
            r="$(sql "select row_to_json(t) from (select id, email_template, imap_user, imap_host, imap_port, imap_ssl_mode, smtp_user, smtp_host, smtp_port, smtp_ssl_mode, sieve_enabled, sieve_user, sieve_host, sieve_port, sieve_ssl_mode, master_password_enabled, master_user ${row}) t")"
            jq -cn --arg uu "${uu}" --argjson r "${r:-null}" '{mail: true, uniqueUid: $uu, row: $r}'
            ;;
        password)
            sql "select master_password ${row}"
            ;;
        set)
            [[ -n "${PW:-}" && -n "${master}" ]] || { echo "no password or master user" >&2; return 2; }
            with_token
            local id user="%USERID%@${domain}" name="mail.${domain}"
            id="$(sql "select id ${row}")"
            PW="${PW}" jq -cn --arg d "${domain}" --arg u "${user}" --arg h "${name}" --arg m "*${master}" '{data: {
                provisioningDomain: $d, emailTemplate: $u,
                imapUser: $u, imapHost: $h, imapPort: 993, imapSslMode: "ssl",
                smtpUser: $u, smtpHost: $h, smtpPort: 465, smtpSslMode: "ssl",
                sieveEnabled: true, sieveUser: $u, sieveHost: $h, sievePort: 4190, sieveSslMode: "tls",
                masterPasswordEnabled: true, masterPassword: env.PW, masterUser: $m,
                ldapAliasesProvisioning: false, ldapAliasesAttribute: ""}}' \
                | api POST "/api/settings/provisioning${id:+/${id}}"
            id="$(sql "select id ${row}")"
            [[ -n "${id}" ]] || { echo "the Mail app did not keep the settings" >&2; return 1; }
            # Accounts for the users Nextcloud knows already; the others get theirs when they open Mail.
            api PUT /api/settings/provisioning/all </dev/null || true
            local a
            for a in $(sql "select id from ${pfx}mail_accounts where provisioning_id = ${id}"); do
                occ mail:account:update "${a}" --imap-password="${PW}" --smtp-password="${PW}" >/dev/null || true
            done
            ;;
        remove)
            local id
            id="$(sql "select id ${row}")"
            [[ -n "${id}" ]] || return 0
            with_token
            api DELETE "/api/settings/provisioning/${id}"
            ;;
        login)
            local out
            out="$(printf 'user = "%s*%s:%s"\n' "${mailbox}" "${master}" "$(sql "select master_password ${row}")" \
                | curl -sS --max-time 20 -K - "imaps://mail.${domain}:993/" 2>/dev/null || true)"
            [[ "${out}" == *LIST* ]] && echo ok || true
            ;;
        sender)
            local msg
            msg="$(mktemp)"; printf 'Subject: sender check\r\n\r\nsender check\r\n' > "${msg}"
            printf 'user = "%s*%s:%s"\n' "${mailbox}" "${master}" "$(sql "select master_password ${row}")" \
                | curl -sS --max-time 25 -K - --url "smtps://mail.${domain}:465" --mail-from "${sender}" --mail-rcpt "${mailbox}" \
                    -T "${msg}" -o /dev/null -w '%{response_code}\n' 2>/dev/null || true
            rm -f "${msg}"
            ;;
        address)
            # Only a user Nextcloud knows and has no address for; sign-in sets it otherwise.
            local cur
            cur="$(occ user:info "${master}" --output=json | jq -r '.email // empty')" || return 0
            [[ -n "${cur}" ]] || occ user:setting "${master}" settings email "${master,,}@${domain}" >/dev/null
            ;;
        *) echo "unknown action" >&2; return 2 ;;
    esac
}
