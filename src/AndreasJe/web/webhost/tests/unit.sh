#!/usr/bin/env bash
#
# tests/unit.sh — module logic without a cluster: declaration validation, CSP
# rules, Caddyfile rendering, the certificate rule, the site agent's release
# and rollback, and the log shipper's transform (journal and curl stubbed).
#
# Usage: tests/unit.sh        (exit 0 when every check passes)

set -uo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf -- "${WORK:?}"' EXIT
PASS=0
FAIL=0

ok()  { printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL: %s\n' "$1"; FAIL=$((FAIL + 1)); }
expect() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

# Stand-ins for the platform routines the libs expect.
info() { :; }; warn() { :; }; error() { :; }; die() { echo "$*" >&2; exit 1; }
export -f info warn error die

# shellcheck source=../lib/validate.sh
. "${ROOT}/lib/validate.sh"
# shellcheck source=../lib/csp.sh
. "${ROOT}/lib/csp.sh"
export WEBHOST_CONFIG_DIR="${WORK}"
# shellcheck source=../lib/common.sh
. "${ROOT}/lib/common.sh"
# shellcheck source=../runtimes/_common.sh
. "${ROOT}/runtimes/_common.sh"

decl() { jq "$1" "${ROOT}/examples/static.json" >"${WORK}/d.json"; echo "${WORK}/d.json"; }

echo "validation"
expect "static example is valid" "validate_declaration '${ROOT}/examples/static.json'"
expect "wordpress example is valid" "validate_declaration '${ROOT}/examples/wordpress.json'"
expect "git transport helper refused" "! validate_declaration '$(decl '.source.repo="ext::sh -c id"')'"
expect "ref with leading dash refused" "! validate_declaration '$(decl '.source.ref="-x"')'"
expect "subdir with .. refused" "! validate_declaration '$(decl '.source.subdir="../etc"')'"
expect "missing domain refused" "! validate_declaration '$(decl 'del(.public.domain)')'"
expect "aliases are valid" "validate_declaration '$(decl '.public.aliases=["example.com","old.example.com"]')'"
expect "an invalid alias refused" "! validate_declaration '$(decl '.public.aliases=["not a host"]')'"
expect "the site's own domain as alias refused" "! validate_declaration '$(decl '.public.aliases=["www.example.com"]')'"
expect "duplicate aliases refused" "! validate_declaration '$(decl '.public.aliases=["example.com","example.com"]')'"
expect "aliases must be a list" "! validate_declaration '$(decl '.public.aliases="example.com"')'"
expect "unknown runtime refused" "! validate_declaration '$(decl '.runtime="node"')'"
expect "csp source with ; refused" "! validate_declaration '$(decl '.csp={"script-src":["https://a.b; script-src *"]}')'"
expect "analytics on is valid" "validate_declaration '$(decl '.options.analytics=true')'"
expect "analytics must be true or false" "! validate_declaration '$(decl '.options.analytics="yes"')'"
expect "a crawler policy is valid" "validate_declaration '$(decl '.options.crawlers="no-training"')'"
expect "an unknown crawler policy is refused" "! validate_declaration '$(decl '.options.crawlers="everything"')'"
expect "unknown csp directive refused" "! validate_declaration '$(decl '.csp={"evil-src":["https:"]}')'"
expect "valid csp accepted" "validate_declaration '$(decl '.csp={"script-src":["'"'"'self'"'"'","https://*.example.org"]}')'"
expect "bad zone name refused" "! validate_declaration '$(decl '.public.zones=["Bad Zone"]')'"
expect "site name with capitals refused" "! validate_site_name Blog"

echo "csp"
TJ="${ROOT}/templates/static/template.json"
expect "default has frame-ancestors 'none'" "build_csp static '${TJ}' | grep -q \"frame-ancestors 'none'\""
echo '{"csp":{"img-src":["'"'"'self'"'"'"]}}' >"${WORK}/tight.json"
expect "template may tighten" "build_csp static '${WORK}/tight.json' | grep -q \"img-src 'self';\""
echo '{"csp":{"script-src":["https://evil.example"]}}' >"${WORK}/loose.json"
expect "template may not loosen" "! build_csp static '${WORK}/loose.json'"
expect "declaration replaces a directive" "build_csp static '${TJ}' '$(decl '.csp={"script-src":["https://cdn.example"]}')' | grep -q 'script-src https://cdn.example'"

echo "caddyfile"
expect "no Caddyfile without the proxy's address" "! WEBHOST_PROXY= WEBHOST_CONFIG_DIR='${WORK}/none' render_caddyfile static '${TJ}' \"default-src 'self'\""
echo '{"dmz": {"ip": "10.6.0.0/24"}}' >"${WORK}/zones.json"
expect "the proxy is the dmz zone's .1" "[[ \$(WEBHOST_CONFIG_DIR='${WORK}' proxy_address) == 10.6.0.1 ]]"
export WEBHOST_PROXY=10.6.0.1
render_caddyfile php "${ROOT}/templates/wordpress/template.json" "default-src 'self'" >"${WORK}/Caddyfile"
expect "a forwarded client address is believed from the platform proxy and the container itself only" "grep -qx $'\t\ttrusted_proxies static 10.6.0.1/32 127.0.0.1/32 ::1/128' '${WORK}/Caddyfile' && grep -qx $'\t\ttrusted_proxies_strict' '${WORK}/Caddyfile' && ! grep -q 'trusted_proxies static private_ranges' '${WORK}/Caddyfile'"
expect "admin paths refused from outside" "grep -q 'not client_ip private_ranges' '${WORK}/Caddyfile'"
expect "HSTS without includeSubDomains" "grep -q 'max-age=31536000\"' '${WORK}/Caddyfile'"
expect "query strings dropped from the log" "grep -q 'request>uri regexp' '${WORK}/Caddyfile'"
render_caddyfile static "${TJ}" "default-src 'self'" >"${WORK}/Caddyfile.static"
expect "static has no admin block" "! grep -q admin_external '${WORK}/Caddyfile.static'"
expect "no analytics route unless asked" "! grep -q '/_a/' '${WORK}/Caddyfile.static'"
render_caddyfile static "${TJ}" "default-src 'self'" . false webhost.dmz.internal >"${WORK}/Caddyfile.analytics"
expect "analytics proxied first-party to the webhost container" "grep -q 'handle /_a/\*' '${WORK}/Caddyfile.analytics' && grep -q 'reverse_proxy http://webhost.dmz.internal' '${WORK}/Caddyfile.analytics'"
export WEBHOST_ROOT="${ROOT}" CRAWLER_RANGES="${WORK}/no-ranges.json"
# shellcheck source=../lib/crawlers.sh
. "${ROOT}/lib/crawlers.sh"
render_caddyfile static "${TJ}" "default-src 'self'" . false "" allow >"${WORK}/Caddyfile.crawl"
expect "crawlers are named in the access log" "grep -q 'log_append @cr_gptbot crawler gptbot:unverified' '${WORK}/Caddyfile.crawl'"
expect "letting every crawler in serves the site's own robots.txt" "! grep -q 'handle /robots.txt' '${WORK}/Caddyfile.crawl'"
render_caddyfile static "${TJ}" "default-src 'self'" . false "" no-training >"${WORK}/Caddyfile.crawl"
expect "a crawler policy refuses blocked crawlers and serves its robots.txt" "grep -q 'respond @crx_gptbot 403' '${WORK}/Caddyfile.crawl' && grep -q 'handle /robots.txt' '${WORK}/Caddyfile.crawl' && ! grep -q 'respond @crx_googlebot' '${WORK}/Caddyfile.crawl'"

echo "certificate rule"
expect "apex uses the wildcard" "! needs_own_cert example.org example.org"
expect "direct subdomain uses the wildcard" "! needs_own_cert www.example.org example.org"
expect "deeper subdomain needs its own" "needs_own_cert a.b.example.org example.org"
expect "other domain needs its own" "needs_own_cert example.net example.org"
expect "look-alike domain needs its own" "needs_own_cert xexample.org example.org"

echo "site agent"
A="${WORK}/agent"
mkdir -p "${A}/root/data" "${A}/root/releases" "${A}/bin" "${A}/origin"
git -C "${A}/origin" init -q -b main
mkdir -p "${A}/origin/web"
commit() { echo "$1" >"${A}/origin/web/index.html"; git -C "${A}/origin" add -A; git -C "${A}/origin" -c user.email=t@t -c user.name=t commit -qm "$1" >/dev/null 2>&1; }
commit v1
sed -e "s#CONF=/etc/site-agent.conf#CONF=${A}/conf#" -e "s#ROOT=/srv/site#ROOT=${A}/root#" -e "s#/etc/secrets/site.env#${A}/site.env#" \
    -e 's#protocol.http.allow=always#protocol.file.allow=always#' -e 's#protocol.allow=never#protocol.allow=user#' \
    "${ROOT}/runtimes/_guest/site-agent.sh" >"${A}/agent.sh"
printf '#!/bin/sh\necho "$*" >> %s/log\n' "${A}" >"${A}/bin/logger"
printf '#!/bin/sh\nif [ -f %s/fail ]; then printf 502; else printf 200; fi\n' "${A}" >"${A}/bin/curl"
chmod +x "${A}/bin/"*
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\n' "${A}" >"${A}/conf"
agent() { PATH="${A}/bin:${PATH}" bash "${A}/agent.sh"; }
live() { cat "${A}/root/current/index.html" 2>/dev/null; }
agent; expect "first release goes live" "[[ \$(live) == v1 ]]"
expect "media is linked into the release" "[[ -L '${A}/root/current/media' ]]"
expect "no .git in the release" "[[ ! -e '${A}/root/current/.git' ]]"
agent; expect "unchanged repo is a no-op" "[[ \$(ls '${A}/root/releases' | wc -l) -eq 1 ]]"
commit v2; touch "${A}/fail"; agent
expect "failing release is rolled back" "[[ \$(live) == v1 ]]"
expect "rollback is logged" "grep -q rollback '${A}/log'"
agent; expect "failed rev is not retried" "[[ \$(grep -c rollback '${A}/log') -eq 1 ]]"
rm -f "${A}/fail"; commit v3; agent
expect "next commit goes live" "[[ \$(live) == v3 ]]"
commit v4; agent
expect "old releases are pruned" "[[ \$(ls '${A}/root/releases' | wc -l) -le 2 ]]"
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=../..\nKEEP=2\n' "${A}" >"${A}/conf"
commit v5; agent
expect "subdir escaping the checkout is refused" "[[ \$(live) == v4 ]]"
mkdir -p "${A}/origin/web/uploads" && echo seed >"${A}/origin/web/uploads/a.jpg"
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\nDATA_DIRS="uploads ../x"\n' "${A}" >"${A}/conf"
commit v6; agent
expect "a data folder is linked out of the release" "[[ \$(readlink '${A}/root/current/uploads') == '${A}/root/data/dirs/uploads' ]]"
expect "and seeded from the repository" "[[ \$(cat '${A}/root/data/dirs/uploads/a.jpg') == seed ]]"
echo user >"${A}/root/current/uploads/b.jpg"; commit v7; agent
expect "what the app wrote survives the next release" "[[ \$(live) == v7 && \$(cat '${A}/root/current/uploads/b.jpg') == user ]]"
expect "a data folder outside the release is ignored" "[[ ! -e '${A}/root/data/dirs/x' ]]"
printf '#!/bin/sh\necho "$*" >> %s/systemctl\n' "${A}" >"${A}/bin/systemctl"; chmod +x "${A}/bin/systemctl"
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\nRELOAD=php*-fpm.service\n' "${A}" >"${A}/conf"
commit v8; agent
expect "PHP-FPM is reloaded when a release goes live" "grep -qx 'reload php\*-fpm.service' '${A}/systemctl'"
mkdir -p "${A}/root/current/files" && echo f >"${A}/root/current/files/c.txt"
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\nDATA_DIRS=files\n' "${A}" >"${A}/conf"
agent
expect "a data folder added later is linked into the live release" "[[ -L '${A}/root/current/files' && \$(cat '${A}/root/data/dirs/files/c.txt') == f ]]"
printf '<html><head><title>t</title></head><body>v</body></html>' >"${A}/origin/web/index.html"; git -C "${A}/origin" add -A; git -C "${A}/origin" -c user.email=t@t -c user.name=t commit -qm tag >/dev/null
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\nANALYTICS_TAG=%q\n' "${A}" '<script defer src="/_a/script.js" data-website-id="w1"></script>' >"${A}/conf"
agent
expect "the analytics line is added before </head>" "grep -q 'data-website-id=\"w1\"></script><!-- webhost-analytics -->' '${A}/root/current/index.html' && [[ \$(grep -c webhost-analytics '${A}/root/current/index.html') -eq 1 ]]"
agent; expect "and only once" "[[ \$(grep -c webhost-analytics '${A}/root/current/index.html') -eq 1 ]]"
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\nANALYTICS_TAG=\n' "${A}" >"${A}/conf"
agent; expect "turning analytics off takes it out again" "! grep -q webhost-analytics '${A}/root/current/index.html' && grep -q '</head>' '${A}/root/current/index.html'"
echo "Sitemap: /sitemap.xml" >"${A}/origin/web/robots.txt"; git -C "${A}/origin" add -A; git -C "${A}/origin" -c user.email=t@t -c user.name=t commit -qm robots >/dev/null
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\nROBOTS_BLOCK=%q\n' "${A}" $'User-agent: GPTBot\nDisallow: /' >"${A}/conf"
agent
expect "the policy's robots.txt keeps the site's own lines" "grep -q 'User-agent: GPTBot' '${A}/root/data/.robots/robots.txt' && grep -q 'Sitemap: /sitemap.xml' '${A}/root/data/.robots/robots.txt'"
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\n' "${A}" >"${A}/conf"
agent; expect "without a policy the file goes" "[[ ! -e '${A}/root/data/.robots' ]]"
printf 'DB_USER=u\nDB_PASSWORD=p\nDB_NAME=d\n' >"${A}/site.env"
printf '#!/bin/sh\ncase "$*" in *-e*) cat %s/tables ;; *) cat > %s/loaded.sql ;; esac\n' "${A}" "${A}" >"${A}/bin/mysql"; chmod +x "${A}/bin/mysql"
echo 0 >"${A}/tables"; echo "CREATE TABLE t (id int);" >"${A}/origin/web/schema.sql"
git -C "${A}/origin" add -A; git -C "${A}/origin" -c user.email=t@t -c user.name=t commit -qm schema >/dev/null
printf 'SITE=t\nREPO=%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\nDB_INIT=schema.sql\nDB_ENGINE=mariadb\n' "${A}" >"${A}/conf"
agent
expect "the first schema is loaded into an empty database" "grep -q 'CREATE TABLE t' '${A}/loaded.sql' && jq -e '.result == \"loaded\"' '${A}/root/data/.db-init'"
rm -f "${A}/loaded.sql"; agent
expect "and only once" "[[ ! -e '${A}/loaded.sql' ]]"
rm -f "${A}/root/data/.db-init"; echo 3 >"${A}/tables"; agent
expect "a database with tables is left alone" "[[ ! -e '${A}/loaded.sql' ]] && jq -e '.result == \"not-empty\"' '${A}/root/data/.db-init'"
rm -f "${A}/root/data/.db-init"; sed -i 's#^DB_INIT=.*#DB_INIT=../../x.sql#' "${A}/conf"; agent
expect "a schema file outside the release is refused" "jq -e '.result == \"refused\"' '${A}/root/data/.db-init'"

echo "site agent: quiet runs, no kept clone, alert lines"
printf 'SITE=t\nREPO=file://%s/origin\nREF=main\nSUBDIR=web\nKEEP=2\n' "${A}" >"${A}/conf"
mkdir -p "${A}/root/repo" && echo x >"${A}/root/repo/old"
agent; expect "an old full clone in the site is removed" "[[ ! -e '${A}/root/repo' && ! -e '${A}/root/.src' ]]"
expect "the live release stays valid" "[[ -L '${A}/root/current' && -f '${A}/root/current/index.html' ]]"
commit v9; agent
expect "a new commit goes live and no clone is kept" "[[ \$(live) == v9 && ! -e '${A}/root/.src' && ! -e '${A}/root/repo' ]]"
: >"${A}/log"
out="$(agent 2>&1)"
expect "a run with nothing changed prints and logs nothing" "[[ -z '${out}' && ! -s '${A}/log' ]]"
commit v10; agent
expect "a release is logged at notice" "grep -q -- '-p daemon.notice released rev=' '${A}/log'"
touch "${A}/fail"; commit v11; agent
expect "rollback is logged at err (alert: rollback)" "grep -q -- '-p daemon.err rollback rev=.* http=502 site=t' '${A}/log'"
rm -f "${A}/fail"
sed -i "s#^REPO=.*#REPO=file://${A}/gone#" "${A}/conf"; : >"${A}/log"; agent
expect "an unreadable repository is logged at err (alert: content-pull-failed)" "grep -q -- '-p daemon.err content-pull-failed reason=fetch site=t' '${A}/log'"
expect "the agent and egress units cap their log level" "grep -qx 'LogLevelMax=notice' '${ROOT}/runtimes/_guest/tappaas-site-agent.service' && grep -qx 'LogLevelMax=notice' '${ROOT}/runtimes/_guest/tappaas-site-egress.service'"
expect "egress-not-applied is logged at err" "grep -q 'logger -t tappaas-site -p daemon.err \"egress-not-applied' '${ROOT}/runtimes/_guest/site-egress.sh'"

echo "guest hygiene"
expect "the webhost mirror unit caps its log level too" "grep -qx LogLevelMax=notice '${ROOT}/guest/tappaas-webhost-mirror.service'"
expect "journal drop-in caps disk and memory" "[[ \$(journald_conf) == *SystemMaxUse=64M* && \$(journald_conf) == *RuntimeMaxUse=16M* ]]"
expect "journal retention defaults to 7 days" "[[ \$(journald_conf /nonexistent) == *MaxRetentionSec=7day* ]]"
echo '{"retention":{"siteLogDays":3}}' >"${WORK}/mgr.json"
expect "journal retention follows retention.siteLogDays" "[[ \$(journald_conf ${WORK}/mgr.json) == *MaxRetentionSec=3day* ]]"
echo '{"retention":{"siteLogDays":"x"}}' >"${WORK}/mgr.json"
expect "a bad retention value falls back to 7 days" "[[ \$(journald_conf ${WORK}/mgr.json) == *MaxRetentionSec=7day* ]]"
expect "apt keeps no downloaded packages" "[[ \$(apt_clean_conf) == *'APT::Keep-Downloaded-Packages \"false\"'* && \$(apt_clean_conf) == *'Binary::apt::APT::Keep-Downloaded-Packages \"false\"'* ]]"
expect "every site install and the webhost apply the hygiene" "grep -q install_guest_hygiene '${ROOT}/install.sh' && sed -n '/^install_site_agent()/,/^}/p' '${ROOT}/runtimes/_common.sh' | grep -q install_guest_hygiene"

echo "journal client"
expect "the apt cache passes Grafana's package repository through, and only that" "[[ \$(grep -c '^PassThroughPattern' '${ROOT}/guest/acng.conf') -eq 1 ]] && grep -qF 'PassThroughPattern: ^apt\.grafana\.com:443\$' '${ROOT}/guest/acng.conf'"
expect "sites reach it through the cache" "grep -q 'Acquire::https::Proxy::apt.grafana.com' '${ROOT}/lib/webhost.sh'"
expect "the module ships no log shipper of its own" "[[ ! -e '${ROOT}/runtimes/_guest/log-shipper.sh' ]]"

echo "egress filter"
E="${WORK}/egress"
mkdir -p "${E}/bin"
cat >"${E}/bin/getent" <<'EOF'
#!/bin/sh
case "$1 $2" in
    "ahostsv4 webhost.dmz.internal") echo "10.6.0.97 STREAM webhost" ;;
    "ahostsv4 logging.mgmt.internal") echo "10.0.0.166 STREAM logging" ;;
    "ahostsv4 api.wordpress.org") echo "198.143.164.251 STREAM api" ;;
    "ahostsv6 api.wordpress.org") echo "2607:f978:5:8002::c68f:a4fb STREAM api"; echo "::ffff:198.143.164.251 STREAM api" ;;
    "ahostsv4 site.example.org") echo "10.6.0.1 STREAM site" ;;
