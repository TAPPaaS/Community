# TAPPaaS mail module: specification

Version 0.3, 2026-11-18. Status: draft. Not yet reviewed by the module author or the foundation maintainer.

Supersedes `Next.md` (version 0.2). Checked against TAPPaaS main at `62ebaa99` (2026-11-17), the module snapshot of 2026-07-12, and upstream sources read on 2026-11-18 (section 21). Nothing in this document has been built or run.

## Changes from 0.2

| # | Change | Reason |
|---|--------|--------|
| 1 | Edge forwards with DNAT and policy routing. nginx stream and PROXY protocol are gone, and so is the second listener set | nixos-mailserver has no PROXY support; one listener set removes the open-relay twin risk |
| 2 | Login is decided: Authentik LDAP outpost, app passwords only, direct bind | The OIDC password grant fails in every Dovecot release up to 2.4.5 (fix unreleased), and nixos-mailserver has no OAuth2 option |
| 3 | The outpost reaches Authentik at its published name through Caddy. No `egress` entry | Main refuses any dmz → mgmt pinhole, so the drafted "TCP 9000 to identity" cannot validate |
| 4 | Authentik objects are created by a script in the module | Main has no LDAP code in `authentik-controller`; no foundation change is needed |
| 5 | Settings are read from the companion JSON at build time. No `sed` into the `.nix`, no rebuild in `update.sh` | Main ships `/etc/nixos/mailserver.json` and builds on the mothership; `builtins.pathExists "/etc/secrets/…"` no longer sees the VM |
| 6 | `network:dns`, `network:nat`, the `ip` field and the DHCP pin are removed | Nothing at home forwards to the VM; it dials out |
| 7 | `provides` is empty until the Nextcloud phase | Main requires service scripts for every provided service |
| 8 | The Authentik link no longer waits for Nextcloud | They are independent |
| 9 | New baseline controls: CAA with DNS-01 only, MTA-STS and TLS-RPT, tunnel anti-spoof filter, scoped DNS token, explicit backup retention | Security review, section 11 |
| 10 | New sections: risk register (11), compliance (12), integration plan (14), test structure (15), build-out phases (16) | Requested |

## 1. Summary

The July module ran live at home with LDAP login and Nextcloud webmail. It never delivered to the internet reliably, because the home ISP blocks outbound port 25, and it was written against tooling that main no longer has.

The rebuilt module:

- keeps Postfix, Dovecot 2.4 and Rspamd, with ClamAV optional;
- keeps all mail at home, in one VM in the dmz zone;
- reaches the internet through a small rented VPS that forwards packets and stores nothing;
- takes identity from Authentik and adds no user store, admin UI or webmail of its own;
- is a community module with no foundation changes.

Build-out phases B0 to B6 (section 16) give a working, hardened mail system for a pilot domain without Nextcloud. Webmail, the filter editor and vacation replies arrive later in phase N1.

This is the test profile. Section 12 lists what stands between it and regulated use.

## 2. Principles

1. **Single purpose.** The module stores and moves mail.
2. **No foundation changes.** Nothing under `src/foundation` is modified.
3. **Mail content stays at home.** The VPS stores no mail and holds no TLS or DKIM key.
4. **Always current.** The module follows the NixOS release TAPPaaS builds on.
5. **Declarative.** Configuration is in the module's Nix and JSON files. Secrets live only under `/etc/secrets/` on the VM.
6. **Closed by default.** A port, protocol or credential exists only when a requirement names it.
7. **Honest about limits.** Known weaknesses are written down for users and auditors (sections 11 to 13).

## 3. Scope

| In scope for the build-out | Later or out |
|---|---|
| Send and receive for one pilot domain | Several domains per environment |
| IMAP and submission for ordinary mail clients | POP3, ManageSieve (opens in N1) |
| Authentik login with app passwords | OAuth2 sign-in in mail clients |
| SPF, DKIM, DMARC, reverse DNS, CAA, MTA-STS, TLS-RPT | DANE (B5, only if the DNS provider signs the zone) |
| A plain VPS edge with DNAT | A mail role on the foundation satellite |
| Standard console page, alert rules, managed backups | A custom console section |
| Offboarding hook, mailbox deletion procedure | Retention, legal hold, journaling |
| | Webmail, filter editor, vacation replies (N1) |
| | Backup MX, a second edge, mailbox HA |
| | `mailserver:smtp` for other modules |

## 4. Architecture

```mermaid
flowchart LR
  subgraph Internet
    MTA[Other mail servers]
    CL[Mail clients]
  end
  subgraph VPS[Edge VPS: Debian, stores nothing]
    NFT[nftables: DNAT 25, 465, 587, 993<br/>NAT for outbound 25]
    WGS[WireGuard server]
  end
  subgraph Home[Home cluster]
    subgraph VM[mailserver VM, dmz]
      WGC[WireGuard client]
      PF[Postfix]
      DC[Dovecot 2.4]
      RS[Rspamd, ClamAV optional]
      OP[Authentik LDAP outpost<br/>127.0.0.1 only]
    end
    CADDY[Caddy on the dmz gateway]
    AK[Authentik, mgmt]
  end
  MTA -->|25| NFT
  CL -->|465, 587, 993| NFT
  NFT --- WGS
  WGC -->|dials out, UDP| WGS
  PF -->|outbound 25, IPv4, via tunnel| WGS
  OP -->|HTTPS| CADDY --> AK
```

### 4.1 Components

| Component | Job |
|---|---|
| Postfix | SMTP: inbound on 25, client submission on 465 and 587, outbound delivery |
| Dovecot 2.4 | Mailbox storage, IMAP, final delivery, Sieve, login checks for itself and Postfix |
| Rspamd | Spam scoring, SPF/DKIM/DMARC checks, DKIM signing, attachment-type blocking, per-user send limits |
| ClamAV | Optional malware scan called by Rspamd. Off by default |
| LDAP outpost | Authentik's LDAP front, in a container bound to loopback |
| WireGuard client | Dials out from the VM to the edge |
| Edge VPS | Public IPv4, DNAT in, NAT out. No mail software, no proxy, no keys except its own tunnel key |

### 4.2 The edge

The tunnel ends inside the mail VM, not on OPNsense. That keeps foundation untouched and is decision D2.

**On the VPS** (nftables, rendered by `edge/provision.sh`):

- DNAT of TCP 25, 465, 587 and 993 on the public address to the VM's tunnel address. No source NAT on this path, so the VM sees the real client address.
- Forward chain with policy drop. It accepts new connections to those four ports towards the tunnel, their replies, and new connections from the VM's tunnel address to TCP 25. Nothing else leaves through the edge.
- Masquerade for the VM's outbound port 25.
- MSS clamp on forwarded TCP. WireGuard MTU 1420 unless the provider path is narrower.
- A limit on new connections per source address on the forwarded ports.
- Input chain with policy drop: SSH with keys only, the WireGuard port, ICMP.

**On the VM:**

