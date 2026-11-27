#!/usr/bin/env bash
#
# runtimes/_common.sh — host-side steps shared by every runtime: base
# packages, the site-agent, Caddy config with the security floor.
# Source after lib/common.sh and lib/csp.sh.
#
# shellcheck disable=SC2148

RUNTIMES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly RUNTIMES_DIR

# guest_base <node> <vmid> <runtime> — the runtime's packages from the
# snapshot webhost:packages set up. Upgrades arrive with the next promoted
# snapshot, so unattended-upgrades is removed.
guest_base() {
    local node="$1" vmid="$2" pkgs
    pkgs="$(grep -v '^#' "${WEBHOST_ROOT}/snapshots/$3.packages" | tr '\n' ' ')"
    pct_exec_script "${node}" "${vmid}" "${pkgs}" <<'EOF'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
read -ra PKGS <<<"$1"
apt-get update -qq
# Caddy comes from trixie-backports: trixie's 2.6 lacks client_ip matching.
apt-get install -y -qq -t trixie-backports caddy
apt-get install -y -qq "${PKGS[@]}"
# No SSH server in a site: access is pct exec on the node (ground rule 4).
apt-get purge -y -qq openssh-server openssh-client openssh-sftp-server wget bind9-host bind9-dnsutils bind9-libs liblmdb0 unattended-upgrades >/dev/null 2>&1 || true
install -d -m 0755 /srv/site/releases /srv/site/data /var/log/caddy
install -d -m 0700 /etc/secrets
EOF
}

# journald_conf [declaration] — the journal drop-in every guest gets: a short local buffer,
# the full stream is in Loki. MaxRetentionSec follows retention.siteLogDays
# of the manager declaration (default 7).
journald_conf() {
    local days
    days="$(jq -r '.retention.siteLogDays // 7' "${1:-${WEBHOST_MANAGER_DECL}}" 2>/dev/null || true)"
    [[ "${days}" =~ ^[0-9]+$ && "${days}" -ge 1 ]] || days=7
    printf '[Journal]\nSystemMaxUse=64M\nRuntimeMaxUse=16M\nMaxRetentionSec=%sday\n' "${days}"
}

# apt_clean_conf — packages are not kept after install: the webhost's apt cache has them.
apt_clean_conf() {
    printf 'APT::Keep-Downloaded-Packages "false";\nBinary::apt::APT::Keep-Downloaded-Packages "false";\nDPkg::Post-Invoke { "rm -f /var/cache/apt/archives/*.deb /var/cache/apt/archives/partial/* || true"; };\n'
}

# install_guest_hygiene <node> <vmid> — journal cap and apt cache clean-up, applied on every create and update.
install_guest_hygiene() {
    pct_exec_script "$1" "$2" "$(journald_conf)" "$(apt_clean_conf)" <<'EOF'
set -euo pipefail
install -d /etc/systemd/journald.conf.d
if [[ "$(cat /etc/systemd/journald.conf.d/50-webhost.conf 2>/dev/null)" != "$1" ]]; then
    printf '%s\n' "$1" >/etc/systemd/journald.conf.d/50-webhost.conf
    systemctl restart systemd-journald
fi
journalctl --vacuum-size=64M --vacuum-time="$(sed -n 's/^MaxRetentionSec=//p' /etc/systemd/journald.conf.d/50-webhost.conf)" >/dev/null 2>&1 || true
printf '%s\n' "$2" >/etc/apt/apt.conf.d/02webhost-clean
apt-get clean
EOF
}

# install_egress <node> <vmid> <site> <template.json> — outbound filter.
install_egress() {
    local node="$1" vmid="$2" site="$3" tj="$4" conf f
    printf -v conf 'WEBHOST=%q\nLOGGING=%q\nSELF=%q\nALLOW=%q\n' "${WEBHOST_HOST}" logging.mgmt.internal \
        "$(decl_get "${site}" .public.domain)" "$(jq -r '(.egress // []) | join(" ")' "${tj}")"
    pct_exec_script "${node}" "${vmid}" "${conf}" <<'EOF'
printf '%s' "$1" > /etc/site-egress.conf
EOF
    pct_push "${node}" "${vmid}" "${RUNTIMES_DIR}/_guest/site-egress.sh" /usr/local/sbin/site-egress 0755
    for f in tappaas-site-egress.service tappaas-site-egress.timer; do
        pct_push "${node}" "${vmid}" "${RUNTIMES_DIR}/_guest/${f}" "/etc/systemd/system/${f}"
    done
    pct_exec_script "${node}" "${vmid}" <<'EOF'
set -euo pipefail
systemctl daemon-reload
systemctl enable tappaas-site-egress.service >/dev/null 2>&1
systemctl enable --now tappaas-site-egress.timer >/dev/null
systemctl start tappaas-site-egress.service
EOF
}