esac
EOF
printf '#!/bin/sh\n[ "$1" = -f ] && cp "$2" %s/rules\n' "${E}" >"${E}/bin/nft"
printf '#!/bin/sh\n:\n' >"${E}/bin/logger"
chmod +x "${E}/bin/"*
printf 'nameserver 10.6.0.1\n' >"${E}/resolv.conf"
egress() {
    printf 'WEBHOST=%s\nLOGGING=logging.mgmt.internal\nSELF=site.example.org\nALLOW=%q\n' "$1" "$2" >"${E}/conf"
    rm -f "${E}/rules"
    sed -e "s#CONF=/etc/site-egress.conf#CONF=${E}/conf#" -e "s#/etc/resolv.conf#${E}/resolv.conf#" \
        "${ROOT}/runtimes/_guest/site-egress.sh" >"${E}/egress.sh"
    PATH="${E}/bin:${PATH}" bash "${E}/egress.sh"
}
egress webhost.dmz.internal "api.wordpress.org"
R="${E}/rules"
expect "default policy is drop" "grep -q 'policy drop' '${R}'"
expect "webhost reachable on 80 and 3142 only" "grep -q 'ip daddr { 10.6.0.97 } tcp dport { 80, 3142 } accept' '${R}'"
expect "DNS only to the resolver" "grep -q 'ip daddr { 10.6.0.1 } meta l4proto { tcp, udp } th dport 53 accept' '${R}'"
expect "log and metrics ports to the logging host allowed" "grep -q 'ip daddr { 10.0.0.166 } tcp dport { 3101, 3111, 3120 } accept' '${R}'"
expect "own name and template hosts on 80/443" "grep -q 'ip daddr { 10.6.0.1,198.143.164.251 } tcp dport { 80, 443 } accept' '${R}'"
expect "mapped IPv4 left out of the v6 set" "grep -q 'ip6 daddr { 2607:f978:5:8002::c68f:a4fb }' '${R}' && ! grep -q '::ffff' '${R}'"
expect "replaces its own table atomically" "grep -q '^delete table inet tappaas_egress' '${R}'"
expect "unresolvable webhost leaves the rules alone" "! egress nowhere.invalid '' && [[ ! -f '${R}' ]]"

