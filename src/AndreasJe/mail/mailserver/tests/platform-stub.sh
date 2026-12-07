#!/usr/bin/env bash
# Offline check (SPEC.md, Tests) of how the module uses the mothership's ca-manager:
# DNS records through `record put`, the certificate through `acme-cert issue` and
# `cert deliver`, and that a site with its own credential files, or an older
# ca-manager, is served as before. Every outside command is a stub: ca-manager,
# ssh, curl, dig and the platform's common routines. Nothing leaves this machine.
# Usage: tests/platform-stub.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "${W}"' EXIT
mkdir -p "${W}/bin" "${W}/cfg" "${W}/secrets"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }

cat > "${W}/bin/common-install-routines.sh" <<'EOF'
info(){ echo "$*"; }; warn(){ echo "WARN $*"; }; error(){ echo "ERR $*"; }; die(){ echo "DIE $*"; exit 1; }; debug(){ :; }
GN=; CL=; BOLD=
get_config_value() { local v; v="$(jq -r --arg k "$1" '(if has($k) then .[$k] else ([.config // {} | .[] | select(has($k)) | .[$k]][0]) end) // empty | if type == "string" then . else tojson end' "${CONFIG_DIR}/mailserver.json")"; printf '%s' "${v:-$2}"; }
EOF
# The VM: a DKIM key per domain; nothing else answers.
cat > "${W}/bin/ssh" <<'EOF'
#!/usr/bin/env bash
for a; do last="$a"; done
case "${last}" in
    *"/var/dkim/"*) d="${last#*/var/dkim/}"; echo "mail._domainkey IN TXT ( \"v=DKIM1; k=rsa; \" \"p=KEY-${d%%.mail.txt}\" ) ;" ;;
    *) exit 1 ;;
esac
EOF
printf '#!/usr/bin/env bash\necho "curl $*" >> "${STUB_LOG}"\nexit 7\n' > "${W}/bin/curl"
# dig: nothing, except an AAAA for the mail name when STUB_AAAA is set.
cat > "${W}/bin/dig" <<'EOF'
#!/usr/bin/env bash
[[ -n "${STUB_AAAA:-}" && " $* " == *" AAAA mail."* ]] && echo "${STUB_AAAA}"
exit 0
EOF
# ca-manager as its 0.2.0 answers: STUB_CA=new offers record-put and acme-cert; old has
# no capabilities verb. record put refuses address records, as the real one does.
# STUB_PROVIDERS lists the domains a provider covers; STUB_CERT=yes: the certificate exists.
cat > "${W}/bin/ca-manager" <<'EOF'
#!/usr/bin/env bash
echo "ca-manager $*" >> "${STUB_LOG}"
case "$1 ${2:-}" in
    "capabilities --json") [[ "${STUB_CA}" == new ]] || { echo "unknown verb" >&2; exit 1; }; echo '{"version":"0.2.0","capabilities":["record-put","acme-cert"]}' ;;
    "provider for")  for d in ${STUB_PROVIDERS}; do [[ "$3" == "$d" || "$3" == *".$d" ]] && { echo cloudflare; exit 0; }; done; exit 1 ;;
    "record put")    shift 2; while [[ $# -gt 0 ]]; do [[ "$1" == --file ]] && cp "$2" "${STUB_DIR}/put.json"; shift; done
                     jq -e 'any(.[]; .type == "A" or .type == "AAAA")' "${STUB_DIR}/put.json" >/dev/null && { echo "address records are not record put's" >&2; exit 1; } ;;
    "record converge") ;;
    "status --json") if [[ "${STUB_CERT}" == yes ]]; then echo '{"certificates":{"mailserver":{"deliveries":[]}}}'; else echo '{"certificates":{}}'; fi ;;
    "acme-cert issue"|"cert deliver") ;;
    *) exit 2 ;;
esac
EOF
chmod +x "${W}/bin/"*