- WireGuard peer with `AllowedIPs = 0.0.0.0/0` and no automatic routes. One routing table holds a default route through the tunnel; one rule sends traffic from the tunnel address to that table. This single rule serves both replies to inbound connections and Postfix's outbound deliveries.
- Postfix: `smtp_bind_address` is the tunnel address and `inet_protocols = ipv4`. No AAAA record is published. Without this, Postfix would deliver over the home IPv6 address and fail SPF and reverse DNS.
- The private key is generated on the VM and never leaves it. `update.sh` reads the public key to render the edge configuration.

**One name.** `mail.<mailDomain>` is the MX target, the HELO name, the certificate name and the reverse DNS of the edge address.

**Provisioning.** `edge/provision.sh` is idempotent and runs over SSH from the mothership. The VPS is also registered with main's `debianhost` module, which patches it nightly and enforces key-only SSH.

**The edge is replaceable.** It holds a tunnel key and a ruleset. Rebuilding it from the script on a fresh server is the recovery procedure and the exit plan. Only the address has value, because of its reputation.

**What ending the tunnel in the VM costs (D2).** OPNsense sees one encrypted UDP flow from the mail VM to the VPS and nothing inside it.

| On the inbound mail path | State |
|---|---|
| OPNsense firewall rules and their log | Not applied. Replaced by the edge ruleset and the VM firewall |
| Suricata and CrowdSec bans on OPNsense, where a site runs them | Not applied |
| The exposure showing up in OPNsense's port forwards | No. It is declared in the module's fields instead |
| Zone isolation of the VM | Unchanged. The VM's NIC is still behind OPNsense, so a compromised VM stays confined to the dmz |
| The VM's other traffic (updates, ACME, Authentik) | Unchanged. It leaves through OPNsense |
| Logs, alerts and dashboards | Unchanged. Postfix, Dovecot and Rspamd log every connection with the real client address, and the logging module ships the journal over the zone NIC |
| Logs of the VPS itself | Not shipped to Loki. Checked through `test.sh` (F15) |

### 4.3 Listeners and firewall on the mail VM

One listener set. There are no proxy twins.

| Interface | Open TCP ports | Source |
|---|---|---|
| Tunnel | 25, 465, 587, 993 | Internet clients through the edge |
| Zone NIC | 22 | Mothership (mgmt reaches dmz by zone policy) |
| Loopback | 3389 | Postfix and Dovecot to the outpost |

Rules that must hold:

1. Ports 110, 143, 995 and 4190 are closed everywhere. POP3 is off; ManageSieve stays off until N1.
2. SSH is not reachable from the tunnel.
3. Packets arriving on the tunnel with a private, loopback, link-local or CGNAT source address are dropped. The edge is the router on that path and could otherwise forge an internal address.
4. The VM does not forward. Podman turns forwarding on, so the forward chain drops everything between the tunnel and the zone NIC.
5. The tunnel address is never in Postfix `mynetworks` or in a Dovecot trusted network.
6. LAN clients use `mail.<mailDomain>` like outside clients and arrive through the edge. No `ingress` pinhole is declared.

Reverse-path filtering must accept tunnel traffic under the policy rule. If the NixOS strict check drops it, the module sets the loose mode. Test D14 covers it.

### 4.4 Target design: tunnel on OPNsense

Sections 4.2 and 4.3 describe what the module can do alone. If the foundation maintainer prefers to carry the edge in foundation (D2), the tunnel ends on OPNsense, as the satellite's does, and mail traffic passes the firewall like any other.

| Part | Tunnel in the VM (4.2) | Tunnel on OPNsense |
|---|---|---|
| Edge VPS | Plain VPS, module script | The foundation satellite with a mail role: DNAT of 25, 465, 587, 993 and NAT for outbound 25 |
| OPNsense | Sees one encrypted flow | Ends the tunnel; passes the four ports to the mail VM; sends replies back into the tunnel; routes the VM's outbound port 25 through it |
| Firewall rules, log, IDS, bans | Not on the mail path | Apply. Bans can act on failed mail logins once the mail logs feed the firewall's ban engine |
| Mail VM | WireGuard client, policy route, tunnel firewall, anti-spoof filter | None of these. Fixed address, `network:dns` and `network:rules` return. Mail ports open on the zone NIC |
| Real client address | Kept | Kept, if the satellite forwards without source NAT |
| Foundation work | None | Satellite mail role; reply and policy routing in the network module; mail log source for bans |
| Side effect | | A satellite can also hold the off-site backup, which closes R16 |

Postfix, Dovecot, Rspamd, the Authentik link, DNS records and every test outside F5 to F8 and D14 are the same in both. Phases B0 to B2 do not depend on the choice.

## 5. Base and versions

| Item | Value |
|---|---|
| Base | simple-nixos-mailserver, branch `nixos-26.05`, pinned by commit and hash |
| NixOS channel | `nixos-26.05`, as `templates/flake.nix` in main |
| nixos-mailserver `stateVersion` | 5 (fresh install, no migrations) |
| Dovecot | 2.4 |
| Outpost image | `ghcr.io/goauthentik/ldap`, same version as the site's Authentik (main targets 2026.8.5), pinned by digest |

Option changes against the July file:

| July | Now |
|---|---|
| `certificateScheme`, `certificateFile`, `keyFile` | `mailserver.x509.useACMEHost` |
| `dkimSigning` (OpenDKIM) | `mailserver.dkim.enable` (Rspamd signs) |
| `ldap.dovecot.passAttrs`, `userAttrs` | `ldap.attributes.{uuid,username,mail}`; Authentik needs `uuid = "uid"` |
| `disable_plaintext_auth` | `auth_allow_cleartext = no`, the default |
| `plugin { quota … }` | `mail_plugins { quota = yes }`, `quota_storage_size` |
| Static passdb with `args =` | Removed. Returns in N1 in 2.4 syntax if still needed |
| Self-signed or ACME chosen by `builtins.pathExists` | Always the ACME host. NixOS issues a placeholder certificate until the first real one arrives |
| Daily tar of `/etc/secrets` to `/var/backup` | Removed. The VM backup covers it, and extra plaintext copies help nobody |

Proof P1 (2026-11-20, `proofs/p1/flake.nix`): evaluates cleanly against nixos-mailserver `b3e735a8` with Dovecot 2.4.5, Postfix 3.11.7 and Rspamd 4.0.1. The LDAP search options are named `ldap.base` and `ldap.scope`.

Checks in `test.sh`: the nixos-mailserver branch equals the channel; the outpost version equals the running Authentik version.

Fallback: if the generated configuration cannot carry a requirement of this document, drop nixos-mailserver and use the plain NixOS Postfix, Dovecot and Rspamd modules with its TLS and restriction settings as the baseline.

## 6. Identity and login

### 6.1 Design