echo "fixtures"
expect "fixture source accepted" "validate_declaration '$(decl 'del(.source.repo) | .source.fixture="static"')'"
expect "unknown fixture refused" "! validate_declaration '$(decl 'del(.source.repo) | .source.fixture="nope"')'"
expect "fixture name with a path refused" "! validate_declaration '$(decl 'del(.source.repo) | .source.fixture="../x"')'"

echo "mirror, inspection and uploads"
M="${WORK}/mirror"
mkdir -p "${M}/git/_fixture-static.git" "${M}/git/gone.git" "${M}/priv" "${M}/inspect" "${M}/uploads/up1" "${M}/uploads/up2" "${M}/bin"
origin() {  # origin <site> <file> <content> — a commit in that site's upstream
    local o="${M}/origins/$1"
    [[ -d "${o}" ]] || git init -q -b main "${o}"
    printf '%s' "$3" >"${o}/$2"
    git -C "${o}" add -A && git -C "${o}" -c user.email=t@t -c user.name=t commit -qm "$2" >/dev/null 2>&1
}
origin site1 index.html "<p>hi</p>"
origin bad index.html "<p>hi</p>"; origin bad x.php "<?php echo 1;"
origin okd index.html "<p>hi</p>"; origin okd x.php "<?php echo 1;"
mkdir -p "${M}/pkg/site" && echo up >"${M}/pkg/site/index.html" && tar -C "${M}/pkg" -czf "${M}/uploads/up1/20260101T000000Z-aaaaaa.tgz" site
python3 - "${M}/uploads/up2/20260101T000000Z-bbbbbb.tgz" <<'PY'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as t:
    i = tarfile.TarInfo("../escape.txt"); i.size = 1; t.addfile(i, io.BytesIO(b"x"))
PY
cat >"${M}/list" <<'EOF'
site1 https://example.invalid/site1.git main static static -
bad https://example.invalid/bad.git main static static -
okd https://example.invalid/okd.git main static static server-code-in-static
up1 upload main static static -
up2 upload main static static -
Bad_Name https://example.invalid/x.git main static static -
site2 file:///etc main static static -
EOF
printf '#!/bin/sh\n:\n' >"${M}/bin/logger"; chmod +x "${M}/bin/logger"
ln -s "${ROOT}/guest/webhost-inspect.py" "${M}/bin/webhost-inspect"; ln -s "${ROOT}/guest/webhost-ingest.py" "${M}/bin/webhost-ingest"
sed -e "s#LIST=/etc/webhost/mirrors.list#LIST=${M}/list#" -e "s#GITDIR=/srv/webhost/www/git#GITDIR=${M}/git#" \
    -e "s#PRIV=/srv/webhost/mirror#PRIV=${M}/priv#" -e "s#INSPECT=/srv/webhost/inspect#INSPECT=${M}/inspect#" \
    -e "s#UPLOADS=/srv/webhost/portal/uploads#UPLOADS=${M}/uploads#" -e "s#/usr/local/sbin/#${M}/bin/#g" \
    -e "s#-- \"\${source}\" \"\${repo}\"#-- \"${M}/origins/\${site}\" \"\${repo}\"#" \
    "${ROOT}/guest/webhost-mirror.sh" >"${M}/mirror.sh"
sed -e "s#LIST=/etc/webhost/mirrors.list#LIST=${M}/list#" -e "s#GITDIR=/srv/webhost/www/git#GITDIR=${M}/git#" \
    -e "s#INSPECT=/srv/webhost/inspect#INSPECT=${M}/inspect#" -e "s#/usr/local/sbin/#${M}/bin/#g" \
    "${ROOT}/guest/webhost-rescan.sh" >"${M}/bin/webhost-rescan"; chmod +x "${M}/bin/webhost-rescan"
run_mirror() { PATH="${M}/bin:${PATH}" bash "${M}/mirror.sh" >/dev/null 2>&1; PATH="${M}/bin:${PATH}" bash "${M}/bin/webhost-rescan" --queue >/dev/null 2>&1; }
served() { git -C "${M}/git/$1.git" rev-parse -q --verify refs/heads/main 2>/dev/null; }
run_mirror
expect "a clean site is inspected and published" "[[ -n \$(served site1) && \$(jq -r .verdict '${M}/inspect/site1.json') == pass ]]"
expect "PHP in a static site blocks the release" "[[ -z \$(served bad) && \$(jq -r '.findings[0].rule' '${M}/inspect/bad.json') == server-code-in-static ]]"
expect "an accepted finding lets the release through" "[[ -n \$(served okd) && \$(jq -r '.findings[0].level' '${M}/inspect/okd.json') == accepted ]]"
expect "an uploaded package is ingested and published" "[[ -n \$(served up1) && ! -e '${M}/uploads/up1/20260101T000000Z-aaaaaa.tgz' ]]"
expect "a hostile package is refused, nothing published" "[[ -z \$(served up2) && \$(jq -r '.findings[0].rule' '${M}/inspect/up2.json') == package-refused ]]"
expect "invalid name or non-https URL skipped" "[[ ! -e '${M}/git/Bad_Name.git' && ! -e '${M}/git/site2.git' ]]"
expect "unlisted mirror removed" "[[ ! -e '${M}/git/gone.git' ]]"
mkdir -p "${M}/tokens"; echo tok123 >"${M}/tokens/priv1"; echo bob:tok456 >"${M}/tokens/priv2"
sed -n '/^auth() {/,/^}/p' "${ROOT}/guest/webhost-mirror.sh" | sed "s#/etc/webhost/tokens/#${M}/tokens/#" >"${M}/auth.sh"
# shellcheck source=/dev/null
. "${M}/auth.sh"
auth priv1 https://git.example.org/me/site.git
expect "a deploy token becomes a header for its repository's host only" \
    "[[ \${GIT_CONFIG_KEY_0} == http.https://git.example.org/.extraHeader && \${GIT_CONFIG_VALUE_0} == 'Authorization: Basic '\$(printf x-access-token:tok123 | base64 -w0) ]]"
auth priv2 https://git.example.org/me/site.git
expect "a user:token deploy token keeps its user" "[[ \${GIT_CONFIG_VALUE_0} == 'Authorization: Basic '\$(printf bob:tok456 | base64 -w0) ]]"
auth site1 https://example.invalid/site1.git
expect "no token, no header" "[[ -z \${GIT_CONFIG_COUNT:-} ]]"
expect "fixture repos kept" "[[ -d '${M}/git/_fixture-static.git' ]]"
good="$(served site1)"; origin site1 shell.php "<?php eval(base64_decode(\$_POST['x']));"; run_mirror
expect "a later bad commit leaves the last good revision live" "[[ \$(served site1) == '${good}' && \$(jq -r .verdict '${M}/inspect/site1.json') == block ]]"

# a fake osv-scanner: one critical and one high vulnerability, two components in the SBOM
cat >"${M}/bin/osv-scanner" <<'SH'
#!/bin/sh
case "$*" in
  *cyclonedx*) while [ "$1" != --output-file ]; do shift; done
               echo '{"bomFormat":"CycloneDX","components":[{"name":"lodash"},{"name":"express"}]}' >"$2" ;;
  *) echo '{"results":[{"source":{"path":"'"$(eval echo \${$#})"'/package-lock.json"},"packages":[
       {"package":{"name":"lodash","version":"4.17.4"},"groups":[{"ids":["GHSA-crit-0001"],"max_severity":"9.8"}]},
       {"package":{"name":"express","version":"4.0.0"},"groups":[{"ids":["GHSA-high-0002"],"max_severity":"7.5"}]}]}]}' ;;
esac
SH
chmod +x "${M}/bin/osv-scanner"; export WEBHOST_OSV="${M}/bin/osv-scanner"
expect "without the scanners a live release is not scanned, and has no SBOM" \
    "[[ \$(jq -r '.scanned,.reason' '${M}/inspect/up1.vulns.json' | tr '\n' ' ') == 'false no-scanner ' && ! -e '${M}/inspect/up1.sbom.json' ]]"
mkdir -p "${M}/git/app1.git" && git init -q --bare "${M}/git/app1.git"
w="${M}/app1w"; git init -q -b main "${w}"; echo '{}' >"${w}/package-lock.json"; echo 'x' >"${w}/server.js"
git -C "${w}" add -A && git -C "${w}" -c user.email=t@t -c user.name=t commit -qm app >/dev/null && git -C "${w}" push -q "${M}/git/app1.git" main
git -C "${M}/git/app1.git" symbolic-ref HEAD refs/heads/main
printf 'app1 https://example.invalid/app1.git main node-app node -\n' >"${M}/list2"
sed "s#LIST=${M}/list#LIST=${M}/list2#" "${M}/bin/webhost-rescan" >"${M}/rescan2"
printf '#!/bin/sh\necho "$*" >>"%s/logged"\n' "${M}" >"${M}/bin/logger"
PATH="${M}/bin:${PATH}" bash "${M}/rescan2" >/dev/null 2>&1
expect "the nightly scan counts a critical and a high vulnerability in a live release" \
    "[[ \$(jq -r '[.scanned,.critical,.high,.packages] | join(\" \")' '${M}/inspect/app1.vulns.json') == 'true 1 1 2' ]]"