# run <script> <args>: one run with the stubs; output in ${W}/out, calls in ${W}/log
run() {
    : > "${W}/log"; rm -f "${W}/put.json"
    (cd "${W}" && PATH="${W}/bin:${PATH}" TAPPAAS_BIN="${W}/bin" CONFIG_DIR="${W}/cfg" HOME="${W}" \
        MAILSERVER_PUBLIC_IP=192.0.2.10 MAILSERVER_DNS_ENV="${W}/secrets/mailserver-dns.env" \
        MAILSERVER_ACME_ENV="${W}/secrets/mailserver-acme-dns.env" MAILSERVER_CA_MANAGER="${W}/bin/ca-manager" \
        STUB_LOG="${W}/log" STUB_DIR="${W}" STUB_CA="${STUB_CA:-new}" STUB_PROVIDERS="${STUB_PROVIDERS-example.org example.net}" \
        STUB_CERT="${STUB_CERT:-no}" STUB_AAAA="${STUB_AAAA:-}" TAPPAAS_SRC=/nonexistent bash "$@" > "${W}/out" 2>&1)
}
config() { printf '%s\n' "$1" > "${W}/cfg/mailserver.json"; }
TWO='{"vmname":"mailserver","zone0":"dmz","mailDomain":"example.org","extraDomains":["example.net"],"dnsHost":"cloudflare","config":{"network:nat":{"natVia":"wan"}}}'

echo "DNS records"
config "${TWO}"
run "${HERE}/lib/dns-records.sh" publish mailserver
if [[ -s "${W}/put.json" ]] && grep -q 'record put --owner mailserver' "${W}/log"; then ok "no token file, ca-manager can: record put --owner mailserver"; else bad "record put was not called"; sed 's/^/    /' "${W}/out"; fi
jq -e 'map(.name) | (index("mail.example.org") and index("example.net") and index("mail._domainkey.example.net"))' "${W}/put.json" >/dev/null 2>&1 \
    && ok "one file holds both domains' records" || bad "the file lacks a domain's records"
jq -e 'all(.[]; .type != "A" and .type != "AAAA")' "${W}/put.json" >/dev/null 2>&1 && ok "no address record in the record put file" || bad "an address record was handed to record put"
grep -qx 'ca-manager record converge --owner mailserver-mx mail.example.org --ipv4-only' "${W}/log" \
    && ok "mail A on the site's WAN: record converge --owner mailserver-mx --ipv4-only (no AAAA)" || bad "the mail A record did not go through converge --ipv4-only"
jq -e '[.[] | select(.type == "SRV" and .name == "_imaps._tcp.example.net")][0] | .priority == 0 and .value == "1 993 mail.example.org"' "${W}/put.json" >/dev/null 2>&1 \
    && ok "SRV records carry their priority apart" || bad "an SRV record is not in record put's form"
jq -e '[.[] | select(.type == "MX" and .name == "example.net")][0] | .priority == 10 and .value == "mail.example.org"' "${W}/put.json" >/dev/null 2>&1 \
    && ok "the extra domain's MX points at mail.example.org with priority 10" || bad "the extra domain's MX is wrong"
grep -q 'api.cloudflare.com' "${W}/log" && bad "the Cloudflare API was called as well" || ok "the module's own Cloudflare path is not used"

config "$(jq -c '.config["network:nat"].natVia = "satellite"' <<<"${TWO}")"
run "${HERE}/lib/dns-records.sh" publish mailserver
{ ! grep -q 'record converge' "${W}/log" && grep -q "set 'mail A 192.0.2.10' at the DNS host by hand" "${W}/out"; } \
    && ok "through a satellite: no converge (it would give the site's address); the A record is named for the operator" || bad "converge was used through a satellite"
config "${TWO}"
run "${HERE}/lib/dns-records.sh" publish mailserver --domain example.net
jq -e 'map(.name) | index("mail.example.org")' "${W}/put.json" >/dev/null 2>&1 \
    && ok "--domain still hands over every domain (the owner's set is replaced whole)" || bad "--domain handed over one domain only"

echo 'CF_DNS_API_TOKEN=x' > "${W}/secrets/mailserver-dns.env"
run "${HERE}/lib/dns-records.sh" publish mailserver
{ grep -q 'record put' "${W}/log" && bad "with the token file, record put was called"; } || ok "with the module's token file: its own Cloudflare path, as before"
grep -q 'api.cloudflare.com' "${W}/log" && ok "  and that path talks to Cloudflare" || bad "  the Cloudflare path was not taken"
rm -f "${W}/secrets/mailserver-dns.env"

STUB_CA=old run "${HERE}/lib/dns-records.sh" publish mailserver
{ ! grep -q 'record put' "${W}/log" && grep -q 'CF_DNS_API_TOKEN' "${W}/out"; } \
    && ok "an older ca-manager: as before (asks for the token file)" || bad "an older ca-manager changed the behaviour"