# install_site_agent <node> <vmid> <site> <mirror-url|""> <ref> <subdir> [extra-conf]
install_site_agent() {
    local node="$1" vmid="$2" site="$3" repo="$4" ref="$5" subdir="$6" conf dirs owner
    dirs="$(jq -r '(.options.dataDirs // []) | join(" ")' "$(decl_path "${site}")" 2>/dev/null || true)"
    case "$(jq -r '.runtime // empty' "$(decl_path "${site}")" 2>/dev/null)" in
        php) owner=www-data ;; node|python) owner=site ;; *) owner="" ;;
    esac
    printf -v conf 'SITE=%q\nREPO=%q\nREF=%q\nSUBDIR=%q\nKEEP=3\nDATA_DIRS=%q\nDATA_OWNER=%q\nANALYTICS_TAG=%q\nROBOTS_BLOCK=%q\nDB_INIT=%q\nDB_ENGINE=%q\n%s' \
        "${site}" "${repo}" "${ref}" "${subdir}" "${dirs}" "${owner}" "$(analytics_tag "${site}")" \
        "$(crawlers_robots "$(jq -r '.options.crawlers // "allow"' "$(decl_path "${site}")" 2>/dev/null || echo allow)" 2>/dev/null || true)" \
        "$(jq -r '.options.dbInit // empty' "$(decl_path "${site}")" 2>/dev/null)" "$(jq -r '.database // "none"' "$(resolve_template "${site}")" 2>/dev/null)" "${7:-}"
    pct_exec_script "${node}" "${vmid}" "${conf}" <<'EOF'
set -euo pipefail
printf '%s' "$1" > /etc/site-agent.conf
chmod 0644 /etc/site-agent.conf
EOF
    pct_push "${node}" "${vmid}" "${RUNTIMES_DIR}/_guest/site-agent.sh" /usr/local/sbin/site-agent 0755
    pct_push "${node}" "${vmid}" "${RUNTIMES_DIR}/_guest/tappaas-site-agent.service" /etc/systemd/system/tappaas-site-agent.service
    pct_push "${node}" "${vmid}" "${RUNTIMES_DIR}/_guest/tappaas-site-agent.timer" /etc/systemd/system/tappaas-site-agent.timer
    pct_exec_script "${node}" "${vmid}" <<'EOF'
set -euo pipefail
systemctl daemon-reload
systemctl enable --now tappaas-site-agent.timer
EOF
    install_guest_hygiene "${node}" "${vmid}"
}

# analytics_line <site> — the analytics script line for a site with analytics
# on (D25), empty otherwise.
analytics_line() {
    local decl wid
    decl="$(decl_path "$1")"
    [[ "$(jq -r '.options.analytics // false' "${decl}" 2>/dev/null)" == true ]] || return 0
    wid="$(pct_exec_script "${WEBHOST_NODE}" "${WEBHOST_VMID}" "$1" <<<'jq -r --arg s "$1" ".[\$s] // empty" /etc/webhost/analytics-sites.json 2>/dev/null' || true)"
    [[ -n "${wid}" ]] || return 0
    printf '<script defer src="/_a/script.js" data-website-id="%s" data-domains="%s"></script>' "${wid}" "$(jq -r '.public.domain' "${decl}")"
}

# analytics_tag <site> — the line a static site's agent adds to its pages.
analytics_tag() {
    [[ "$(jq -r '.runtime // empty' "$(decl_path "$1")" 2>/dev/null)" == static ]] || return 0
    analytics_line "$1"
}

# php_analytics <node> <vmid> <line> — PHP sites (WordPress included) get the
# line from a file PHP-FPM runs before every request: it buffers the output and
# adds the line before </head> in HTML responses. Empty takes it out.
php_analytics() {
    pct_exec_script "$1" "$2" "$3" <<'EOF'
set -euo pipefail
PHPV="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')"
P="/etc/php/${PHPV}/fpm/pool.d/site.conf"; F=/etc/php-webhost-analytics.php
sed -i '/^php_admin_value\[auto_prepend_file\] = \/etc\/php-webhost-analytics.php$/d' "${P}"
if [[ -n "$1" ]]; then
    cat >"${F}" <<PHP
<?php
// webhost: visitor analytics (D25), managed by webhost. Adds the analytics line
// before </head> in HTML responses; removed when analytics are turned off.
ob_start(function (\$b) {
    foreach (headers_list() as \$h) {
        if (stripos(\$h, 'content-type:') === 0 && stripos(\$h, 'text/html') === false) return \$b;
    }
    if (stripos(\$b, '<html') === false && stripos(\$b, '<!doctype') === false) return \$b;
    if (stripos(\$b, 'webhost-analytics') !== false || (\$i = stripos(\$b, '</head>')) === false) return \$b;
    return substr_replace(\$b, $(php -r 'echo var_export($argv[1], true);' "$1") . "<!-- webhost-analytics -->\n", \$i, 0);
});
PHP
    chmod 0644 "${F}"
    printf 'php_admin_value[auto_prepend_file] = /etc/php-webhost-analytics.php\n' >>"${P}"
else
    rm -f "${F}"
fi
systemctl reload "php${PHPV}-fpm"
EOF
}