expect "the nightly scan writes the release's SBOM" "[[ \$(jq -r .bomFormat '${M}/inspect/app1.sbom.json') == CycloneDX ]]"
expect "a newly known critical vulnerability is logged" "grep -q 'vulnerability-found site=app1 .*ids=GHSA-crit-0001' '${M}/logged'"
: >"${M}/logged"; PATH="${M}/bin:${PATH}" bash "${M}/rescan2" >/dev/null 2>&1
expect "a critical vulnerability already known is not logged again" "! grep -q vulnerability-found '${M}/logged'"
printf 'app1 https://example.invalid/app1.git main node-app node GHSA-crit-0001\n' >"${M}/list2"
PATH="${M}/bin:${PATH}" bash "${M}/rescan2" >/dev/null 2>&1
expect "an accepted vulnerability is not counted as critical" "[[ \$(jq -r '[.critical,.accepted] | join(\" \")' '${M}/inspect/app1.vulns.json') == '0 1' ]]"
cat >"${M}/score.py" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("inspect_", sys.argv[1]).load_module()
labels = {"GHSA-a": "CRITICAL", "GHSA-b": "MODERATE"}
print(m.group_score({"ids": ["GHSA-a"], "max_severity": ""}, labels), m.group_score({"ids": ["GHSA-b"]}, labels),
      m.group_score({"ids": ["GHSA-c"]}, labels), m.group_score({"ids": ["GHSA-b"], "max_severity": "9.8"}, labels))
PY
expect "an advisory without a CVSS score takes its own rating, else counts as high, never low" \
    "[[ \$(python3 '${M}/score.py' '${ROOT}/guest/webhost-inspect.py') == \"(9.0, 'label') (4.0, 'label') (7.0, 'unknown') (9.8, 'cvss')\" ]]"
# browser libraries: a fake RetireJS database with jQuery, a medium and a critical advisory
cat >"${M}/retire.json" <<'JSON'
{"jquery": {"npmname": "jquery", "extractors": {"filecontent": ["/\\*! jQuery v(§§version§§)"], "uri": ["/(§§version§§)/jquery(\\.min)?\\.js"]},
  "vulnerabilities": [{"below": "3.5.0", "severity": "medium", "identifiers": {"CVE": ["CVE-2020-11022"], "summary": "XSS"}},
                      {"below": "1.9.0", "severity": "critical", "identifiers": {"CVE": ["CVE-0000-0001"]}}]}}
JSON
export WEBHOST_RETIRE_DB="${M}/retire.json"
t="${M}/jsrel"; mkdir -p "${t}/js"; echo '/*! jQuery v1.8.0 | (c) jQuery Foundation */' >"${t}/js/jquery.js"
echo '<script src="https://cdnjs.example/ajax/libs/jquery/3.4.1/jquery.min.js"></script>' >"${t}/index.html"
r="$(python3 "${ROOT}/guest/webhost-inspect.py" "${t}" static static -)"
expect "a vulnerable browser library warns at inspection and does not block" \
    "[[ \$(jq -r '.verdict, ([.findings[] | select(.rule == \"vulnerable-browser-library\") | .level] | unique | join(\",\"))' <<<'${r}' | tr '\n' ' ') == 'pass warn ' ]]"
expect "a browser library loaded from a CDN is recognised by its address" \
    "jq -e '[.findings[] | select(.package == \"jquery\" and .version == \"3.4.1\")] | length == 1' <<<'${r}' >/dev/null"
mkdir -p "${M}/git/js1.git" && git init -q --bare "${M}/git/js1.git"
git init -q -b main "${M}/js1w" && cp -r "${t}/." "${M}/js1w/"
git -C "${M}/js1w" add -A && git -C "${M}/js1w" -c user.email=t@t -c user.name=t commit -qm js >/dev/null && git -C "${M}/js1w" push -q "${M}/git/js1.git" main
git -C "${M}/git/js1.git" symbolic-ref HEAD refs/heads/main
printf 'js1 https://example.invalid/js1.git main static static -\n' >"${M}/list2"
: >"${M}/logged"; PATH="${M}/bin:${PATH}" bash "${M}/rescan2" >/dev/null 2>&1
expect "a static site is scanned for browser libraries; even a critical one only warns" \
    "[[ \$(jq -r '[.scanned,.critical,.high,.other,.packages] | join(\" \")' '${M}/inspect/js1.vulns.json') == 'true 0 1 2 2' ]]"
expect "a static site gets an SBOM of its browser libraries" \
    "[[ \$(jq -r '[.components[] | \"\(.name)@\(.version)\"] | sort | join(\",\")' '${M}/inspect/js1.sbom.json') == 'jquery@1.8.0,jquery@3.4.1' ]]"
expect "a browser library advisory raises no alert" "! grep -q 'vulnerability-found site=js1' '${M}/logged'"
expect "the mirror queues the scan and leaves no queue behind" "[[ -f '${M}/inspect/up1.vulns.json' && ! -e '${M}/inspect/.rescan-queue' ]]"
expect "browser library versions compare as RetireJS does" \
    "python3 -c 'import importlib.util as u; s = u.spec_from_file_location(\"i\", \"${ROOT}/guest/webhost-inspect.py\"); m = u.module_from_spec(s); s.loader.exec_module(m); assert m.at_or_above(\"3.10.0\", \"3.9.1\") and not m.at_or_above(\"3.5.0-beta1\", \"3.5.0\") and m.at_or_above(\"2.1.3\", \"2.1\")'"
u="${M}/unlisted"; mkdir -p "${u}/email" "${u}/vendor/composer" "${u}/vendor/lib/flask-2.0.1.dist-info" "${u}/js"
printf "<?php\nclass PHPMailer {\n    const VERSION = '6.4.0';\n}\n" >"${u}/email/PHPMailer.php"
echo '{"packages": [{"name": "monolog/monolog", "version": "v2.3.0"}]}' >"${u}/vendor/composer/installed.json"
printf 'Metadata-Version: 2.1\nName: flask\nVersion: 2.0.1\n' >"${u}/vendor/lib/flask-2.0.1.dist-info/METADATA"
echo '/*! Flickity PACKAGED v2.3.0 */' >"${u}/js/flickity.js"
cat >"${u}/index.html" <<'HTML'
<script src="https://cdn.jsdelivr.net/npm/@popperjs/core@2.9.2/dist/umd/popper.min.js"></script>
<script src="https://cdnjs.cloudflare.com/ajax/libs/gsap/3.5.1/gsap.min.js"></script>
<script async src="https://www.googletagmanager.com/gtag/js?id=G-TEST"></script>
HTML
WEBHOST_OSV=/nonexistent python3 "${ROOT}/guest/webhost-inspect.py" --vulns "${u}" php - "${M}/unlisted.cdx.json" >/dev/null
sb() { jq -r '[.components[] | "\(.name)@\(.version // "-") \(.properties[0].value)"] | sort | join(",")' "${M}/unlisted.cdx.json"; }
expect "a PHP library copied into the code is found by its version constant" "sb | grep -q 'phpmailer/phpmailer@6.4.0 version-in-code'"
expect "Composer's installed.json lists packages when there is no composer.lock" "sb | grep -q 'monolog/monolog@2.3.0 composer-installed'"
expect "a vendored Python package is found by its dist-info" "sb | grep -q 'flask@2.0.1 dist-info'"
expect "scripts from npm CDNs and cdnjs are listed by their address" "sb | grep -q '@popperjs/core@2.9.2 cdn-address' && sb | grep -q 'gsap@3.5.1 cdn-address'"
expect "a script's banner names it" "sb | grep -q 'Flickity@2.3.0 banner'"
expect "an outside script without a version is listed by its address" "sb | grep -q 'https://www.googletagmanager.com/gtag/js@- external-script'"
expect "the SBOM gives npm, Composer and PyPI package URLs" \
    "jq -e '[.components[].purl // empty] | (index(\"pkg:npm/%40popperjs/core@2.9.2\") != null and index(\"pkg:composer/phpmailer/phpmailer@6.4.0\") != null)' '${M}/unlisted.cdx.json' >/dev/null"
unset WEBHOST_RETIRE_DB
printf '#!/bin/sh\n:\n' >"${M}/bin/logger"; unset WEBHOST_OSV

expect "the mirror logs each inspected revision" "[[ \$(wc -l <'${M}/inspect/site1.history.jsonl') -ge 2 && -f '${M}/inspect/site1.fetched' ]]"

echo "portal token"
python3 - "${ROOT}/guest/webhost-portal.py" >"${WORK}/token.out" <<'PY'
import base64, hashlib, hmac, importlib.util, json, sys, time
spec = importlib.util.spec_from_file_location("portal", sys.argv[1]); p = importlib.util.module_from_spec(spec); spec.loader.exec_module(p)
key = {"secret": "s3cret", "client_id": "cid", "slug": "webhost-gate"}
def tok(body, alg="HS256", secret="s3cret"):
    e = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).rstrip(b"=").decode()
    h, b = e({"alg": alg, "typ": "JWT"}), e(body)
    s = base64.urlsafe_b64encode(hmac.new(secret.encode(), f"{h}.{b}".encode(), hashlib.sha256).digest()).rstrip(b"=").decode()
    return f"{h}.{b}.{s}"
now = time.time()
good = {"aud": "cid", "iss": "https://auth.example/application/o/webhost-gate/", "exp": now + 300, "preferred_username": "ann", "groups": ["webhost"]}
cases = {
  "valid": tok(good),
  "wrong-secret": tok(good, secret="nope"),
  "alg-none": tok(good, alg="none"),
  "other-audience": tok(dict(good, aud="x")),
  "other-issuer": tok(dict(good, iss="https://auth.example/application/o/other/")),
  "expired": tok(dict(good, exp=now - 3600)),
}
for name, t in cases.items():
    claims, why = p.verify_token(t, key, now)
    print(name, "ok" if claims and claims["user"] == "ann" else "refused")
PY
expect "a valid gate token is accepted" "grep -qx 'valid ok' '${WORK}/token.out'"
for c in wrong-secret alg-none other-audience other-issuer expired; do
    expect "a token with ${c} is refused" "grep -qx '${c} refused' '${WORK}/token.out'"