| Topic | Specification |
|---|---|
| Backend | Authentik LDAP provider and outpost. The outpost container runs on the mail VM, bound to `127.0.0.1:3389` |
| Path to Authentik | `https://identity.<site domain>` through Caddy on the dmz gateway, certificate verified. The VM's resolver forwards the site domain to the zone resolver |
| Credential in mail clients | An Authentik app password. The bind flow's password stage accepts app passwords only, so the account password never works for mail |
| Bind mode | Direct. Every login asks Authentik, so a disabled user stops at once |
| Search mode | Cached, refreshed every five minutes |
| Dovecot auth cache | Off |
| Who has a mailbox | Members of the Authentik group `mail-users`, managed with `identity-manager`. The LDAP application is bound to that group |
| Login name | The mail address |
| Service account | `mailserver-bind`, used by Postfix and Dovecot for lookups. Its secret is an app password as well |
| Role addresses | `postmaster@` and `abuse@` always exist and forward to `postmasterTarget` |
| Bring-up only | `authBackend: "local"` gives one declared test account in B1. The exposure gate (section 15.3) refuses it |

### 6.2 Provisioning

`lib/authentik-ldap.sh` on the mothership creates, idempotently: the group, the bind flow, the LDAP provider and application, the group binding, the outpost and the service account. It uses the Authentik API with the credential helper main already ships. It writes the outpost token and the bind secret to `/etc/secrets/` on the VM.

Moving these verbs into `authentik-controller` is a later foundation proposal (D1), not a precondition.

### 6.3 Lifecycle

| Event | What happens |
|---|---|
| Join | `identity-manager user modify <name> --add-groups mail-users`. The mailbox appears at first delivery. The user creates an app password in Authentik |
| Lost device | The user or an admin revokes that one app password |
| Suspend or leave | `identity-manager` changes the user's state or group. Login and delivery stop within the search refresh. The module's `revoke-sessions.sh` ends open IMAP sessions |
| Deletion | The mailbox is kept for a stated period, then purged with `doveadm` by a documented procedure. The period is decision D9 |

### 6.4 Limits

- An app password is a single factor. No ordinary mail client can do Authentik's multi-factor login. Mitigations: random, per device, with an expiry, revocable alone, useless outside mail. Section 12 names this as a gap.
- The outpost token on the VM can read the user and group directory of its provider. A compromised mail VM therefore exposes names and addresses of `mail-users` members.
- Authentik caps every token at 30 minutes by default (`default_token_duration`). The intended policy for app passwords is 180 days; see D10.

## 7. User-facing features

| Need | Provided by | When |
|---|---|---|
| App passwords | Authentik user settings | B2 |
| Reading and sending mail | Any IMAP client, set up from SRV records | B4 |
| Server-side spam folder | Dovecot Sieve, fixed rule | B1 |
| Webmail, filter editor, vacation replies | Nextcloud Mail | N1 |

N1 has one design point settled by today's facts: Nextcloud's zone cannot open a connection into the dmz, so it reaches the mail server through the edge like any client. A master password limited to Nextcloud's internal address is therefore not possible. N1 chooses between Nextcloud Mail's OIDC sign-in (in its 6.0 line, documented against Authentik and Dovecot 2.4) and per-user app passwords.

## 8. Module contract

### 8.1 `mailserver.json`