# install_site_ca <node> <vmid> — the site's CA bundle in the guest's trust store, laid
# out as core does on Debian hosts. Core delivers it over SSH, which these
# guests do not run; without it the journal client cannot verify the logging host.
install_site_ca() {
    local node="$1" vmid="$2" ca="${WEBHOST_CONFIG_DIR}/site-ca.pem" sum
    [[ -s "${ca}" ]] || return 0
    sum="$(sha256sum <"${ca}" | cut -c1-64)"
    pct_exec_script "${node}" "${vmid}" "${sum}" "$(cat "${ca}")" <<'EOF'
set -euo pipefail
d=/usr/local/share/ca-certificates/tappaas
grep -qsx "$1" "${d}/.bundle" && exit 0
rm -f /usr/local/share/ca-certificates/tappaas-site.crt
rm -rf "${d}" && mkdir -p "${d}"
printf '%s\n' "$2" | awk -v d="${d}" '/BEGIN CERTIFICATE/{n++} n{print > (d "/site-" n ".crt")}'
update-ca-certificates --fresh >/dev/null && echo "$1" >"${d}/.bundle"
systemctl try-restart alloy >/dev/null 2>&1 || true
EOF
}

# install_log_shipper <node> <vmid> <module> — the guest's journal to Loki through
# core's journal client (Alloy, logging:logs), applied here as well so a new
# site ships from its first install: core's own pass runs before the site can
# reach the package. The module's former shipper is removed.
install_log_shipper() {
    local node="$1" vmid="$2" module="$3" lib="${LOG_SHIPPING_LIB:-/home/tappaas/bin/log-shipping.sh}" out
    pct_exec_script "${node}" "${vmid}" <<'EOF'
systemctl disable --now tappaas-log-shipper.timer >/dev/null 2>&1 || true
rm -f /etc/systemd/system/tappaas-log-shipper.service /etc/systemd/system/tappaas-log-shipper.timer \
      /usr/local/sbin/log-shipper /etc/log-shipper.conf /var/lib/log-shipper.cursor
EOF
    install_site_ca "${node}" "${vmid}" || warn "the site's CA could not be put on ${module}; its journal client cannot verify the logging host"
    [[ -f "${lib}" ]] || return 0
    # shellcheck source=/dev/null
    if out="$( . "${lib}" && apply_log_shipping_debian "lxc:${node%%.*}:${vmid}" "${module}" 2>&1)"; then
        info "  $(tail -n 1 <<<"${out:-journal client: nothing to do}" | sed 's/ (changed)//')"
    else
        warn "the journal client could not be applied on ${module}; its journal stays on the guest: $(tail -n 2 <<<"${out}" | tr '\n' ' ')"
    fi
}

# release_now <node> <vmid> — run the agent once; fail if nothing is live.
release_now() {
    pct_exec_script "$1" "$2" <<'EOF'
set -euo pipefail
systemctl start tappaas-site-agent.service
test -L /srv/site/current
EOF
}

# proxy_address — the platform proxy in front of every site: the firewall, at the dmz zone's .1.
proxy_address() {
    jq -r '.dmz.ip // empty' "${WEBHOST_CONFIG_DIR:-/home/tappaas/config}/zones.json" 2>/dev/null \
        | sed -n 's#^\([0-9]*\.[0-9]*\.[0-9]*\)\.[0-9]*/.*#\1.1#p'
}