done

echo "portal pages"
python3 - "${ROOT}/guest/webhost-portal.py" "${WORK}/portal" >"${WORK}/pages.out" <<'PY'
import importlib.util, json, os, sys
root = sys.argv[2]
os.makedirs(f"{root}/portal/requests"); os.makedirs(f"{root}/portal/tokens"); os.makedirs(f"{root}/inspect")
os.environ.update(WEBHOST_PORTAL_DATA=f"{root}/portal", WEBHOST_INSPECT=f"{root}/inspect")
spec = importlib.util.spec_from_file_location("portal", sys.argv[1]); p = importlib.util.module_from_spec(spec); spec.loader.exec_module(p)
class Srv: conf = {"base_domain": "x.dk", "templates": [{"name": "lamp", "runtime": "php", "summary": "s", "guide": [{"group": "Database", "items": ["`DB_HOST`"]}, "flat <b>"]}]}
got = {}
h = p.Portal.__new__(p.Portal); h.server = Srv
h.send = lambda code, body, *a, **k: got.update(code=code, body=body, headers=k.get("headers", {}))
ann = {"user": "ann", "groups": ["webhost"], "admin": False, "csrf": "c"}
bob = dict(ann, user="bob")
root_admin = {"user": "root", "groups": ["installer"], "admin": True, "csrf": "c"}
def req(rid, **kw):
    r = dict({"id": rid, "kind": "create", "user": "ann", "groups": ["webhost"], "site": "demo", "template": "lamp", "runtime": "php", "domain": "demo.x.dk",
              "status": "failed", "message": "<script>boom", "source": {"repo": "https://x.example/a.git", "ref": "main"}}, **kw)
    json.dump(r, open(f"{root}/portal/requests/{rid}.json", "w"))
def check(name, ok): print(name, "ok" if ok else "bad")
A, B, C = "20260101T000000Z-aaaaaa", "20260101T000000Z-bbbbbb", "20260101T000000Z-cccccc"
req(A); req(B, site="tok", token=True); req(C, site="live", status="live")
h.request_page(ann, A)
check("failed-escapes-message", "<script>boom" not in got["body"] and "&lt;script&gt;boom" in got["body"])
check("failed-shows-log-path", "webhost-demo-create.log" in got["body"])
check("failed-offers-post-retry", f"/requests/{A}/retry" in got["body"])
h.request_page(ann, B)
check("token-retry-goes-to-form", f"/new?from={B}" in got["body"] and f"/requests/{B}/retry" not in got["body"])
h.retry(bob, A); check("retry-needs-owner", got["code"] == 404)
h.retry(ann, C); check("retry-only-when-failed", got["code"] == 409)
h.redirect = lambda to: got.update(code=303, to=to)
h.retry(ann, B); check("retry-with-token-keeps-no-secret", got["to"] == f"/new?from={B}")
h.retry(root_admin, A); new = got["to"].rsplit("/", 1)[1]
check("retry-keeps-owner", json.load(open(f"{root}/portal/requests/{new}.json"))["user"] == "ann")
h.retry(root_admin, A); check("retry-refuses-while-running", got["code"] == 409)
h.send = lambda code, body, *a, **k: got.update(code=code, body=body)
h.new(ann, query={"from": [A]}); check("form-prefills-from-request", 'value="demo"' in got["body"])
h.new(bob, query={"from": [A]}); check("form-prefill-needs-owner", 'value="demo"' not in got["body"])
h.new(ann, query={"from": ["../x"]}); check("form-prefill-checks-id", got["code"] == 200)
rows = [{"rev": "abcdef1234567890", "checked": "2026-01-01T00:00:00Z", "verdict": "block"}, {"rev": "<i>", "checked": "2026-01-02T00:00:00Z", "verdict": "pass"}]
open(f"{root}/inspect/demo.history.jsonl", "w").writelines(json.dumps(x) + chr(10) for x in rows)
pl = p.pull_log("demo"); check("pulls-newest-first-escaped", pl.index("2026-01-02") < pl.index("2026-01-01") and "abcdef123456" in pl and "<i>" not in pl)
check("pulls-empty-is-fine", "Nothing yet" in p.pull_log("none"))
g = p.guide_block(Srv.conf, "lamp"); check("guide-grouped-and-flat", "<h3>Database</h3>" in g and "<code>DB_HOST</code>" in g and "flat &lt;b&gt;" in g)
PY
for c in pulls-newest-first-escaped pulls-empty-is-fine failed-escapes-message failed-shows-log-path failed-offers-post-retry token-retry-goes-to-form retry-needs-owner retry-only-when-failed retry-with-token-keeps-no-secret retry-keeps-owner retry-refuses-while-running form-prefills-from-request form-prefill-needs-owner form-prefill-checks-id guide-grouped-and-flat; do
    expect "portal: ${c}" "grep -qx '${c} ok' '${WORK}/pages.out'"
done

# One file per page area: each prints "<name> ok|FAIL" lines and exits non-zero on a failure.
echo "wordpress: file changes from wp-admin"
WPF="${WORK}/wpf"; mkdir -p "${WPF}/www/wp-content"
got="$(ROOT="${ROOT}" WPF="${WPF}" bash -c '
    # shellcheck source=/dev/null
    . "${ROOT}/runtimes/php/_php.sh"
    APP=wordpress; NODE=n; VMID=1; WANT=""
    opt() { echo "${WANT:-$2}"; }
    pct_exec_script() { shift 2; sed "s#/srv/site/data/www#${WPF}/www#g" | bash -s -- "$@"; }
    f="${WPF}/www/wp-content/mu-plugins/webhost-file-mods.php"
    php_wp_file_mods; [[ -f "${f}" ]] && grep -q "define(.DISALLOW_FILE_MODS., true)" "${f}" && printf locked
    WANT=true php_wp_file_mods; [[ -e "${f}" ]] || printf " allowed"
    APP=lamp php_wp_file_mods; [[ -e "${f}" ]] || printf " other-apps-untouched"
' 2>&1)"
expect "WordPress sites refuse plugin, theme and core changes from wp-admin unless options.wpFileMods allows them" "[[ '${got}' == 'locked allowed other-apps-untouched' ]]"
expect "webhost's own WordPress updates run past the lock" "grep -q \"\-\-exec=define('DISALLOW_FILE_MODS', false);\" '${ROOT}/runtimes/php/update.sh' && grep -qx php_wp_file_mods '${ROOT}/runtimes/php/update.sh'"
expect "a new WordPress site is locked from its install" "grep -qx php_wp_file_mods '${ROOT}/runtimes/php/install.sh'"

