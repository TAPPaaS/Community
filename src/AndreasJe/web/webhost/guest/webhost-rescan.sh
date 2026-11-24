#!/usr/bin/env bash
#
# webhost-rescan [site | --queue] — runs inside the webhost container: every site on the scan
# schedule (systemd timer), or with --queue the sites the mirror queued after publishing a
# revision (tappaas-webhost-rescan-queue.path), so a scan never holds up publishing.
# Scans each site's live release, the revision sites pull, against the current
# vulnerability data and writes its SBOM:
#   /srv/webhost/inspect/<site>.vulns.json   what is known, for the portal
#   /srv/webhost/inspect/<site>.sbom.json    CycloneDX, while the release has dependencies
# A newly known critical vulnerability is logged as vulnerability-found; the
# site keeps serving its release.

set -uo pipefail

LIST=/etc/webhost/mirrors.list
GITDIR=/srv/webhost/www/git
INSPECT=/srv/webhost/inspect

log() { logger -t tappaas-webhost -p "${2:-daemon.info}" "$1"; }

[[ -f "${LIST}" ]] || exit 0
QUEUE="${INSPECT}/.rescan-queue"
only=""
if [[ "${1:-}" == --queue ]]; then
    mv "${QUEUE}" "${QUEUE}.run" 2>/dev/null || exit 0
    only=" $(tr '\n' ' ' <"${QUEUE}.run")"
    rm -f "${QUEUE}.run"
elif [[ -n "${1:-}" ]]; then
    only=" $1 "
fi
while read -r site _source _ref _template runtime accepted; do
    [[ "${site}" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || continue
    [[ -z "${only}" || "${only}" == *" ${site} "* ]] || continue
    rev="$(git -C "${GITDIR}/${site}.git" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || continue
    tree="$(mktemp -d)"
    git -C "${GITDIR}/${site}.git" archive "${rev}" | tar -x --no-same-owner -C "${tree}"
    out="${INSPECT}/${site}.vulns.json"
    before="$(jq -r '[.findings[]? | select(.level == "block") | .ids[]?] | unique | join(",")' "${out}" 2>/dev/null)"
    result="$(/usr/local/sbin/webhost-inspect --vulns "${tree}" "${runtime}" "${accepted:--}" "${INSPECT}/${site}.sbom.json.new")"
    rm -rf "${tree}"
    if [[ -f "${INSPECT}/${site}.sbom.json.new" ]]; then
        mv "${INSPECT}/${site}.sbom.json.new" "${INSPECT}/${site}.sbom.json"
    else
        rm -f "${INSPECT}/${site}.sbom.json"
    fi
    jq --arg r "${rev}" --arg t "$(date -u +%FT%TZ)" '{rev: $r, checked: $t} + .' <<<"${result}" > "${out}.new" && mv "${out}.new" "${out}"
    new="$(jq -r --arg b "${before}" '($b | split(",")) as $old | [.findings[]? | select(.level == "block") | .ids[]? | select(. as $i | $old | index($i) | not)] | unique | join(",")' "${out}")"
    [[ -n "${new}" ]] && log "vulnerability-found site=${site} rev=${rev:0:12} ids=${new}" daemon.warning
done < "${LIST}"
exit 0