# render_caddyfile <runtime> <template.json> <csp> [docroot] [clean-urls] [analytics-host] [crawler-policy] — prints the
# Caddyfile. Security floor (ground rule 7): HSTS, nosniff, referrer-policy,
# CSP, no Server header, admin paths only from internal clients, masked
# access log.
render_caddyfile() {
    local runtime="$1" tj="$2" csp="$3" docroot="${4:-.}" clean="${5:-false}" analytics="${6:-}" crawlers="${7:-}" admin_paths root handler proxy
    proxy="${WEBHOST_PROXY:-$(proxy_address)}"
    [[ "${proxy}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || { error "the platform proxy's address is unknown (zones.json dmz.ip)"; return 1; }
    admin_paths="$(jq -r '(.adminPaths // []) | join(" ")' "${tj}")"
    case "${runtime}" in
        static) root="/srv/site/current"; handler="file_server" ;;
        php)    root="/srv/site/current/${docroot}"
                [[ "$(jq -r '.app // empty' "${tj}")" == wordpress ]] && root="/srv/site/data/www"
                handler="php_fastcgi unix//run/php/php-fpm-site.sock"
                # Clean URLs: /products runs products.php, as Apache rewrite rules often arrange.
                [[ "${clean}" == true ]] && handler+=" {"$'\n\t\t'"try_files {path} {path}.php {path}/index.php index.php"$'\n\t'"}"
                handler+=$'\n\t'"file_server" ;;
        node|python) root="/srv/site/current"; handler="reverse_proxy 127.0.0.1:3000" ;;
    esac

    cat <<CADDY
{
	auto_https off
	servers {
		trusted_proxies static ${proxy}/32 127.0.0.1/32 ::1/128
		trusted_proxies_strict
		client_ip_headers X-Forwarded-For
	}
}

:80 {
	root * ${root}
	encode zstd gzip

	header {
		Strict-Transport-Security "max-age=31536000"
		X-Content-Type-Options "nosniff"
		Referrer-Policy "strict-origin-when-cross-origin"
		Content-Security-Policy "${csp}"
		-Server
	}

	log {
		output stderr
		format filter {
			wrap json
			request>remote_ip ip_mask 24 56
			request>client_ip ip_mask 24 56
			request>uri regexp \\?.* ""
			request>headers delete
		}
	}

CADDY
    if [[ -n "${admin_paths}" ]]; then
        cat <<CADDY
	@admin_external {
		path ${admin_paths}
		not client_ip private_ranges
	}
	respond @admin_external "Forbidden" 403

CADDY
    fi
    if [[ -n "${crawlers}" ]] && declare -F crawlers_caddy >/dev/null; then
        # Crawlers (D27): named in the access log, impostors and blocked ones refused.
        crawlers_caddy "${crawlers}"
        if [[ -n "$(crawlers_robots "${crawlers}")" ]]; then
            cat <<CADDY
	handle /robots.txt {
		root * /srv/site/data/.robots
		file_server
	}

CADDY
        fi
    fi
    if [[ -n "${analytics}" ]]; then
        # Visitor analytics (D25): first-party, through the webhost container.
        cat <<CADDY
	handle /_a/* {
		reverse_proxy http://${analytics} {
			header_up Host {upstream_hostport}
		}
	}

CADDY
    fi
    printf '\t%s\n}\n' "${handler}"
}

# push_caddyfile <node> <vmid> <runtime> <template.json> [declaration.json]
push_caddyfile() {
    local node="$1" vmid="$2" runtime="$3" tj="$4" decl="${5:-/dev/null}" csp tmp docroot clean analytics=""
    csp="$(build_csp "${runtime}" "${tj}" "${decl}")" || return 1
    docroot="$(jq -r '.options.docroot // empty' "${decl}" 2>/dev/null)"
    [[ -n "${docroot}" ]] || docroot="$(jq -r '.defaults.options.docroot // "."' "${tj}")"
    tmp="$(mktemp)"
    clean="$(jq -r '.options.cleanUrls // false' "${decl}" 2>/dev/null || echo false)"
    if [[ "$(jq -r '.options.analytics // false' "${decl}" 2>/dev/null)" == true ]]; then
        analytics="${WEBHOST_HOST:?analytics needs the webhost container}"
    fi
    render_caddyfile "${runtime}" "${tj}" "${csp}" "${docroot}" "${clean}" "${analytics}" \
        "$(jq -r '.options.crawlers // "allow"' "${decl}" 2>/dev/null || echo allow)" >"${tmp}"
    pct_push "${node}" "${vmid}" "${tmp}" /etc/caddy/Caddyfile
    rm -f "${tmp}"
    pct_exec_script "${node}" "${vmid}" <<'EOF'
set -euo pipefail
caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
systemctl enable caddy >/dev/null 2>&1
systemctl reload-or-restart caddy
EOF
}

# resolve_template <site> — prints the path of the site's template.json: a
# built-in one, else a custom preset from templateSources.
resolve_template() {
    local t d
    t="$(decl_get "$1" .template)"
    for d in "${WEBHOST_ROOT}/templates" "${WEBHOST_DECL_DIR}/webhost/templates"; do
        [[ -f "${d}/${t}/template.json" ]] && { printf '%s\n' "${d}/${t}/template.json"; return 0; }
    done
    die "unknown template '${t}'"
}