echo "portal: who asks is looked up, not believed"
mkdir -p "${WORK}/akhome"; printf 'url=https://ak.invalid\ntoken=t\n' >"${WORK}/akhome/.authentik-credentials.txt"
got="$(HOME="${WORK}/akhome" ROOT="${ROOT}" bash -c '
    # shellcheck source=/dev/null
    . "${ROOT}/lib/portal.sh"
    unset WEBHOST_TEST_IDENTITIES
    curl() { echo "{\"results\": [{\"username\": \"ann\", \"is_active\": true, \"groups_obj\": [{\"name\": \"webhost\"}]},
        {\"username\": \"anna\", \"is_active\": true, \"groups_obj\": [{\"name\": \"installer\"}]},
        {\"username\": \"old\", \"is_active\": false, \"groups_obj\": [{\"name\": \"installer\"}]}]}"; }
    for u in ann old "a b" ""; do g="$(portal_user_groups "$u")"; printf "%s:%s " "$?" "$g"; done
    curl() { return 7; }; portal_user_groups ann; printf "%s" "$?"
' 2>/dev/null)"
expect "a user's groups are Authentik's, for exactly that active user; anyone else is unknown; Authentik down is not a no" \
    "[[ '${got}' == '0:[\"webhost\"] 2: 2: 2: 1' ]]"

echo "portal: the site state is the guest's real one"
PS="${WORK}/pstate"; mkdir -p "${PS}"
for x in a:6390:true b:6391:true c:6392:false d:6393:false; do
    IFS=: read -r n id f <<<"${x}"; printf '{"vmid": %s, "suspended": %s}\n' "${id}" "${f}" >"${PS}/${n}.json"
done
got="$(PS="${PS}" ROOT="${ROOT}" bash -c '
    # shellcheck source=/dev/null
    . "${ROOT}/lib/portal.sh"
    WEBHOST_CONFIG_DIR="${PS}"
    declared_sites() { printf "a\nb\nc\nd\n"; }
    site_entry() { jq -n --arg n "$1" "{name: \$n, template: \"static\", runtime: \"static\", public: {domain: \"x\"}}"; }
    portal_default_environment() { echo main; }
    portal_guest_status() { echo "{\"6390\": \"running\", \"6391\": \"stopped\", \"6392\": \"stopped\", \"6393\": \"running\"}"; }
    portal_sites | jq -r ".[] | .name + \"=\" + .state + (if .recorded_suspended then \"+marked\" else \"\" end)" | tr "\n" " "
' 2>/dev/null)"
expect "started outside resume: live and marked; suspended; stopped; live" "[[ '${got}' == 'a=live+marked b=suspended c=stopped d=live ' ]]"

for t in "${ROOT}"/tests/portal/test_*.py; do
    [[ -e "${t}" ]] || continue
    expect "portal pages: $(basename "${t}")" "python3 '${t}' >'${WORK}/$(basename "${t}").out' 2>&1 || { cat '${WORK}/$(basename "${t}").out' >&2; false; }"
done

echo "portal settings request"
MGR="${ROOT}/manager/webhost-manager/webhost-manager"
(
    S="${WORK}/settings"; mkdir -p "${S}/logs"
    HM_DECL="${S}/decl.json"; HM_SCHEMA="${ROOT}/manager/webhost-manager/schema.json"; WEBHOST_ROOT="${ROOT}"
    eval "$(sed -n '/^hm_name_clashes() /p; /^hm_findings() /p; /^hm_write() {/,/^}/p; /^hm_get() /p' "${MGR}")"
    # shellcheck source=../lib/portal.sh
    . "${ROOT}/lib/portal.sh"
    req_set() { printf '%s|%s\n' "$2" "$3" >"${S}/status"; }
    backup-manager() { :; }; portal_log() { :; }; portal_push_conf() { :; }; declared_sites() { :; }; analytics_sync() { :; }; portal_crawler_stats() { :; }
    portal_webhost_settings_t() { # <groups json> <settings json>
        jq -n -c --argjson g "$1" --argjson s "$2" '{kind: "webhost-settings", user: "u", groups: $g, settings: $s}'
    }
    run() { rm -f "${S}/status"; cp "${ROOT}/webhost-manager.json" "${HM_DECL}"; portal_webhost_settings x "$(portal_webhost_settings_t "$1" "$2")" 2>/dev/null; cat "${S}/status"; }
    LOGS="${S}/logs"
    # the function writes its log under /home/tappaas/logs: point it at the scratch folder
    eval "$(declare -f portal_webhost_settings | sed "s#/home/tappaas/logs#${LOGS}#")"
    r="$(run '["webhost"]' '{"siteLimit": 50}')"
    echo "non-admin|${r%%|*}|$(jq -r .portal.siteLimit "${HM_DECL}")" >"${S}/o1"
    r="$(run '["installer"]' '{"siteLimit": 500}')"; echo "range|${r%%|*}|${r#*|}|$(jq -r .portal.siteLimit "${HM_DECL}")" >"${S}/o2"
    r="$(run '["installer"]' '{"maxUploadMb": 5}')"; echo "upload|${r%%|*}" >"${S}/o3"
    r="$(run '["installer"]' '{"crawlers": "everything"}')"; echo "enum|${r%%|*}" >"${S}/o4"
    r="$(run '["installer"]' '{"evil": 1}')"; echo "unknown|${r%%|*}|${r#*|}" >"${S}/o5"
    r="$(run '["installer"]' '{"siteLimit": 25, "maxUploadMb": 300, "snapshotRefresh": 12, "archiveUnlisted": true, "analytics": true, "crawlers": "no-ai"}')"
    echo "valid|${r%%|*}|$(jq -c '[.portal, .snapshotRefresh, .archiveUnlisted, .siteDefaults]' "${HM_DECL}")" >"${S}/o6"
    run '["installer"]' '{"analytics": true}' >/dev/null
    r="$(run '["installer"]' '{"siteBackups": "9y", "deletedSiteBackups": 14, "analyticsMonths": 13, "siteLogDays": 3}')"
    echo "ret|${r%%|*}|$(jq -c .retention "${HM_DECL}")" >"${S}/o9"
    for bad in '{"siteBackups": "3d"}' '{"siteBackups": "11y"}' '{"siteBackups": "forever"}' '{"deletedSiteBackups": 0}' '{"analyticsMonths": 61}' '{"siteLogDays": 31}' '{"analyticsMonths": 1.5}'; do
        r="$(run '["installer"]' "${bad}")"; echo "${r%%|*}"
    done >"${S}/o10"
    r="$(run '["installer"]' '{"siteBackups": "5w"}')"; echo "${r%%|*}" >"${S}/o11"
    r="$(run '["installer"]' '{"siteBackups": ""}')"; echo "${r%%|*}|$(jq -c '.retention | has("siteBackups")' "${HM_DECL}")" >"${S}/o12"
    portal_webhost_settings x "$(portal_webhost_settings_t '["installer"]' '{"analytics": false, "crawlers": "allow"}')" 2>/dev/null
    echo "reset|$(jq -c '.siteDefaults' "${HM_DECL}")" >"${S}/o7"
    run '["installer"]' '{"siteLimit": 30}' >/dev/null; before="$(jq -c . "${HM_DECL}")"
    hm_write() { return 1; }
    portal_webhost_settings x "$(portal_webhost_settings_t '["installer"]' '{"siteLimit": 40}')" 2>/dev/null
    echo "invalid|${before}|$(jq -c . "${HM_DECL}")|$(cat "${S}/status")" >"${S}/o8"
)
expect "settings: a non-installer is refused, nothing written" "[[ \$(cat '${WORK}/settings/o1') == 'non-admin|rejected|10' ]]"
expect "settings: a site limit out of range is refused" "[[ \$(cat '${WORK}/settings/o2') == 'range|rejected|Sites per owner must be a whole number from 1 to 100.|10' ]]"
expect "settings: an upload limit out of range is refused" "[[ \$(cat '${WORK}/settings/o3') == 'upload|rejected' ]]"
expect "settings: an unknown crawler policy is refused" "[[ \$(cat '${WORK}/settings/o4') == 'enum|rejected' ]]"
expect "settings: an unknown field is refused" "[[ \$(cat '${WORK}/settings/o5') == 'unknown|rejected|Unknown setting evil.' ]]"
expect "settings: a valid change is written to the declaration" "[[ \$(cat '${WORK}/settings/o6') == 'valid|done|[{\"siteLimit\":25,\"maxUploadMb\":300},12,true,{\"options\":{\"analytics\":true,\"crawlers\":\"no-ai\"}}]' ]]"
expect "settings: defaults set back leave no empty options" "[[ \$(cat '${WORK}/settings/o7') == 'reset|{}' ]]"
expect "settings: retention values are written" "[[ \$(cat '${WORK}/settings/o9') == 'ret|done|{\"prune\":true,\"deletedSiteBackups\":14,\"analyticsMonths\":13,\"siteLogDays\":3,\"siteBackups\":\"9y\"}' ]]"
expect "settings: out-of-range retention values are refused" "[[ \$(sort -u '${WORK}/settings/o10') == rejected ]] && [[ \$(wc -l <'${WORK}/settings/o10') -eq 7 ]]"
expect "settings: a backup period is accepted and a clear removes it" "[[ \$(cat '${WORK}/settings/o11') == done && \$(cat '${WORK}/settings/o12') == 'done|false' ]]"
IFS='|' read -r _ before after st _ <"${WORK}/settings/o8"
expect "settings: a declaration that does not validate is left as it was and refused" "[[ '${before}' == '${after}' && '${st}' == rejected ]]"

echo "backup clean-up"
(
    S="${WORK}/bk"; mkdir -p "${S}/fx" "${WORK}/webhost-deleted"
    HM_DECL="${S}/decl.json"; WEBHOST_ROOT="${ROOT}"; WEBHOST_NODE=n1; WEBHOST_DELETED="${WORK}/webhost-deleted"
    NOW=1800000000; BACKUPS_NOW="${NOW}"; BACKUPS_CACHE="${S}/cache.json"; WEBHOST_BACKUP_STORE=st
    # shellcheck source=../lib/backups.sh
    . "${ROOT}/lib/backups.sh"
    # shellcheck source=../lib/portal.sh
    . "${ROOT}/lib/portal.sh"
    MGR="${ROOT}/manager/webhost-manager/webhost-manager"
    eval "$(sed -n '/^cmd_backups_prune() {/,/^}/p' "${MGR}")"
    day=86400
    vol() { echo "st:backup/ct/$1/$(date -u -d "@$2" +%Y-%m-%dT%H:%M:%SZ)"; }
    fx() { # <vmid> <age days>... : the guest's backups, as site_backups prints them
        local v="$1" a; shift
        for a in "$@"; do jq -n -c --arg id "$(vol "${v}" $((NOW - a * day)))" --argjson t $((NOW - a * day)) '{volid: $id, time: $t, size: 1073741824}'; done | jq -sc 'sort_by(-.time)' >"${S}/fx/${v}.json"
    }
    fx 6301 1 10 40 50 100; fx 6302 400; fx 6303 2 3; fx 7000 5000 6000; fx 110 5000 6000; fx 6310 41 42 43; fx 6311 1; fx 6312 100; fx 6320 400 500
    echo '{"vmid": 6301}' >"${WORK}/shop.json"; echo '{"vmid": 6302}' >"${WORK}/blog.json"; echo '{"vmid": 6303}' >"${WORK}/canary-php.json"; echo '{"vmid": 7000}' >"${WORK}/rogue.json"
    rec() { jq -n -c --arg n "$1" --argjson v "$2" --arg t "$(date -u -d "@$((NOW - $3 * day))" +%FT%TZ)" '{entry: {name: $n}, vmid: $v, deleted: $t}' >"${WEBHOST_DELETED}/$1.json"; }
    rec old 6310 40; rec fresh 6311 5; rec busy 6312 60; rec reused 6301 60; rec outside 7777 90; rec late 6320 40
    echo '[110, 6312, 6320]' >"${S}/cluster.json"
    declared_sites() { printf '%s\n' shop blog rogue; }
    site_backups() { cat "${S}/fx/$1.json" 2>/dev/null || echo '[]'; }
    backup_store() { echo st; }
    backup-manager() { case "$1" in resolve) echo '{"retention": "7y"}' ;; purge) echo "$*" >>"${S}/purges" ;; esac; }
    logger() { echo "$*" >>"${S}/journal"; }
    ssh() { case "$*" in *"pvesm free"*) echo "$*" | sed -E "s/.*pvesm free '([^']+)'.*/\1/" >>"${S}/freed" ;; *"cluster/resources"*) jq -c '[.[] | {vmid: .}]' "${S}/cluster.json" ;; esac; }
    mirrors_sync() { :; }
    printf '{"retention": {"siteBackups": "5w", "deletedSiteBackups": 30}}' >"${HM_DECL}"
    {
        for p in 5w 3m 1y 14d 400d; do backups_period_days "${p}"; done | tr '\n' ' '
        for p in 0d 5x "" 5 w 99999d -3w; do backups_period_days "${p}" >/dev/null 2>&1 && echo "bad:${p}"; done
    } >"${S}/o1"
    plan="$(backups_plan)"
    jq -r '[.[] | select(.action == "delete") | "\(.vmid):\(.age_days)"] | join(",")' <<<"${plan}" >"${S}/o2"
    jq -r '[.[] | select(.action == "delete") | .vmid] | unique | join(",")' <<<"${plan}" >"${S}/o3"
    jq -r '[.[] | select(.action == "purge") | .site] | sort | join(",")' <<<"${plan}" >"${S}/o4"
    # prune off: preview only
    printf '{"retention": {"siteBackups": "5w", "deletedSiteBackups": 30, "prune": false}}' >"${HM_DECL}"
    OPT_APPLY=1 OPT_JSON=1 cmd_backups_prune >"${S}/o5.json" 2>/dev/null
    echo "$(jq -c '[.prune, .applied]' "${S}/o5.json")|$(cat "${S}/freed" 2>/dev/null | wc -l)|$(cat "${S}/purges" 2>/dev/null | wc -l)" >"${S}/o5"
    # the declaration's period, else the backup policy's
    printf '{"retention": {"deletedSiteBackups": 30}}' >"${HM_DECL}"
    backups_plan | jq -r '[.[] | select(.action == "delete")] | length' >"${S}/o6"
    printf '{"retention": {"siteBackups": "5w", "deletedSiteBackups": 30}}' >"${HM_DECL}"
    # apply
    OPT_APPLY=1 OPT_JSON=0 cmd_backups_prune >"${S}/o7.txt" 2>/dev/null
    sort "${S}/freed" | tr '\n' ' ' >"${S}/o7"
    cat "${S}/purges" >"${S}/o8"; ls "${WEBHOST_DELETED}" | tr '\n' ' ' >>"${S}/o8"
    grep -c "^-t tappaas-webhost -p user.notice backup-pruned site=shop vmid=6301 volid=st:backup/ct/6301/.* age=[0-9]*d$" "${S}/journal" >"${S}/o9"
    # a hand-made plan is checked again
    : >"${S}/freed"
    newest="$(jq -r '.[0].volid' "${S}/fx/6301.json")"; other="$(jq -r '.[2].volid' "${S}/fx/6302.json" 2>/dev/null || true)"; only="$(jq -r '.[0].volid' "${S}/fx/6302.json")"
    a() { jq -c -n --arg s "$1" --argjson v "$2" --arg o "$3" '[{action: "delete", site: $s, vmid: $v, volid: $o}]'; }
    { backups_apply "$(a shop 6301 "${newest}")"; backups_apply "$(a blog 6302 "${only}")"
      backups_apply "$(a rogue 7000 "$(jq -r '.[1].volid' "${S}/fx/7000.json")")"; backups_apply "$(a x 110 "$(jq -r '.[1].volid' "${S}/fx/110.json")")"
      backups_apply "$(a shop 6301 "$(jq -r '.[2].volid' "${S}/fx/6320.json")")"; backups_apply "$(a shop 6301 "other:backup/ct/6301/2026-01-01T00:00:00Z")"
      backups_apply "$(a shop 6301 "$(jq -r '.[3].volid' "${S}/fx/6301.json")")"; } >/dev/null 2>&1
    wc -l <"${S}/freed" >"${S}/o10"
    # a purge needs its record, its window and a free VMID
    : >"${S}/purges"; rec old 6310 40; rec busy 6312 60; rec fresh 6311 5
    pa() { jq -c -n --arg s "$1" --argjson v "$2" '[{action: "purge", site: $s, vmid: $v}]'; }
    { backups_apply "$(pa busy 6312)"; backups_apply "$(pa fresh 6311)"; backups_apply "$(pa nosuch 6310)"; backups_apply "$(pa old 6311)"; } >/dev/null 2>&1
    wc -l <"${S}/purges" >"${S}/o11"
    # a canary whose backups are off keeps none
    echo '{"vmid": 6303, "backup": {"enabled": false}}' >"${WORK}/canary-php.json"; : >"${S}/freed"
    backups_plan | jq -r '([.[] | select(.vmid == 6303) | .reason] | unique | join(",")) + ":" + ([.[] | select(.vmid == 6303)] | length | tostring)' >"${S}/o16"
    backups_apply "$(a canary-php 6303 "$(jq -r '.[0].volid' "${S}/fx/6303.json")")" >/dev/null 2>&1; wc -l <"${S}/freed" >"${S}/o17"
    echo '{"vmid": 6303}' >"${WORK}/canary-php.json"
    # the portal's request
    export -f vol; req_set() { printf '%s|%s\n' "$2" "$3" >"${S}/status"; }; portal_log() { :; }; portal_backups() { :; }
    site_entry() { [[ "$1" == shop ]] && echo '{"name": "shop"}'; true; }
    eval "$(declare -f portal_backup_delete | sed "s#/home/tappaas/logs#${S}#")"
    del() { : >"${S}/freed"; rm -f "${S}/status"; portal_backup_delete r "$(jq -c -n --argjson g "$1" --arg s shop --arg o "$2" '{kind: "backup-delete", user: "u", groups: $g, site: $s, volid: $o}')" 2>/dev/null; echo "$(cat "${S}/status")|$(wc -l <"${S}/freed")"; }
    old1="$(jq -r '.[1].volid' "${S}/fx/6301.json")"
    echo "$(del '["webhost"]' "${old1}")" >"${S}/o12"
    echo "$(del '["installer"]' "${newest}")" >"${S}/o13"
    echo "$(del '["installer"]' "$(jq -r '.[0].volid' "${S}/fx/6302.json")")" >"${S}/o14"
    echo "$(del '["installer"]' "${old1}")" >"${S}/o15"
)
expect "backups: a canary with backups off has all its backups planned for deletion" "[[ \$(cat '${WORK}/bk/o16') == 'canaries are not backed up:2' ]]"
expect "backups: and its newest one can go too" "[[ \$(cat '${WORK}/bk/o17') == 1 ]]"
expect "backups: every update reconciles the backup job after the canaries" "grep -q 'backup-manager reconcile --apply' '${ROOT}/install.sh'"
expect "backups: every update turns a canary's backups off" "grep -A1 'canary_ensure \"\${rt}\"' '${ROOT}/install.sh' | grep -q 'canary_no_backup \"canary-\${rt}\"'"
# canary_no_backup against a platform that takes a reason for a backup that is off, and one that does not.
(
    C="${WORK}/cnb"; mkdir -p "${C}"
    info() { :; }; warn() { :; }
    eval "$(sed -n '/^canary_no_backup() {/,/^}/p' "${ROOT}/install.sh" | sed "s#/home/tappaas/logs#${C}#; s#\${WEBHOST_CONFIG_DIR}#${C}#")"
    health-manager() { echo "$1" >>"${C}/health"; }
    backup-manager() {
        [[ "$1" == modify ]] || return 0
        [[ "$*" != *--reason* ]] || { [[ -n "${TAKES_REASON}" ]] || return 1; }
        jq --arg r "$([[ "$*" == *--reason* ]] && echo "${*: -1}")" '.backup = {enabled: false} + (if $r != "" then {reason: $r} else {} end)' "${C}/$2.json" >"${C}/t" && mv "${C}/t" "${C}/$2.json"
    }
    run() { echo '{"vmid": 6303}' >"${C}/canary-php.json"; : >"${C}/health"; TAKES_REASON="$1" canary_no_backup canary-php; TAKES_REASON="$1" canary_no_backup canary-php; }
    run 1; jq -r '(.backup.enabled | tostring) + " " + (.backup.reason // "")' "${C}/canary-php.json" >"${C}/o1"; tr '\n' ' ' <"${C}/health" >"${C}/o2"
    run ""; jq -r '(.backup.enabled | tostring) + " " + (.backup.reason // "")' "${C}/canary-php.json" >"${C}/o3"; tr '\n' ' ' <"${C}/health" >"${C}/o4"
)
expect "backups: a canary's config says why it is not backed up" "[[ \$(cat '${WORK}/cnb/o1') == 'false a webhost canary:'* ]]"
expect "backups: and its old acknowledgement is lifted, once" "[[ \$(cat '${WORK}/cnb/o2') == 'unack ' ]]"
expect "backups: a platform that takes no reason still turns the backup off" "[[ \$(cat '${WORK}/cnb/o3') == 'false ' ]]"
expect "backups: and has the canary acknowledged on every update" "[[ \$(cat '${WORK}/cnb/o4') == 'ack ack ' ]]"
expect "backups: periods parse as days (m = 30, y = 365) and junk is refused" "[[ \$(cat '${WORK}/bk/o1') == '35 90 365 14 400 ' ]]"
expect "backups: the plan deletes expired backups and keeps the newest ones" "[[ \$(cat '${WORK}/bk/o2') == '6301:40,6301:50,6301:100' ]]"
expect "backups: a site whose only backup is expired keeps it" "! grep -q 6302 '${WORK}/bk/o3'"
expect "backups: the plan never names a VMID outside the range or a foreign guest" "[[ \$(cat '${WORK}/bk/o3') == 6301 ]]"
expect "backups: a deleted site is purged only after its window, with its VMID free" "[[ \$(cat '${WORK}/bk/o4') == old ]]"
expect "backups: prune off only previews" "[[ \$(cat '${WORK}/bk/o5') == '[false,false]|0|0' ]]"
expect "backups: without a declared period the backup policy decides" "[[ \$(cat '${WORK}/bk/o6') == 0 ]]"
expect "backups: apply frees exactly the planned backups, over pvesm" "[[ \$(cat '${WORK}/bk/o7') =~ ^(st:backup/ct/6301/[0-9TZ:-]+\ ){3}\$ ]]"
expect "backups: apply purges the deleted site and drops its record" "[[ \$(tr '\\n' ' ' <'${WORK}/bk/o8') == 'purge 6310 --yes busy.json fresh.json late.json outside.json reused.json ' ]]"
expect "backups: every deletion is logged with site, VMID, volume and age" "[[ \$(cat '${WORK}/bk/o9') -eq 3 ]]"
expect "backups: apply refuses the newest, foreign VMIDs, other storage and mismatched volumes" "[[ \$(tr -d ' ' <'${WORK}/bk/o10') -eq 1 ]]"
expect "backups: a purge is refused without record, window or a free VMID" "[[ \$(tr -d ' ' <'${WORK}/bk/o11') -eq 0 ]]"
expect "backup-delete: refused for an owner" "[[ \$(cat '${WORK}/bk/o12') == 'rejected|Only an installer may delete a backup.|0' ]]"
expect "backup-delete: refused for the newest backup" "[[ \$(cat '${WORK}/bk/o13') == 'rejected|The newest backup of shop is always kept.|0' ]]"
expect "backup-delete: refused for another site's volume" "[[ \$(cat '${WORK}/bk/o14') == 'rejected|Unknown backup.|0' ]]"
expect "backup-delete: an installer deletes an older backup" "[[ \$(cat '${WORK}/bk/o15') == 'done|The backup is deleted.|1' ]]"