| Field | Value |
|---|---|
| `kind` | `vm` |
| `stack` | `collaboration` (environment-scoped, as main's coturn) |
| `zone0` | `dmz` |
| `dependsOn` | `cluster:vm`, `cluster:ha`, `templates:nixos`, `backup:vm`, `network:rules` (it opens the pinhole to the log receiver) |
| `integratesWith` | `logging:logs` |
| `provides` | none until N1 |
| `egress`, `ingress`, `natRules`, `ip` | none |
| `config."cluster:vm"` | `cputype: x86-64-v3`; memory 2048 without ClamAV, 4096 with; disk per section 10 |
| Backup retention | Five weeks (`backup-manager modify mailserver --retention 5w` after install): 7 daily and 4 weekly restore points (D9). The site default is seven years. Not in the module JSON: the installer writes the `backup:vm` block itself |

The retired `tier` field is dropped. The dmz zone reaches the internet by default, which covers the tunnel, ACME, DNS and the outpost image.

### 8.2 Module fields (`fields.json`, module tier)

| Field | Meaning |
|---|---|
| `mailDomain` | Mail domain. Required. Never falls back to the site domain |
| `edgeAddress` | Public IPv4 of the edge |
| `edgePublicKey` | WireGuard public key of the edge |
| `tunnelNetwork` | The /30 used inside the tunnel |
| `authBackend` | `local` (bring-up) or `ldap` |
| `postmasterTarget` | Mailbox that receives `postmaster@` and `abuse@` |
| `mailQuota` | Per-mailbox quota. Default 5G |
| `virusScanning` | ClamAV on or off. Default off |
| `acmeDnsProvider` | lego DNS provider for the DNS-01 challenge. Default `desec` |
| `edgeClientPorts` | Whether 465, 587 and 993 are forwarded at the edge. Default true. False leaves port 25 only |

`mailserver.nix` reads them from `./mailserver.json`.

### 8.3 Files

| File | Content |
|---|---|
| `mailserver.json`, `fields.json` | Sections 8.1 and 8.2 |
| `mailserver.nix` | Imports the TAPPaaS baseline; mail stack; tunnel, routing and firewall; outpost container; placeholder domain `invalid.example` when no field is set |
| `mailserver-alerts.json` | Alert rules, section 10.2 |
| `install.sh`, `update.sh` | Secrets, Authentik objects, DNS records, edge provisioning. No Nix push and no rebuild; `templates:nixos` does both |
| `test.sh` | Fast and deep tiers, section 15 |
| `revoke-sessions.sh` | Ends a user's IMAP sessions; called by `identity-manager` |
| `lib/authentik-ldap.sh`, `lib/dns-records.sh` | Section 6.2 and section 9 |
| `edge/` | `provision.sh` and the nftables and WireGuard templates |
| `tests/` | Static checks and the external suite |
| `README.md`, `INSTALL.md`, `DESIGN.md`, `UPGRADE.md` | As main's module convention. `DESIGN.md` is this document once accepted |
| `docs/` | Runbooks, user notice, evidence pack |

Removed: `services/smtp/`, `services/smtp-relay/`, `services/mailbox/` (returns in N1 if needed), `satellite-smtp-relay-additions/`, `_shared-infra-reference/`, and the Proxmox notification and Authentik SMTP wiring in `update.sh`.

### 8.4 Secrets on the VM

| File | Content | Written by |
|---|---|---|
| `mailserver-ldap.env` | Outpost host and token | `update.sh` |
| `mailserver-ldap-bind.pw` | Service account app password | `update.sh` |
| `acme-dns-credentials.env` | DNS token limited to the mail domain's zone | `update.sh` |
| `wireguard-private.key` | Tunnel key | The VM itself |

The site's own DNS credential is never copied to this VM.

## 9. DNS and deliverability

Published for `mailDomain` by `lib/dns-records.sh`:

| Record | Value |
|---|---|
| A `mail` | `edgeAddress`. No AAAA. Never proxied |
| MX | `mail.<mailDomain>` |
| SPF | `v=spf1 mx -all` once outbound is proven; `~all` before |
| DKIM | Rspamd's public key, 2048-bit |
| DMARC | `p=none` with reports to `postmaster@`, tightened in B6 |
| CAA | `issue "letsencrypt.org; validationmethods=dns-01"`, and the ACME account URI on `mail` |
| SRV | `_imaps._tcp`, `_submissions._tcp`, `_submission._tcp` pointing at `mail` |
| MTA-STS | `_mta-sts` TXT and the policy file, mode `testing` first |
| TLS-RPT | `_smtp._tls` with a report address |
| TLSA | B5, only with a signed zone and a reused certificate key |

Why CAA matters here: the A record points at the VPS, so whoever controls the VPS could otherwise pass an HTTP challenge and obtain a valid certificate for `mail.<mailDomain>`. Restricting issuance to DNS-01 closes that.

The MTA-STS policy file is served from the home site through Caddy, never from the VPS.

Set by hand at netcup: reverse DNS of `edgeAddress`, and the default firewall rule that blocks outbound port 25 removed in the server control panel.

A new address has no reputation. Mail to Microsoft mailboxes may be junked or refused in the first weeks.

## 10. Operations

### 10.1 Baseline

| Area | Specification |
|---|---|
| Updates | TAPPaaS's nightly sweep, with snapshot, test and rollback. Re-pin nixos-mailserver at each NixOS release |
| Edge patching | `debianhost`, nightly |
| Backups | `backup:vm`: PBS snapshot, encrypted on the client. Retention set in the module JSON |
| Restore | A restore to a scratch VM is drilled in B5 and then twice a year |
| Queue | `delay_warning_time = 4h`, `maximal_queue_lifetime = 2d` |
| Message size | One limit, `mailserver.messageSizeLimit` |
| TLS | TLS 1.2 or newer on 465, 587 and 993. Port 25 stays opportunistic for inbound |
| Outbound abuse | Rspamd rate limit per authenticated user; sender address must match the login |
| Disk | Users × quota, plus 30 %, plus 10 GB for the system |
| Logs | journald, shipped by the logging module. They hold addresses and client IPs; retention follows the logging module |
| Time | The baseline's time sync |
| Malware | Attachment-type blocking always on. With ClamAV on, add third-party signatures |
| Edge sizing | Smallest plan with a public IPv4, in the EU |

### 10.2 Alerts (`mailserver-alerts.json`)

| Rule | Trigger |
|---|---|
| Login brute force | Failed logins from one address above a threshold |
| Login failures per account | Failed logins for one mailbox above a threshold |
| Queue stuck | Deferred mail older than four hours |
| Refusals | Rejections by one receiving domain above a threshold |
| Tunnel down | No handshake for five minutes |
| Outpost down | Outpost unhealthy or version mismatch |
| Certificate | Fewer than 14 days left |
| Disk | Mail volume above 80 % |
| Blocklist | `edgeAddress` listed (checked by `test.sh`, fast tier) |

Alerts go to the site owner through main's notifier, which mails from a Proxmox node directly to the recipient's MX. At a site whose ISP blocks port 25 that mail may never leave. Test F16 checks delivery to an outside mailbox before anything else depends on it.

### 10.3 Known limitations

- **Home or tunnel down.** Mail cannot be read. Senders retry for days. There is no backup MX.
- **Site domain as mail domain.** Internal DNS answers every name under the site domain with Caddy's address, so `mail.<site domain>` cannot reach the mail server from inside. Use a separate pilot domain (D3). Do not edit the Unbound zone; two site-wide DNS outages came from attempts (`docs/internal-dns-split-horizon-issue.md`).
- **Console.** The module gets the standard page. A tailored section needs a manager verb in foundation, so it is a later proposal.
- **Firewall-side detection.** CrowdSec and Suricata on OPNsense do not see tunnel traffic.

## 11. Security: risk register

Written as the case against the design. "Phase" is where the control lands.

| # | Hole | Control | Residual | Phase |
|---|------|---------|----------|-------|
| R1 | The VPS or its provider obtains a certificate for `mail.<domain>` and intercepts IMAP and submission | CAA limited to DNS-01 and the ACME account; certificate transparency watch (F17). The pilot domain's free DNS host offers no CAA, so there the watch alone covers R1 | Low | B4 |
| R2 | The VPS strips STARTTLS on port 25 and reads inbound mail | MTA-STS enforce, TLS-RPT; DANE where the zone is signed | Senders that honour neither | B5, B6 |
| R3 | The VPS forges an internal source address to pass an address-based trust rule | Anti-spoof drop on the tunnel; no trust rule keyed on address | Low | B3 |
| R4 | The VPS reaches other ports or routes into the dmz | Tunnel firewall with four ports; forward chain drop | Low | B3 |
| R5 | A compromised VPS sends mail that passes SPF | DKIM-signed mail only from home; DMARC `reject`; edge hardening and rebuild | SPF-aligned forgery stays possible | B6 |
| R6 | The DNS credential on a dmz VM lets an attacker rewrite the site's DNS | Token limited to the mail domain's zone; site credential never on the VM. The pilot's DNS host (Dynu) has account-wide keys only, so there the key reaches every domain on that account: keep nothing else on it | Mail domain DNS only; for the pilot, the Dynu account | B1 |
| R7 | The account password ends up in every mail client | Bind flow accepts app passwords only | None | B2 |
| R8 | A stolen app password gives full mailbox access with one factor | Expiry, per-device passwords, revocation, login alerts, `edgeClientPorts: false` for stricter sites | Single factor remains | B2 |
| R9 | Password guessing on 587 and 993, with no firewall-side bans on this path | Dovecot login penalty, Postfix limits, connection limit at the edge, alert rules. No ban tool on the VM: bans are the firewall's job and return with the target design of section 4.4 | Throttled but not banned until then; app passwords are long and random, so guessing is not the realistic threat | B3, B5 |
| R10 | A disabled user keeps access through cached sessions | Direct bind, no Dovecot auth cache, `revoke-sessions.sh` | Up to five minutes of delivery | B2 |
| R11 | Mail VM compromise exposes all mailboxes, the DKIM and TLS keys | Minimal services, nightly patching, dmz isolation, no path into mgmt | High impact, by nature | B1 |
| R12 | Mail VM compromise exposes the user directory through the outpost token | Provider limited to `mail-users`; token rotation in the rebuild runbook | Names and addresses of mail users | B2 |
| R13 | The mail VM attacks Authentik over the path it needs | It uses the same published endpoint the internet already reaches; no mgmt pinhole | As for any internet client | B2 |
| R14 | Theft or seizure of the home server | Encryption at rest. Main has none yet (ADR-051 is proposed) | **Open.** Gate for the real domain, D7 | N2 |
| R15 | Backups hold every mailbox for seven years by default | Explicit retention; PBS client-side encryption; key escrow on the mothership | Per D9 | B1 |
| R16 | No off-site backup: one fire loses all mail | Off-site copy per main's backup design | **Open** until the site has one, D8 | B5 |
| R17 | A compromised account sends spam and burns the address reputation | Per-user rate limit, sender-login match, refusal alert | One burst | B1, B5 |
| R18 | Outbound falls back to IPv6 or the home address | IPv4 only, bound source address, fast-tier check of the visible address | Low | B3 |
| R19 | Outpost and Authentik versions drift apart after an identity upgrade | Version check in `test.sh`, alert | Login outage until re-pin | B2 |
| R20 | Supply chain: nixos-mailserver, the outpost image, the VPS image | Pin by commit, hash and digest; official Debian image; `debianhost` patching | Upstream compromise | B1 |
| R21 | Alerts depend on a mail path that is itself blocked | Delivery test to an outside mailbox | Per F16 | B1 |
| R22 | Administrators can read every mailbox | Root limited to the installer group; written rule on mailbox access; SSH logins in the logs | Inherent without end-to-end encryption | B5 |
| R23 | The domain is hijacked at the registrar or DNS provider | Registrar lock, multi-factor on both accounts, DNSSEC where offered | Provider compromise | B0 |
| R24 | Mailboxes of departed users are never deleted | Deletion procedure with a stated period | Per D9 | B5 |
| R25 | A real domain or secret is committed again | Settings from JSON; static test S6 | Low | B1 |
| R26 | Flood through the edge saturates the home line | Connection limits at the edge and in Postfix | A determined flood wins | B3 |
| R27 | Bounces to forged senders (backscatter) | Unknown recipients refused during SMTP; Authentik outage defers | Low | B2 |
| R28 | Inbound mail path bypasses OPNsense inspection | VM firewall as the only filter, tested; accepted in D2 | No network IDS on this path | B3 |

## 12. Compliance

Orientation for the module author, not an audit and not legal advice. Certification applies to an organisation's management system. The module can supply technical controls and evidence; policies, risk acceptance, training and supplier contracts are the operator's work and are marked "Owner".

### 12.1 ISO/IEC 27001:2022, Annex A

| Control | Met by | State |
|---|---|---|
| 5.9, 5.10 Inventory, acceptable use | Module JSON and console inventory; user notice (section 13) | Built, B5 |
| 5.14 Information transfer | TLS floors, MTA-STS, DKIM, DMARC | B4 to B6 |
| 5.15 to 5.18 Access, identity, authentication, rights | Authentik group, app passwords with expiry, offboarding hook, access review each quarter | B2; review is Owner |
| 5.19 to 5.23 Suppliers and cloud services | Supplier list: VPS, DNS and registrar, Let's Encrypt, upstream projects. Processing agreement with the VPS and DNS providers. Exit by edge rebuild | Owner, B0 and B5 |
| 5.24 to 5.28 Incidents | Alert rules, runbooks, logs as evidence | B5; process is Owner |
| 5.29, 5.30 Continuity | Queueing at senders, restore drill, stated recovery time | B5. **Gap:** single site, single edge |
| 5.31 to 5.34 Law, records, personal data | Explicit retention, deletion procedure, record of processing | B5, Owner |
| 5.37 Operating procedures | `INSTALL.md`, runbooks | B5 |
| 7.1 to 7.14 Physical | Private home | **Gap.** Compensated only by R14 and R16 once closed |
| 8.2, 8.3 Privileged access | Key-only SSH from the mothership, no admin interface, installer group | Built |
| 8.5 Secure authentication | App passwords, direct bind | **Gap:** no multi-factor for mail clients |
| 8.7 Malware | Rspamd, attachment blocking, optional ClamAV | B1 |
| 8.8 Vulnerabilities | Nightly sweep, re-pin per release, `debianhost` on the edge | B1, B5 |
| 8.9, 8.32 Configuration and change | Declarative files in git, snapshot and rollback on update | Built |
| 8.10 Deletion | Mailbox purge procedure | B5 |
| 8.12 Data leakage prevention | None | **Gap**, stated to users |
| 8.13 Backup | PBS, encrypted, restore drill | B1, B5; off-site per R16 |
| 8.14 Redundancy | `cluster:ha` for the VM | **Gap:** edge and MX are single |
| 8.15 to 8.17 Logging, monitoring, time | Loki, alert rules, time sync | B1, B5 |
| 8.20 to 8.22 Network security and segregation | dmz, VM firewall, tunnel rules | B3; D2 acknowledges the OPNsense bypass |
| 8.24 Cryptography | TLS policy, DKIM 2048, WireGuard, key locations and rotation in a runbook | B4, B5; at rest per R14 |
| 8.25 to 8.31 Secure development, testing, separation | Test tiers of section 15; pilot domain separate from production | B1 onwards |

### 12.2 ISO/IEC 27017

The operator has two roles.

**As cloud customer of the VPS provider:**

| Control | Met by |
|---|---|
| CLD.6.3.1 Shared roles | Written split: provider owns hardware, hypervisor and network; operator owns OS, ruleset and keys |
| CLD.8.1.5 Removal of assets | Destroy the server, rotate the tunnel keys, repoint DNS. The edge holds no mail |
| CLD.9.5.1, CLD.9.5.2 Segregation and hardening | Minimal Debian, default-drop ruleset, key-only SSH, no other service |
| CLD.12.1.5 Administrator security | Multi-factor on the provider account, scoped API tokens, rebuild runbook |
| CLD.12.4.5 Monitoring | Tunnel and blocklist checks, provider status feed |
| CLD.13.1.4 Virtual and physical network alignment | Edge ruleset and VM firewall are rendered from the same fields; provider firewall as second layer |
| 5.23 (27001) Data location | EU region |

**As provider of mail to users:** the user notice states where data is, who can access it, what is logged, how long backups are kept, how data is removed on exit, and what the user must protect.

### 12.3 NIS2, Article 21(2)

NIS2 binds an organisation, by sector and size, or as a provider of public electronic communications services. A mail system run for an in-scope organisation falls under its measures. For the pilot it does not apply; the table shows readiness.

| Measure | State |
|---|---|
| (a) Risk analysis and security policy | Section 11 as input; policy is Owner |
| (b) Incident handling | Alerts and runbooks in B5. Reporting duty: early warning in 24 hours, notification in 72 hours, final report in one month |
| (c) Continuity, backup, crisis management | Restore drill in B5. **Gap:** single site |
| (d) Supply chain | Supplier list, pins, exit plan |
| (e) Secure acquisition, development, vulnerability handling | Nightly patching, test tiers, upstream advisory watch |
| (f) Assessing effectiveness | Test suites and drills with dated records |
| (g) Cyber hygiene and training | User notice; training is Owner |
| (h) Cryptography | Section 9 and 10.1; at rest per R14 |
| (i) HR security, access control, asset management | Authentik lifecycle, offboarding hook, inventory |
| (j) Multi-factor authentication, secured communications | **Gap** for mail clients; webmail behind Authentik in N1 closes it for those who use only webmail |

### 12.4 GDPR

| Topic | Position |
|---|---|
| Processor agreements (Art. 28) | Needed with the VPS provider and the DNS provider. The VPS sees addresses, and content of mail sent without TLS |
| Record of processing (Art. 30) | One entry for mail; Owner |
| Security (Art. 32) | Sections 10 and 11 |
| Breach notification (Art. 33) | 72 hours; runbook in B5 |
| Storage limitation, erasure (Art. 5, 17) | D9 sets mailbox and backup retention. Backups cannot delete one mailbox; the period must be short enough to accept that |
| Transfers | None when both providers are in the EU |
| Access to mailboxes by administrators | A written rule on who may open a mailbox and when; Owner |

### 12.5 What regulated use still needs

A server room instead of a home; a second edge and MX; mailbox redundancy (Dovecot 2.4 CE has no replication); retention, legal hold and journaling; multi-factor for client access; on-call monitoring; a tested incident plan; periodic penetration tests.

## 13. What users are told

In the user notice and the enrolment message:

- Mail to Outlook, Hotmail and some company addresses may land in junk in the first weeks. Confirm important mail another way.
- No bounce does not prove delivery to an inbox.
- Mail clients use an app password from Authentik, one per device, never the normal password.
- Do not auto-forward to outside mailboxes. Do not send newsletters.
- If the home site is offline, incoming mail is delayed, normally not lost.
- Administrators can technically read stored mail. Backups are kept for the period in D9.
- During the pilot, stored mail is not encrypted on disk. Do not use the pilot for sensitive mail.

## 14. Integration plan

How the module meets each part of TAPPaaS, and in which phase.

| Part | Integration | Phase |
|---|---|---|
| Catalog | Entry in the Community `module-catalog.json`; `module-manager module add mailserver` | B1 |
| `cluster:vm`, `cluster:ha` | VM in dmz with `cputype x86-64-v3` | B1 |
| `templates:nixos` | Ships `mailserver.nix` and the companion JSON; builds on the mothership | B1 |
| `backup:vm` | Daily PBS job, explicit retention | B1 |
| `logging:logs` | Journal to Loki; `mailserver-alerts.json` rendered into alert rules | B1, B5 |
| Update sweep | `update-module.sh` runs `test.sh` before and after, with rollback | B1 |
| Identity | `lib/authentik-ldap.sh` creates the Authentik objects; group through `identity-manager`; `revoke-sessions.sh` hook | B2 |
| Caddy | The outpost reaches Authentik at its published name. If Caddy's access list refuses the dmz, the site's identity config adds it (site config, not code) | B2 |
| Edge | `edge/provision.sh` from `update.sh`; VPS registered with `debianhost` | B3, B5 |
| DNS | `lib/dns-records.sh` with the mail-zone token | B4 |
| Web | MTA-STS policy file published through Caddy | B5 |
| Console | Standard module page | B1 |
| Nextcloud | Mail app account setup, Sieve, `provides: mailbox` if a service is needed | N1 |
| Other modules' outbound mail | `mailserver:smtp`, separate design | Later |

Order of work inside `update.sh`: read fields; ensure secrets; ensure Authentik objects (when `authBackend` is `ldap`); read the VM's tunnel public key; provision the edge (when `edgeAddress` is set); publish DNS records (when `mailDomain` is real); print what is still manual. Every step is idempotent and skips cleanly when its inputs are missing, so the same script serves B1 to B6.

## 15. Test structure

### 15.1 Tiers

| Tier | Runs | Where | Rule |
|---|---|---|---|
| S Static | Before every commit | Checkout | No VM needed |
| F Fast | `test.sh`; before and after every update | Mothership → VM | Read-only, under two minutes, safe at any time |
| D Deep | `test.sh` with `TAPPAAS_TEST_DEEP=1` | Mothership → VM and edge | May create test mail and a test user; cleans up |
| E External | `tests/external.sh` and named public testers | Outside the site | Only after the exposure gate |
| R Drills | By hand, on a schedule | Live system | Each leaves a dated record |
| C Evidence | Checklist | Documents | Each item names its artefact |

Port 25 leaves the home blocked, so the mothership cannot probe inbound SMTP from outside. External port-25 tests run from a third host or a public tester; the deep tier probes port 25 from the edge across the tunnel.

### 15.2 Catalogue

"0.2" is the test number in `Next.md`.

**Static**

| # | Test | Pass when |
|---|---|---|
| S1 | `bash -n` and shellcheck on all scripts | Clean |
| S2 | `module-manager validate`, `jq` on JSON files | Clean |
| S3 | Nix evaluation of `mailserver.nix` with sample fields | Evaluates |
| S4 | nixos-mailserver branch against the templates channel | Equal |
| S5 | Edge templates render with sample fields; `nft -c` | Valid |
| S6 | Repository scan | No domain but `invalid.example`, no secret |

**Fast**

| # | Test | Pass when | 0.2 |
|---|---|---|---|
| F1 | Services | Postfix, Dovecot, Rspamd, outpost active. No local kresd: the zone resolver answers the site's internal names | |
| F2 | Listeners | Exactly 25, 465, 587, 993 on the tunnel; 22 on the NIC | T21 |
| F3 | Closed ports | 110, 143, 995, 4190 closed | T21 |
| F4 | Certificate | Name correct, more than 14 days left | T3 |
| F5 | Tunnel | Handshake younger than three minutes | |
| F6 | Routing | Policy rule and table present | |
| F7 | Visible address | Traffic from the tunnel address leaves as `edgeAddress` | T20 |
| F8 | Forwarding | Forward chain drops tunnel ↔ NIC | |
| F9 | DNS | MX, A, SPF, DKIM, DMARC, CAA, SRV, reverse DNS match | T1 |
| F10 | Queue | No message older than four hours | |
| F11 | Disk | Mail volume under 80 % | |
| F12 | Outpost | Version equals Authentik's; service account bind works | |
| F13 | Backup | Last snapshot younger than 26 hours | |
| F14 | Blocklists | `edgeAddress` not listed | |
| F15 | Edge drift | Ruleset on the VPS equals the rendered one | |
| F16 | Alert path | A test alert reaches the outside mailbox (first run, then monthly) | |
| F17 | Certificate transparency | Every certificate for `mail.<mailDomain>` in the CT logs (crt.sh) was issued to the site's ACME account | |

**Deep**

| # | Test | Pass when | 0.2 |
|---|---|---|---|
| D1 | Login with an app password | Works on 993 and 587 | T10 |
| D2 | Login with the account password | Refused | |
| D3 | Wrong password | Authentication failure, not a temporary error | T11 |
| D4 | User outside `mail-users` | Refused; mail to the address refused | |
| D5 | Remove a user from the group | Login stops; open session ends; delivery stops within five minutes | T19 |
| D6 | Relay attempt on 25 | Rejected | T6 |
| D7 | Submission without login | Rejected | T7 |
| D8 | Send as another user's address | Rejected | |
| D9 | Unknown recipient | Rejected during SMTP | T8 |
| D10 | Local round trip between two test mailboxes | Delivered, DKIM-signed | |
| D11 | GTUBE; blocked attachment type; EICAR when ClamAV is on | Rejected | |
| D12 | Quota | Over-quota mail refused with a clear error | |
| D13 | TLS floor | TLS 1.0 and 1.1 refused on 465, 587, 993 | |
| D14 | Tunnel filter | From the edge: SSH and other ports closed; a packet with a private source dropped; real client address in the logs | T4, T5 |
| D15 | Rate limits | Repeated failed logins are slowed and raise the alert | |
| D16 | IMAP idle for 30 minutes | Push still works | T15 |
| D17 | Large message both ways | Delivered up to the limit, refused above | T14 |
| D18 | Per-user send limit | Burst above the limit deferred | |

**External**

| # | Test | Pass when | 0.2 |
|---|---|---|---|
| E1 | Ports from outside | 25, 465, 587, 993 connect; nothing else | T2 |
| E2 | Certificate from outside | Valid on 25 and 993 | T3 |
| E3 | Inbound from Gmail and Outlook.com | Arrives; real sender address logged | T9 |
| E4 | Outbound to Gmail, Outlook.com, Yahoo | SPF, DKIM, DMARC pass; record inbox or junk | T12 |
| E5 | HELO and reverse DNS as the receiver sees them | Name and `edgeAddress`, IPv4 | T13, T20 |
| E6 | Client on the LAN | Connects to `mail.<mailDomain>` with a valid certificate | T22 |
| E7 | internet.nl mail test | STARTTLS, DKIM, DMARC, SPF pass; score recorded | |
| E8 | MTA-STS and TLS-RPT validators | Policy fetched and valid | |
| E9 | Certificate request over HTTP-01 for `mail.<mailDomain>` | Refused by CAA | |

**Drills**

| # | Drill | Pass when | 0.2 |
|---|---|---|---|
| R1 | Tunnel down, then up | Outbound queues at home and delivers; inbound resumes | T16 |
| R2 | Authentik down | Inbound deferred, not bounced; logins fail cleanly | T17 |
| R3 | VM reboot and HA move to the other node | Service returns without manual steps | |
| R4 | Edge rebuilt on a fresh server | Under 30 minutes from the script | |
| R5 | Restore to a scratch VM | Mailbox readable; time recorded | |
| R6 | Forced certificate renewal | Postfix and Dovecot serve the new certificate | |
| R7 | Mail volume full | Mail deferred, nothing lost, alert raised | |
| R8 | Key rotation: tunnel, DKIM, outpost token, bind secret | Each by runbook, no outage beyond a restart | |

**Evidence**

| # | Item | Artefact |
|---|---|---|
| C1 | Offboarding | D5 record with dates |
| C2 | Access review | List of `mail-users` and of root holders, signed off |
| C3 | Restore | R5 record |
| C4 | Incident exercise | Notes from one table-top run |
| C5 | Suppliers | List, processing agreements, provider account security |
| C6 | Risk acceptance | Section 11 residuals accepted by the owner |
| C7 | User notice | Section 13 text as sent |

**Nextcloud (N1):** webmail opens the mailbox without a second password prompt; a filter and a vacation reply work (0.2: T18).

### 15.3 Gates

| Gate | Before | Requires |
|---|---|---|
| G1 | B2 | S and the local part of F green; D6 to D12 green with the local test account |
| G2 | B3 | D1 to D5 green; `authBackend` is `ldap` |
| G3, exposure | Publishing MX | All F and D green; D14 green from the edge; no local account; R1 and R2 done (for the pilot domain, R1 by the watch F17 alone) |
| G4, pilot users | B6 | E green; alerts proven by F16 and D15; R5 done; user notice sent |
| G5, real domain | N2 | R14 and R16 closed; CAA published (R1 in full); C1 to C7 on file; DMARC at `reject` |

## 16. Build-out phases

All of B0 to B6 run without Nextcloud.

| Phase | Content | Exit |
|---|---|---|
| **B0** Decisions and proofs | Decide D3 and the rest of D9. Order the netcup VPS; check the address on blocklists before keeping it. Lock the domain at the registrar. Three proofs: (P1) nixos-mailserver `nixos-26.05` evaluates with the overrides of section 5; (P2) a dmz VM reaches `https://identity.<site domain>`; (P3) an LDAP bind through a hand-made outpost works with an app password and fails with the account password | Proofs recorded; VPS ordered |
| **B1** Module at home | Rewrite to section 8. VM in dmz, `authBackend: local`, one test account, placeholder domain. Backups, logs, alert path | G1 |
| **B2** Identity | `lib/authentik-ldap.sh`, outpost, `mail-users`, `revoke-sessions.sh`, token lifetime policy | G2 |
| **B3** Dark edge | Needs D2. Provision the VPS, tunnel, DNAT, firewall, anti-spoof (or the satellite mail role, per section 4.4). Certificate by DNS-01. No MX yet; tests by address | D14, F5 to F8, R1, R2 |
| **B4** Publish | Reverse DNS, A, MX, SPF, DKIM, DMARC `none`, CAA, SRV. First mail in and out | G3 before, E1 to E6 and E9 after |
| **B5** Hardening and operations | MTA-STS in testing mode, TLS-RPT, DANE if possible. Alert rules. `debianhost` for the edge. Drills R3 to R8. Runbooks, deletion procedure, evidence C1 to C7 | G4 |
| **B6** Pilot | Two to five informed users for two to four weeks at low volume. DMARC to `quarantine`, then `reject`. MTA-STS to enforce. SPF to `-all` | Clean DMARC and TLS reports; E7, E8 |
| **N1** Nextcloud | Webmail, filter editor, vacation replies; ManageSieve opens; sign-in method chosen | Nextcloud tests |
| **N2** Real domain | Move from the pilot domain | G5 |
| Later | Console section, `mailserver:smtp`, mail role on the satellite, second edge, promotion to foundation | Maintainer |

B2 comes before the edge on purpose: nothing with a static test password is ever reachable from the internet.

## 17. Alternatives considered

| Option | Why not |
|---|---|
| nginx stream with PROXY protocol on the edge | Needs a second listener set outside nixos-mailserver, and a proxy that can claim any client address |
| OIDC password grant in Dovecot | Broken for wrong passwords up to 2.4.5; no nixos-mailserver option. Revisit after a Dovecot release carries the fix |
| Outpost on the identity VM | A foundation change, and a dmz → mgmt path that main refuses |
| Mail edge on the foundation satellite | It forwards 80 and 443 only and ends its tunnel on OPNsense. A mail role is a foundation change; later |
| Stalwart | Maturity and vendor location; app passwords would live in the mail server; several operations features are in the paid edition |
| mox, Maddy | No Authentik login (mox); IMAP storage still beta and no spam filter (Maddy) |
| Mail on the VPS | Against principle 3 |
| Commercial relay or filter in front | Cost, and all mail passes a third party |

## 18. Decisions needed

| # | Decision | Owner | Needed by |
|---|---|---|---|
| D1 | Move the LDAP provisioning verbs into `authentik-controller` later | Foundation maintainer | After B6 |
| D2 | Where the tunnel ends: in the mail VM (section 4.2, no foundation work, no firewall-side bans) or on OPNsense through a satellite mail role (section 4.4, foundation work, full firewall coverage). If 4.4 is chosen but not yet built, whether the module may run on 4.2 in the meantime | Foundation maintainer | B3 |
| D3 | Pilot domain, different from the site domain, in its own DNS zone. Options: a low-cost real domain with free DNS hosting (preferred), or a free `dedyn.io` name from deSEC for the build-out. A subdomain of the site domain is ruled out: the internal wildcard answers every name under it with Caddy's address (checked 2026-11-19) | Module author | B0 |
| D4 | Edge: **decided.** A mail-only VPS, separate from any web satellite (proposed by the foundation maintainer), on netcup (EU, port 25 opened by the customer, reverse DNS in the control panel). Plan and address still to pick | Module author | B0 |
| D6 | `edgeClientPorts`: clients from the internet (default) or port 25 only | Module author | B3 |
| D7 | Encryption at rest: wait for ADR-051, or an in-guest encrypted volume. Gate for N2 | Module author with the maintainer | N2 |
| D8 | Off-site backup for the site | Module author | B5 |
| D9 | Retention. Backups: **decided**, 7 daily and 4 weekly. Still open: how long a mailbox is kept after a user leaves, and log retention | Module author | B0 |
| D10 | Token lifetime. Authentik caps every token at `default_token_duration` (30 minutes on main). Mail needs app passwords that last months: raise the site setting (it then applies to all tokens), or ask upstream for a per-intent limit | Foundation maintainer | B2 |

D5 of version 0.2 (stack) is settled: `collaboration`. A foundation-stack module must come from the official source.

## 19. Not verified

1. ~~That Caddy's access list for identity admits a dmz client (proof P2).~~ Verified 2026-11-20 from a dmz VM: `identity.<site domain>` resolves to the dmz gateway, the certificate verifies, and the API answers (200 public, 403 without a token). The outpost websocket with a real token is still part of P3.
2. ~~That a password stage with only the app-password backend refuses account passwords (proof P3).~~ Verified 2026-11-20 (`proofs/p3/`): with Authentik 2026.8.5 and a direct-bind outpost, the app password binds and searches; the account password and a wrong password get `Invalid credentials (49)`. The outpost does not answer the whoami extended operation, which mail servers do not use. Run from the mothership with a nixpkgs outpost build (2026.5.6); the dmz path with the pinned image is checked in B2.
3. ~~Authentik's default lifetime for user-created app passwords.~~ Checked 2026-11-20: the system setting `default_token_duration` is `minutes=30` and is also the maximum; a token with a later expiry is refused. App passwords that last 180 days need that setting raised, which applies to every token on the site. Decision D10.
4. ~~The exact `ldap.attributes` and filter values that let users log in by mail address.~~ Verified in B2 (2026-11-21): `attributes = { uuid = "uid"; username = "mail"; mail = "mail"; }`, filters `(&(mail=…)(memberOf=cn=mail-users,ou=groups,<base>))`. A new member is seen within the outpost's search refresh, about five minutes.
5. That NixOS's strict reverse-path check accepts tunnel traffic under the policy rule.
6. That NixOS issues its placeholder certificate when the DNS credential is still absent, so the first activation succeeds.
7. That the dmz default egress passes the WireGuard UDP port.
8. That `debianhost` reaches the VPS from the mothership as described.
9. ~~How long a direct bind takes per login.~~ About 300 ms in P3. Whether mail clients notice is still open.
10. Where the MTA-STS policy file is best published for a domain that is not the site domain.
11. The reputation of the address the provider assigns.
12. The site's Proxmox storage encryption and off-site backup state. Neither was inspected.
13. The legal statements in section 12.
14. That one module can be pruned on a shorter schedule than the site's PBS job, which keeps 14 daily and 8 weekly by default. The module field takes a single duration.

## 20. Corrections to version 0.2

| 0.2 said | Finding |
|---|---|
| The draft "never exchanged real mail with the internet" | The July README records live inbound, LDAP login and webmail; outbound was blocked |
| Variant A needs a foundation change | Not needed: the module can create the Authentik objects itself |
| Variant A egress: TCP 9000 to identity | Main refuses dmz → mgmt pinholes |
| Variant A risk: the real password in every client | The outpost accepts app passwords |
| Variant A offboarding is immediate | Only with direct bind; cached bind keeps working until the session expires |
| Variant B has "one open bug" | Present in every release to 2.4.5; fix on main only. It also lets a disabled user in through stale cache entries |
| Dovecot's PROXY setting is `inet_listener_haproxy` | It is `haproxy = yes` inside an `inet_listener`. No longer used |
| `dependsOn` includes `network:dns` and `network:rules` | `network:dns` requires an `ip` and is dropped; `network:rules` stays, for the pinhole to the log receiver |
| `provides: mailbox` from the start | Needs service scripts; deferred |
| Console section through "one small command on the mothership" | A module's console file may only name an existing manager verb |
| Alerts go to an outside mailbox | Main mails from a Proxmox node straight to the MX, which this site's ISP may block |
| "Encrypt the VM's storage" | Main has no mechanism; ADR-051 is proposed and node-level |
| Main at `9b67146` | Now `62ebaa99`; no change to identity, satellite or templates in between |

Also found: `mailserver.nix` in the snapshot carries a real domain where the placeholder should be, left there by the in-place substitution.

## 21. Sources

- Module snapshot `Community/src/AndreasJe/mail`, 2026-07-12, and `Next.md` 0.2.
- TAPPaaS main `62ebaa99`: schemas, `install-module.sh`, `update-module.sh`, `update-os.sh`, templates, network zones and rules, identity, `authentik-controller`, `identity-manager`, satellite, `debianhost`, logging, backup, console, coturn, nextcloud, ADR-010, 021, 034, 050, 051.
- nixos-mailserver, branch `nixos-26.05`, commit `b3e735a8`: options, release notes, migrations.
- Dovecot documentation repository (2026-11-16): HAProxy, OAuth2, master users, quota, 2.3 to 2.4 upgrade; core commit `b01ee93e`.
- Authentik documentation: LDAP provider, password stage, outposts; release list.
- Postfix `postconf(5)`.
- Nextcloud Mail source, v5.13.3 and main.
- Google, Yahoo and Microsoft sender requirements.
- Hetzner, netcup, OVH and IONOS documentation on port 25 and reverse DNS.
- Pro Custodibus: WireGuard port forwarding with policy routing; performance tuning.