STUB_PROVIDERS="example.org" run "${HERE}/lib/dns-records.sh" publish mailserver
{ ! grep -q 'record put' "${W}/log" && grep -q 'CF_DNS_API_TOKEN' "${W}/out"; } \
    && ok "no provider for one of the domains: as before" || bad "record put was used without a provider for every domain"

config '{"vmname":"mailserver","zone0":"dmz","mailDomain":"example.org"}'
run "${HERE}/lib/dns-records.sh" print mailserver
{ ! grep -q '^;' "${W}/out" && grep -q '^mail               A    192.0.2.10' "${W}/out"; } && ok "one domain: print as before" || bad "one domain: print changed"

STUB_AAAA="2001:db8::25" run "${HERE}/lib/dns-records.sh" check mailserver; rc=$?
{ grep -q "✗ mail AAAA: public DNS has '2001:db8::25'" "${W}/out" && [[ ${rc} -ne 0 ]]; } \
    && ok "check fails when the mail name has an AAAA record" || bad "check did not flag the AAAA record"
run "${HERE}/lib/dns-records.sh" check mailserver
grep -q "✓ mail AAAA: none" "${W}/out" && ok "check passes the mail name without an AAAA record" || bad "check flagged a missing AAAA"

echo "Certificate source (pre-update.sh)"
src() { jq -r '.certificateSource // "unset"' "${W}/cfg/mailserver.json"; }
config '{"vmname":"mailserver","mailDomain":"example.org"}'
run "${HERE}/pre-update.sh" mailserver
[[ "$(src)" == platform ]] && ok "ca-manager can, nothing of the module's own: platform" || { bad "not set to platform ($(src))"; sed 's/^/    /' "${W}/out"; }
config '{"vmname":"mailserver","mailDomain":"example.org"}'; echo 'X=1' > "${W}/secrets/mailserver-acme-dns.env"
run "${HERE}/pre-update.sh" mailserver
[[ "$(src)" == unset ]] && ok "the module's certificate credential is in place: left as before" || bad "switched although the credential file exists"
rm -f "${W}/secrets/mailserver-acme-dns.env"
config '{"vmname":"mailserver","mailDomain":"example.org","acmeDnsProvider":"desec"}'
run "${HERE}/pre-update.sh" mailserver
[[ "$(src)" == unset ]] && ok "acmeDnsProvider set: left as before" || bad "switched although acmeDnsProvider is set"
config '{"vmname":"mailserver","mailDomain":"example.org"}'
STUB_CA=old run "${HERE}/pre-update.sh" mailserver
[[ "$(src)" == unset ]] && ok "an older ca-manager: left as before" || bad "switched with an older ca-manager"
config '{"vmname":"mailserver","mailDomain":"example.org","certificateSource":"vm"}'
run "${HERE}/pre-update.sh" mailserver
[[ "$(src)" == vm ]] && ok "an explicit vm stays" || bad "an explicit vm was changed"
config '{"vmname":"mailserver","mailDomain":"example.org","certificateSource":"elsewhere"}'
run "${HERE}/pre-update.sh" mailserver
grep -q "certificateSource 'elsewhere' is not vm or platform" "${W}/out" && ok "an unknown value is refused" || bad "an unknown value was accepted"

echo "Certificate (lib/platform.sh)"
cat > "${W}/cert.sh" <<EOF
. "${W}/bin/common-install-routines.sh"
. "${HERE}/lib/platform.sh"
pf_mail_cert mailserver mail.example.org mailserver.dmz.internal
EOF
run "${W}/cert.sh"
{ grep -q 'acme-cert issue mailserver --dns mail.example.org --reuse-key' "${W}/log" \
  && grep -q 'cert deliver mailserver --host mailserver.dmz.internal --dir /var/lib/mail-cert --as mail --group keys --reload postfix,dovecot' "${W}/log"; } \
    && ok "no certificate yet: issued with the key kept, delivered with Postfix and Dovecot reloaded" || { bad "issue or delivery not as expected"; sed 's/^/    /' "${W}/log"; }
STUB_CERT=yes run "${W}/cert.sh"
{ ! grep -q 'acme-cert issue' "${W}/log" && grep -q 'cert deliver' "${W}/log"; } \
    && ok "certificate held already: delivered, not issued again" || bad "issued again although ca-manager holds it"

echo ""
echo "platform stubs: ${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