echo "crawlers"
if bash "${ROOT}/tests/crawlers.sh" >"${WORK}/crawlers.out" 2>&1; then ok "crawler list, rules and statistics ($(tail -n 1 "${WORK}/crawlers.out"))"; else bad "crawler list, rules and statistics"; grep FAIL "${WORK}/crawlers.out" | head -5; fi

echo "environments"
(
    S="${WORK}/envs"; mkdir -p "${S}/logs" "${WORK}/environments"
    HM_DECL="${S}/decl.json"; HM_SCHEMA="${ROOT}/manager/webhost-manager/schema.json"; WEBHOST_ROOT="${ROOT}"
    eval "$(sed -n '/^hm_name_clashes() /p; /^hm_findings() /p; /^hm_write() {/,/^}/p; /^hm_get() /p' "${MGR}")"
    # shellcheck source=../lib/portal.sh
    . "${ROOT}/lib/portal.sh"
    jq -n '{name: "main", displayName: "Main", domains: {primary: "example.com", aliases: ["example.net"], dnsMode: "wildcard"}}' >"${WORK}/environments/main.json"
    jq -n '{name: "labs", displayName: "Labs", domains: {primary: "example.org"}}' >"${WORK}/environments/labs.json"
    jq -n '{name: "mgmt", displayName: "Mgmt"}' >"${WORK}/environments/mgmt.json"
    jq -n '{defaultEnvironment: "main"}' >"${WORK}/site.json"
    cp "${ROOT}/webhost-manager.json" "${HM_DECL}"
    jq '.environments = {labs: {groups: ["staff"]}}' "${HM_DECL}" >"${S}/d" && cp "${S}/d" "${HM_DECL}"
    addr() { # <environment> <domain> <groups json>
        portal_address "$(jq -n -c --arg e "$1" --arg d "$2" --argjson g "$3" '{environment: $e, domain: $d, groups: $g}')" | jq -r '.error // .environment'
    }
    {
        echo "list|$(portal_environments | jq -c 'map(.name)')|$(portal_environments | jq -c 'map(select(.default).name)')|$(portal_environments | jq -c '.[] | select(.name == "labs").groups')"
        echo "under|$(addr main shop.example.com '["webhost"]')|$(addr main shop.example.net '["webhost"]')|$(addr main example.com '["webhost"]')"
        echo "own|$(addr main www.bakery.example '["webhost"]')|$(addr labs www.bakery.example '["staff"]')"
        echo "group|$(addr labs shop.example.org '["webhost"]')|$(addr labs shop.example.org '["staff"]')|$(addr labs shop.example.org '["installer"]')"
        echo "other-env|$(addr main shop.example.org '["webhost"]')"
        echo "own-under-other|$(addr labs www.example.net '["staff"]')|$(addr main a.example.org '["staff"]')"
        echo "deep|$(addr main a.b.example.com '["webhost"]')"
        echo "unknown|$(addr nope x.example.com '["webhost"]')|$(addr mgmt x.example.com '["installer"]')"
        echo "default|$(addr '' shop.example.org '["staff"]')|$(addr '' www.bakery.example '["webhost"]')"
    } >"${S}/o"
    run() { rm -f "${S}/status"; cp "${S}/d" "${HM_DECL}" 2>/dev/null; portal_webhost_settings x "$(jq -n -c --argjson g "$1" --argjson s "$2" '{kind: "webhost-settings", user: "u", groups: $g, settings: $s}')" 2>/dev/null; cat "${S}/status"; }
    req_set() { printf '%s|%s\n' "$2" "$3" >"${S}/status"; }
    portal_log() { :; }; portal_push_conf() { :; }; declared_sites() { :; }
    eval "$(declare -f portal_webhost_settings | sed "s#/home/tappaas/logs#${S}/logs#")"
    cp "${HM_DECL}" "${S}/d"
    r="$(run '["installer"]' '{"environments": {"main": ["ops", "staff"], "labs": []}}')"
    echo "set|${r%%|*}|$(jq -c .environments "${HM_DECL}")" >"${S}/o2"
    for bad in '{"environments": {"nope": ["a"]}}' '{"environments": {"mgmt": ["a"]}}' '{"environments": {"main": ["a b"]}}' '{"environments": {"main": "staff"}}'; do
        r="$(run '["installer"]' "${bad}")"; echo "${r%%|*}"
    done >"${S}/o3"
    r="$(run '["webhost"]' '{"environments": {"main": ["x"]}}')"; echo "${r%%|*}" >"${S}/o4"
)
expect "environments: those with domains are listed, the default marked, groups attached" "[[ \$(sed -n 1p '${WORK}/envs/o') == 'list|[\"labs\",\"main\"]|[\"main\"]|[\"staff\"]'  || \$(sed -n 1p '${WORK}/envs/o') == 'list|[\"main\",\"labs\"]|[\"main\"]|[\"staff\"]' ]]"
expect "environments: a name under the primary or an alias, or the domain itself, is accepted" "[[ \$(sed -n 2p '${WORK}/envs/o') == 'under|main|main|main' ]]"
expect "environments: an own domain outside every environment is accepted" "[[ \$(sed -n 3p '${WORK}/envs/o') == 'own|main|labs' ]]"
expect "environments: group access decides, installers always may" "[[ \$(sed -n 4p '${WORK}/envs/o') == 'group|You may not create sites in Labs.|labs|labs' ]]"
expect "environments: a domain of another environment is refused for this one" "sed -n 5p '${WORK}/envs/o' | grep -q 'belongs to Labs'"
expect "environments: an own domain under another environment's domain is refused" "sed -n 6p '${WORK}/envs/o' | grep -q 'belongs to Main.*belongs to Labs'"
expect "environments: a deeper name under an environment domain is refused" "sed -n 7p '${WORK}/envs/o' | grep -q 'one name directly under'"
expect "environments: an unknown or domain-less environment is refused" "[[ \$(sed -n 8p '${WORK}/envs/o') == 'unknown|Unknown environment nope.|Unknown environment mgmt.' ]]"
expect "environments: without one, the domain's environment (else the default) is used" "[[ \$(sed -n 9p '${WORK}/envs/o') == 'default|labs|main' ]]"
expect "environments: the settings request writes groups, empty removes an entry" "[[ \$(cat '${WORK}/envs/o2') == 'set|done|{\"main\":{\"groups\":[\"ops\",\"staff\"]}}' ]]"
expect "environments: unknown names and malformed groups in the settings request are refused" "[[ \$(sort -u '${WORK}/envs/o3') == rejected && \$(wc -l <'${WORK}/envs/o3') -eq 4 ]]"
expect "environments: only an installer may change them" "[[ \$(cat '${WORK}/envs/o4') == rejected ]]"
dd() { jq "$1" "${ROOT}/examples/static.json" >"${WORK}/d.json"; echo "${WORK}/d.json"; }
expect "environment: a name is valid in a declaration" "validate_declaration '$(dd '.environment="labs"')'"
expect "environment: a malformed name is refused" "! validate_declaration '$(dd '.environment="Bad Env"')'"
expect "manager schema: environment and environments are accepted" "[[ -z \$(jq '.environments = {labs: {groups: [\"a.b\"]}} | .sites[0].environment = \"labs\"' '${ROOT}/webhost-manager.json' | jq -r --slurpfile s '${ROOT}/manager/webhost-manager/schema.json' -f '${ROOT}/lib/declaration.jq' | grep -v '^sites') ]]"
expect "manager schema: a malformed group or environment name is refused" "[[ \$(jq '.environments = {Labs: {groups: [\"a b\"]}}' '${ROOT}/webhost-manager.json' | jq -r --slurpfile s '${ROOT}/manager/webhost-manager/schema.json' -f '${ROOT}/lib/declaration.jq' | wc -l) -eq 2 ]]"

