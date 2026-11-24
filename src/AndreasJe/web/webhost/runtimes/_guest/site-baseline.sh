#!/usr/bin/env bash
#
# site-baseline.sh <runtime> — read-only check of a site against webhost's platform standard for its
# template: the settings webhost itself puts in place, read back from the running container.
# Prints a JSON array of {id, title, ok, detail}. The portal sync runs it through pct exec.

set -uo pipefail

RT="${1:-static}"
out="[]"
add() {   # add <id> <title> <ok: true|false> [detail]
    out="$(jq -c --arg id "$1" --arg t "$2" --argjson ok "$3" --arg d "${4:-}" '. + [{id: $id, title: $t, ok: $ok, detail: $d}]' <<<"${out}")"
}
listen="$(ss -ltnH 2>/dev/null | awk '{print $4}' | sort -u)"
loopback_only() {   # loopback_only <port>: every listener on that port is on loopback
    ! grep -E ":$1\$" <<<"${listen}" | grep -qvE '^(127\.[0-9.]+|\[::1\]):'
}

if command -v sshd >/dev/null 2>&1 || grep -qE ':22$' <<<"${listen}"; then
    add ssh "No SSH server" false "openssh-server is installed or port 22 listens"
else
    add ssh "No SSH server" true
fi

extra="$(grep -vE '^(0\.0\.0\.0|\*|\[::\]):80$|^(127\.[0-9.]+|\[::1\]):[0-9]+$' <<<"${listen}" | grep . | tr '\n' ' ')"
if [[ -z "${extra}" ]]; then add listen "Only port 80 open, everything else on loopback" true
else add listen "Only port 80 open, everything else on loopback" false "also listening: ${extra% }"; fi

if nft list table inet tappaas_egress >/dev/null 2>&1; then add egress "Outbound traffic filtered" true
else add egress "Outbound traffic filtered" false "the egress rules are not loaded"; fi

miss=""
for h in Strict-Transport-Security Content-Security-Policy X-Content-Type-Options Referrer-Policy; do
    grep -q "${h}" /etc/caddy/Caddyfile 2>/dev/null || miss+="${h} "
done
if [[ -z "${miss}" ]]; then add headers "Security headers on every response" true
else add headers "Security headers on every response" false "missing: ${miss% }"; fi

if [[ -f /etc/systemd/journald.conf.d/50-webhost.conf ]]; then add journal "Local logs capped" true
else add journal "Local logs capped" false "the journald limit is not in place"; fi

if [[ "${RT}" == php ]]; then
    pool="$(ls /etc/php/*/fpm/pool.d/site.conf 2>/dev/null | head -n 1)"
    ini() { grep -Eqi "^php_(admin_)?(value|flag)\[$1\][[:space:]]*=[[:space:]]*$2[[:space:]]*$" "${pool}" 2>/dev/null; }
    miss=""
    ini expose_php off || miss+="expose_php "
    ini display_errors off || miss+="display_errors "
    ini allow_url_include off || miss+="allow_url_include "
    if [[ -z "${miss}" ]]; then add php-errors "PHP hides its version and errors, and includes no URLs" true
    else add php-errors "PHP hides its version and errors, and includes no URLs" false "not set: ${miss% }"; fi
    miss=""
    ini session.cookie_httponly on || miss+="httponly "
    ini session.cookie_secure on || miss+="secure "
    ini session.cookie_samesite lax || miss+="samesite "
    ini session.use_strict_mode 1 || miss+="strict-mode "
    if [[ -z "${miss}" ]]; then add php-session "PHP session cookies: HttpOnly, Secure, SameSite, strict mode" true
    else add php-session "PHP session cookies: HttpOnly, Secure, SameSite, strict mode" false "not set: ${miss% }"; fi
fi

if command -v mariadb >/dev/null 2>&1 && systemctl is-active --quiet mariadb; then
    if loopback_only 3306; then add db-listen "MariaDB on loopback only" true
    else add db-listen "MariaDB on loopback only" false "port 3306 is reachable beyond loopback"; fi
    wide=""
    while read -r u; do
        [[ -n "${u}" ]] || continue
        mariadb -N -B -e "SHOW GRANTS FOR ${u}" 2>/dev/null | grep -v 'GRANT USAGE ON \*\.\*' | grep -q ' ON \*\.\* ' && wide+="${u//\'/} "
    done < <(mariadb -N -B -e "SELECT CONCAT(QUOTE(user), '@', QUOTE(host)) FROM mysql.user WHERE user NOT IN ('root', 'mysql', 'mariadb.sys', '')" 2>/dev/null)
    if [[ -z "${wide}" ]]; then add db-rights "Database users have rights on their own database only" true
    else add db-rights "Database users have rights on their own database only" false "rights on every database: ${wide% }"; fi
fi

if command -v psql >/dev/null 2>&1 && systemctl is-active --quiet postgresql; then
    if loopback_only 5432; then add db-listen "PostgreSQL on loopback only" true
    else add db-listen "PostgreSQL on loopback only" false "port 5432 is reachable beyond loopback"; fi
    su="$(runuser -u postgres -- psql -tAc "SELECT string_agg(rolname, ' ') FROM pg_roles WHERE rolsuper AND rolname <> 'postgres'" 2>/dev/null)"
    if [[ -z "${su}" ]]; then add db-rights "No database user is a superuser" true
    else add db-rights "No database user is a superuser" false "superusers: ${su}"; fi
fi

if command -v mongod >/dev/null 2>&1; then
    if loopback_only 27017; then add db-listen "MongoDB on loopback only" true
    else add db-listen "MongoDB on loopback only" false "port 27017 is reachable beyond loopback"; fi
    if grep -q 'authorization: enabled' /etc/mongod.conf 2>/dev/null; then add db-rights "MongoDB requires a login" true
    else add db-rights "MongoDB requires a login" false "authorization is not enabled"; fi
fi

if [[ "${RT}" == node || "${RT}" == python ]]; then
    u="$(systemctl show site-app -p User --value 2>/dev/null)"
    if [[ -n "${u}" && "${u}" != root ]]; then add app-user "The app runs as its own user, not root" true
    else add app-user "The app runs as its own user, not root" false "site-app runs as ${u:-root}"; fi
fi

printf '%s\n' "${out}"