echo "custom templates"
# shellcheck source=../lib/templates.sh
. "${ROOT}/lib/templates.sh"
T="${WORK}/tpl.json"
tcheck() { jq -n "$1" >"${T}"; template_check "${T}"; }
expect "preset template accepted" "[[ -z \$(tcheck '{template: \"x\", runtime: \"node\", database: \"postgresql\", egress: [\"registry.npmjs.org\"], defaults: {options: {start: \"npm start\"}}}') ]]"
expect "hooks key refused" "tcheck '{runtime: \"static\", hooks: {}}' | grep -q '^hooks: not allowed'"
expect "unknown runtime refused" "tcheck '{runtime: \"rust\"}' | grep -q '^runtime:'"
expect "loosened CSP refused" "tcheck '{runtime: \"static\", csp: {\"script-src\": [\"https://evil.example\"]}}' | grep -q '^csp: loosens'"
expect "shell in start command refused" "tcheck '{runtime: \"node\", defaults: {options: {start: \"npm start; curl x|sh\"}}}' | grep -q 'start'"

echo "aliases across sites"
eval "$(sed -n '/^hm_name_clashes() /p; /^platform_sets() {/,/^}/p' "${MGR}")"
A="${WORK}/aliases"; mkdir -p "${A}"
jq -n '{sites: [{name: "a", public: {domain: "shop.example.org"}}, {name: "b", public: {domain: "b.example.org", aliases: ["SHOP.example.org"]}}]}' >"${A}/clash.json"
jq -n '{sites: [{name: "a", public: {domain: "a.example.org", aliases: ["www.a.example.org"]}}, {name: "b", public: {domain: "b.example.org", aliases: ["www.b.example.org"]}}]}' >"${A}/ok.json"
expect "an alias that is another site's domain is a finding" "hm_name_clashes '${A}/clash.json' | grep -q 'shop.example.org is claimed by a, b'"
expect "different names across sites: no finding" "[[ -z \$(hm_name_clashes '${A}/ok.json') ]]"
jq -n '{public: {domain: "a.example.org", aliases: ["www.a.example.org"]}}' >"${A}/old.json"
jq -n '{public: {domain: "a.example.org"}}' >"${A}/new.json"
expect "removed aliases are withdrawn: proxyAliases=[] is sent" "platform_sets '${A}/old.json' '${A}/new.json' | grep -qx 'proxyAliases=\[\]'"
expect "unchanged aliases send nothing" "[[ -z \$(platform_sets '${A}/old.json' '${A}/old.json') ]]"

echo "node addresses"
(
    # lib/common.sh is sourced above; core's reader is faked here.
    tappaas_cluster_nodes() { echo n1; echo n2; }
    tappaas_cluster_nodes_json() { echo '[{"name":"n1","address":"10.9.0.5"},{"name":"n2","address":"n2.mgmt.example"}]'; }
    declare -F webhost_node_hosts >/dev/null || exit 1
    [[ "$(webhost_node_hosts | paste -sd' ')" == "10.9.0.5 n2.mgmt.example" ]] || exit 2
    [[ "$(webhost_node_host n1)" == 10.9.0.5 ]] || exit 3
    [[ "$(webhost_node_host n3)" == n3.mgmt.internal ]] || exit 4
    [[ "$(TAPPAAS_MGMT_DOMAIN=mgmt.example webhost_node_host n3)" == n3.mgmt.example ]] || exit 5
) && ok "nodes are reached at core's address (an IP, another domain), unknown ones at <name>.<mgmt domain>" \
  || bad "node addresses: check $?"

echo ""
echo "unit: ${PASS} passed, ${FAIL} failed"
[[ "${FAIL}" -eq 0 ]]
