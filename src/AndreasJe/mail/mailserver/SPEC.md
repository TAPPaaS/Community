# TAPPaaS mail module: specification

Version 0.6, 2026-11-23. Status: draft. Not yet reviewed by the module author or the foundation maintainer.

Supersedes `Next.md` (version 0.2). Checked against TAPPaaS main at `62ebaa99` (2026-11-17), the module snapshot of 2026-07-12, and upstream sources read on 2026-11-18 (section 21). Nothing in this document has been built or run.

## Changes from 0.2 (rows 1 to 10: version 0.3; row 11 and later: 0.4)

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
| 11 | D2 decided: satellite or direct, tunnel no longer in the VM. `network:nat` returns (natRules for 25, 465, 587, 993, added at B3); sections 4, 8, 9, 10, 11, 15 to 19 follow | Foundation maintainer's decision |

## 1. Summary

The July module ran live at home with LDAP login and Nextcloud webmail. It never delivered to the internet reliably, because the home ISP blocks outbound port 25, and it was written against tooling that main no longer has.

The rebuilt module:

- keeps Postfix, Dovecot 2.4 and Rspamd, with ClamAV optional;
- keeps all mail at home, in one VM in the dmz zone;
- reaches the internet directly through the cluster's WAN address, or through the foundation satellite when the site cannot do mail itself;
- takes identity from Authentik and adds no user store, admin UI or webmail of its own;
- is a community module with no foundation changes.

Build-out phases B0 to B6 (section 16) give a working, hardened mail system for a pilot domain without Nextcloud. Webmail, the filter editor and vacation replies arrive later in phase N1.

This is the test profile. Section 12 lists what stands between it and regulated use.

## 2. Principles

1. **Single purpose.** The module stores and moves mail.
2. **No foundation changes.** Nothing under `src/foundation` is modified.
3. **Mail content stays at home.** The satellite stores no mail and holds no TLS or DKIM key.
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
| Direct and Satellite scenarios (section 4.2) | |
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
  SAT[Satellite module VPS<br/>Satellite scenario only]
  subgraph Site[TAPPaaS site]
    OPN[OPNsense<br/>rules, IDS, bans<br/>natRules 25, 465, 587, 993]
    subgraph VM[mailserver VM, dmz]
      PF[Postfix]
      DC[Dovecot 2.4]
      RS[Rspamd, ClamAV optional]
      OP[Authentik LDAP outpost<br/>127.0.0.1 only]
    end
    CADDY[Caddy on the dmz gateway]
    AK[Authentik, mgmt]
  end
  MTA -->|25| SAT
  CL -->|465, 587, 993| SAT
  SAT -->|WireGuard, no source NAT| OPN
  MTA -.->|Direct: site WAN| OPN
  CL -.->|Direct: site WAN| OPN
  OPN -->|forward| PF
  PF -->|outbound 25, IPv4| OPN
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
| OPNsense | Forwards the mail ports to the VM (`network:nat`). Its firewall rules, IDS and bans apply to mail traffic |
| Satellite module | Satellite scenario only: public IPv4 and WireGuard tunnel to OPNsense. Stores no mail and holds no TLS or DKIM key |

The VM runs no WireGuard client. The edge is the satellite module or OPNsense's WAN.

### 4.2 The edge

| | Direct | Satellite |
|---|---|---|
| Use when | The cluster's own WAN address can do mail (TAPPaaS hosted at Hetzner or netcup, a business ISP) | Direct is not possible: home ISP blocks port 25, no reverse DNS |
| Public address | The site's WAN address | The satellite's public IPv4 |
| Inbound | OPNsense forwards TCP 25, 465, 587, 993 from its WAN to the VM, through the module's `network:nat` natRules | The satellite forwards the same ports through its WireGuard tunnel to OPNsense, which forwards them to the VM exactly as in Direct |
| Outbound port 25 | Leaves through the WAN | Policy-routed through the satellite, source-NATed to its public IPv4 (SPF, PTR) |
| Reverse DNS | Set at the WAN provider | Set by the operator at the VPS provider |

The satellite is the TAPPaaS foundation `satellite` module. Its mail forwarding is being built by the foundation maintainer (tracked in a TAPPaaS issue). Requirements on it:

- No source NAT inbound, so the VM sees the real client address.
- Replies go back through the tunnel (reply-to routing).
- Outbound TCP 25 from the mail VM is policy-routed through the satellite and source-NATed to its public IPv4.
- IPv4 only.

**One name.** `mail.<mailDomain>` is the MX target, the HELO name, the certificate name and the reverse DNS of the public address.

### 4.3 Listeners and firewall on the mail VM

One listener set. There are no proxy twins.

| Interface | Open TCP ports | Source |
|---|---|---|
| Zone NIC | 25, 465, 587, 993 | Internet clients, through the OPNsense forwards |
| Zone NIC | 22 | Mothership (mgmt reaches dmz by zone policy) |
| Loopback | 3389 | Postfix and Dovecot to the outpost |

Rules that must hold:

1. Ports 110, 143, 995 and 4190 are closed everywhere. POP3 is off; ManageSieve stays off until N1.
2. SSH is reachable from mgmt only, never from the internet.
3. The VM does not forward. Podman turns forwarding on, so the forward chain drops everything.
4. The edge (satellite tunnel, OPNsense WAN) is never in Postfix `mynetworks` or in a Dovecot trusted network.
5. Postfix uses `inet_protocols = ipv4`. No AAAA record is published.
6. LAN clients use `mail.<mailDomain>` like outside clients. Satellite: they leave through the WAN to the satellite and come back through its tunnel. Direct: they hit the site's own WAN address, so OPNsense needs NAT reflection for the mail ports, or a host override for `mail.<mailDomain>` to the VM. No `ingress` pinhole is declared.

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
| Dovecot auth cache | Off by default. `loginCacheSeconds` turns it on at the cost of slower revocation (`docs/performance.md`) |
| Who has a mailbox | Members of the instance's Authentik group, managed with `identity-manager`: `mail-users` for `mailserver`, `mail-users-<environment>` for `mailserver-<environment>`. The LDAP application is bound to that group |
| Mailbox address and login name | `<Authentik username>@<mailDomain>` of that instance. The address is never taken from the user's Authentik e-mail, so one user has a mailbox in every environment whose group they are in. Dovecot rewrites every login name to `<local part>@<mailDomain>`: the bare username works, another domain does not exist |
| Service account | `<instance>-bind`, used by Postfix and Dovecot for lookups. Its secret is a non-expiring app password |
| Role addresses | `postmaster@` and `abuse@` always exist and forward to `postmasterTarget` |
| Bring-up only | `authBackend: "local"` gives two generated test accounts. It is never the default, and publishing the DNS records refuses it |

### 6.2 Provisioning

`lib/authentik-ldap.sh` on the mothership creates, idempotently and named after the instance (so each environment's mail server has its own set): the group, the bind flow, the LDAP provider and application, the group binding, the outpost and the service account. It uses the Authentik API with the credential helper main already ships. It writes the outpost token and the bind secret to `/etc/secrets/` on the VM.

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
- The outpost token and the lookup account on the VM can read the whole Authentik directory: every account and group of the site, with addresses, membership and the superuser flag, not only the members of the mail group. A compromised mail VM exposes that. Passwords are not readable.
- Authentik caps every token at 30 minutes by default (`default_token_duration`). The intended policy for app passwords is 180 days; see D10.

## 7. User-facing features

| Need | Provided by | When |
|---|---|---|
| App passwords | Authentik user settings | B2 |
| Reading and sending mail | Any IMAP client, set up from SRV records | B4 |
| Server-side spam folder | Dovecot Sieve, fixed rule | B1 |
| Webmail, filter editor, vacation replies | Nextcloud Mail | N1 |

N1 has one design point settled by today's facts: Nextcloud's zone cannot open a connection into the dmz, so it reaches the mail server through the public mail address like any client. A master password limited to Nextcloud's internal address is therefore not possible. N1 chooses between Nextcloud Mail's OIDC sign-in (in its 6.0 line, documented against Authentik and Dovecot 2.4) and per-user app passwords.

## 8. Module contract

### 8.1 `mailserver.json`

| Field | Value |
|---|---|
| `kind` | `vm` |
| `stack` | `collaboration` (environment-scoped, as main's coturn) |
| `zone0` | `dmz` |
| `dependsOn` | `cluster:vm`, `cluster:ha`, `templates:nixos`, `backup:vm`, `network:rules` (it opens the pinhole to the log receiver), `network:nat` (natRules for TCP 25, 465, 587, 993). The natRules are added only at B3 (exposure), not before: adding them earlier exposes the server from the site's WAN |
| `integratesWith` | `logging:logs` |
| `provides` | none until N1 |
| `egress`, `ingress`, `ip` | none |
| `natRules` | none until B3, then TCP 25, 465, 587, 993 to the VM |
| `config."cluster:vm"` | `cputype: x86-64-v3`; memory 2048 without ClamAV, 4096 with; disk per section 10 |
| Backup retention | Five weeks (`backup-manager modify mailserver --retention 5w` after install): 7 daily and 4 weekly restore points (D9). The site default is seven years. Not in the module JSON: the installer writes the `backup:vm` block itself |

The retired `tier` field is dropped. The dmz zone reaches the internet by default, which covers ACME, DNS and the outpost image.

### 8.2 Module fields (`fields.json`, module tier)

Defaults are the strict choice; each loosening is a field, and `docs/performance.md` says what it costs.

| Field | Default | Meaning |
|---|---|---|
| `mailDomain` | none | Mail domain. Required for real use. Never falls back to the site domain |
| `authBackend` | `ldap` | `ldap`, or `local` for a bring-up with two test accounts |
| `postmasterTarget` | none | Mailbox that receives `postmaster@` and `abuse@` |
| `mailQuota` | `5G` | Per-mailbox quota |
| `virusScanning` | `true` | ClamAV through Rspamd |
| `smtpLimits` | `true` | Per-client limits on connections, messages and login attempts |
| `sendLimitPerHour` | `200` | Messages one logged-in user may send per hour; `0` lifts it |
| `loginCacheSeconds` | `0` | How long a successful login is remembered before Authentik is asked again |
| `dmarcPolicy` | `quarantine` | Published DMARC policy: `none`, `quarantine` or `reject` |
| `acmeDnsProvider` | `desec` | lego DNS provider for the DNS-01 challenge |
| `dnsHost` | as `acmeDnsProvider` | DNS host that `lib/dns-records.sh publish` writes to |
| `dkimSelector` | `mail` | Selector of the DKIM key. Changing it rotates the key; the old record stays until removed |
| `mtaStsMode` | `enforce` | MTA-STS policy for inbound mail: `enforce`, `testing` (report only) or `none` |
| `acmeChallengeAlias` | none | Name in another zone that takes the certificate challenge: `_acme-challenge.mail` is published as a CNAME to it, `acmeDnsProvider`'s credential belongs to that zone, and the VM holds no credential for the mail domain's DNS |
| `outpostImage` | set by `pre-update.sh` | The outpost image at Authentik's version, pinned by digest |

`mailserver.nix` reads them from `./mailserver.json`.

### 8.3 Files

| File | Content |
|---|---|
| `mailserver.json`, `fields.json` | Sections 8.1 and 8.2 |
| `mailserver.nix` | Imports the TAPPaaS baseline; mail stack; firewall; outpost container; placeholder domain `invalid.example` when no field is set |
| `mailserver-alerts.json` | Alert rules, section 10.2 |
| `install.sh`, `update.sh` | Secrets, Authentik objects, DNS records. No Nix push and no rebuild; `templates:nixos` does both |
| `test.sh` | Fast and deep tiers, section 15 |
| `revoke-sessions.sh` | Ends a user's IMAP sessions; called by `identity-manager` |
| `lib/authentik-ldap.sh`, `lib/dns-records.sh` | Section 6.2 and section 9 |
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

The site's own DNS credential is never copied to this VM.

## 9. DNS and deliverability

Published for `mailDomain` by `lib/dns-records.sh`:

| Record | Value |
|---|---|
| A `mail` | The public address of the scenario: the satellite's IPv4, or the site's WAN address. No AAAA. Never proxied |
| MX | `mail.<mailDomain>` |
| SPF | `v=spf1 mx -all` on the domain, and `v=spf1 a -all` on `mail` for receivers that check the HELO name |
| DKIM | Rspamd's public key, 2048-bit |
| DMARC | `p=none` with reports to `postmaster@`, tightened in B6 |
| CAA | On `mail`, not on the domain: `issue "letsencrypt.org; validationmethods=dns-01"`, and the ACME account URI. It binds the mail certificate and nothing else of a domain that also carries a site |
| Challenge alias | With `acmeChallengeAlias`: `_acme-challenge.mail` CNAME to that name |
| TLSA (DANE) | In a DNSSEC-signed zone: `_25._tcp.mail` `3 1 1` with the digest of the certificate's key. The key is kept across renewals (`--reuse-key`), so the record changes only when the certificate is issued anew (a change of its settings, a VM rebuilt without its state); `update.sh` then publishes the new one |
| SRV | `_imaps._tcp`, `_submissions._tcp`, `_submission._tcp` pointing at `mail` |
| MTA-STS | `_mta-sts` TXT with the policy's id, and the policy file at `https://mta-sts.<domain>/.well-known/mta-sts.txt`: mode `enforce`, `mx: mail.<domain>`, one week. `mtaStsMode` loosens it to `testing` or `none` |
| TLS-RPT | `_smtp._tls` with a report address |
| TLSA | B5, only with a signed zone and a reused certificate key |

Why CAA matters here: the A record points at the public address, so whoever controls it (the satellite VPS, or the site's WAN) could otherwise pass an HTTP challenge and obtain a valid certificate for `mail.<mailDomain>`. Restricting issuance to DNS-01 closes that.

The MTA-STS policy file is served from the home site through Caddy, never from the satellite: the mail VM serves the one file on port 8080, and `network:proxy` publishes it as `mta-sts.<mailDomain>` with the site's certificate. `pre-update.sh` sets that name from `mailDomain` and closes the route while there is no mail domain. For a mail domain outside the site's domain the name needs its own public record and certificate (`proxyTls`); that case is not verified.

Set by the operator at the provider of the public address: reverse DNS, and in the Satellite scenario the default firewall rule that blocks outbound port 25 removed in the server control panel (netcup).

A new address has no reputation. Mail to Microsoft mailboxes may be junked or refused in the first weeks.

## 10. Operations

### 10.1 Baseline

| Area | Specification |
|---|---|
| Updates | TAPPaaS's nightly sweep, with snapshot, test and rollback. Re-pin nixos-mailserver at each NixOS release |
| Satellite patching | The satellite module's own nightly sweep |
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

### 10.2 Alerts (`mailserver-alerts.json`)

| Rule | Trigger |
|---|---|
| Login brute force | Failed logins from one address above a threshold |
| Login failures per account | Failed logins for one mailbox above a threshold |
| Queue stuck | Deferred mail older than four hours |
| Refusals | Rejections by one receiving domain above a threshold |
| Satellite tunnel down | Owned by the satellite module's pulse |
| Outpost down | Outpost unhealthy or version mismatch |
| Certificate | Fewer than 14 days left |
| Disk | Mail volume above 80 % |
| Blocklist | The public mail address listed (checked by `test.sh`, fast tier) |

Alerts go to the site owner through main's notifier, which mails from a Proxmox node directly to the recipient's MX. At a site whose ISP blocks port 25 that mail may never leave. Test F16 checks delivery to an outside mailbox before anything else depends on it.

### 10.3 Known limitations

- **Home down, or the satellite tunnel down.** Mail cannot be read. Senders retry for days. There is no backup MX.
- **Site domain as mail domain.** Works from outside. Inside the site, internal DNS answers every name under the site domain with Caddy's address and nothing for its TXT and MX records. Two consequences: `mail.<site domain>` does not reach the mail server from the site's own networks until the foundation forwards the mail ports there (TAPPaaS issue #964), and the VM runs its own validating resolver, which sees the domain's public records (tests F19, F20). Do not edit the Unbound zone; two site-wide DNS outages came from attempts (`docs/internal-dns-split-horizon-issue.md`).
- **Console.** The module gets the standard page. A tailored section needs a manager verb in foundation, so it is a later proposal.

## 11. Security: risk register

Written as the case against the design. "Phase" is where the control lands.

| # | Hole | Control | Residual | Phase |
|---|------|---------|----------|-------|
| R1 | The VPS or its provider obtains a certificate for `mail.<domain>` and intercepts IMAP and submission | CAA limited to DNS-01 and the ACME account; certificate transparency watch (F17). The pilot domain's free DNS host offers no CAA, so there the watch alone covers R1 | Low | B4 |
| R2 | The satellite strips STARTTLS on port 25 and reads inbound mail | MTA-STS enforce, TLS-RPT; DANE where the zone is signed | Senders that honour neither | B5, B6 |
| R3 | The satellite forges an internal source address to pass an address-based trust rule | OPNsense firewall rules on the forwarded path; no trust rule keyed on address | Low | B3 |
| R4 | The satellite reaches other ports or routes into the dmz | natRules for four ports only; OPNsense rules and zone policy; forward chain drop on the VM | Low | B3 |
| R5 | A compromised satellite sends mail that passes SPF | DKIM-signed mail only from home; DMARC `reject`; satellite hardening and rebuild | SPF-aligned forgery stays possible | B6 |
| R6 | The DNS credential on a dmz VM lets an attacker rewrite the site's DNS | Token limited to the mail domain's zone; site credential never on the VM. The pilot's DNS host (Dynu) has account-wide keys only, so there the key reaches every domain on that account: keep nothing else on it | Mail domain DNS only; for the pilot, the Dynu account | B1 |
| R7 | The account password ends up in every mail client | Bind flow accepts app passwords only | None | B2 |
| R8 | A stolen app password gives full mailbox access with one factor | Expiry, per-device passwords, revocation, login alerts, natRules limited to port 25 for stricter sites | Single factor remains | B2 |
| R9 | Password guessing on 587 and 993 | Dovecot login penalty, Postfix limits, alert rules. No ban tool on the VM: OPNsense bans apply to the mail path | App passwords are long and random, so guessing is not the realistic threat | B3, B5 |
| R10 | A disabled user keeps access through cached sessions | Direct bind, no Dovecot auth cache, `revoke-sessions.sh` | Up to five minutes of delivery | B2 |
| R11 | Mail VM compromise exposes all mailboxes, the DKIM and TLS keys | Minimal services, nightly patching, dmz isolation, no path into mgmt | High impact, by nature | B1 |
| R12 | Mail VM compromise exposes the user directory through the outpost | None that narrows it: the outpost's token and the lookup account read the whole Authentik directory (every account and group, with addresses and the superuser flag), not only the mail group. Verified 2026-11-22. dmz isolation, patching, confined outpost; token rotation in the rebuild runbook | **Names, addresses and group membership of every user of the site.** No passwords. Foundation proposal: a directory endpoint that is not on the module's VM | B2 |
| R13 | The mail VM attacks Authentik over the path it needs | It uses the same published endpoint the internet already reaches; no mgmt pinhole | As for any internet client | B2 |
| R14 | Theft or seizure of the home server | Encryption at rest. Main has none yet (ADR-051 is proposed) | **Open.** Gate for the real domain, D7 | N2 |
| R15 | Backups hold every mailbox for seven years by default | Explicit retention; PBS client-side encryption; key escrow on the mothership | Per D9 | B1 |
| R16 | No off-site backup: one fire loses all mail | Off-site copy per main's backup design | **Open** until the site has one, D8 | B5 |
| R17 | A compromised account sends spam and burns the address reputation | Per-user rate limit, sender-login match, refusal alert | One burst | B1, B5 |
| R18 | Outbound falls back to IPv6 or a wrong address | IPv4 only; Satellite: outbound 25 policy-routed and source-NATed to the satellite; fast-tier check of the visible address | Low | B3 |
| R19 | Outpost and Authentik versions drift apart after an identity upgrade | Version check in `test.sh`, alert | Login outage until re-pin | B2 |
| R20 | Supply chain: nixos-mailserver, the outpost image, the satellite image | Pin by commit, hash and digest; satellite module's nightly patching | Upstream compromise | B1 |
| R21 | Alerts depend on a mail path that is itself blocked | Delivery test to an outside mailbox | Per F16 | B1 |
| R22 | Administrators can read every mailbox | Root limited to the installer group; written rule on mailbox access; SSH logins in the logs | Inherent without end-to-end encryption | B5 |
| R23 | The domain is hijacked at the registrar or DNS provider | Registrar lock, multi-factor on both accounts, DNSSEC where offered | Provider compromise | B0 |
| R24 | Mailboxes of departed users are never deleted | Deletion procedure with a stated period | Per D9 | B5 |
| R25 | A real domain or secret is committed again | Settings from JSON; static test S6 | Low | B1 |
| R26 | Flood through the public address saturates the line | OPNsense limits and Postfix limits | A determined flood wins | B3 |
| R27 | Bounces to forged senders (backscatter) | Unknown recipients refused during SMTP; Authentik outage defers | Low | B2 |

## 12. Compliance

Orientation for the module author, not an audit and not legal advice. Certification applies to an organisation's management system. The module can supply technical controls and evidence; policies, risk acceptance, training and supplier contracts are the operator's work and are marked "Owner".

### 12.1 ISO/IEC 27001:2022, Annex A

| Control | Met by | State |
|---|---|---|
| 5.9, 5.10 Inventory, acceptable use | Module JSON and console inventory; user notice (section 13) | Built, B5 |
| 5.14 Information transfer | TLS floors, MTA-STS, DKIM, DMARC | B4 to B6 |
| 5.15 to 5.18 Access, identity, authentication, rights | Authentik group, app passwords with expiry, offboarding hook, access review each quarter | B2; review is Owner |
| 5.19 to 5.23 Suppliers and cloud services | Supplier list: satellite VPS (Satellite scenario), DNS and registrar, Let's Encrypt, upstream projects. Processing agreement with the VPS and DNS providers. Exit by satellite replacement | Owner, B0 and B5 |
| 5.24 to 5.28 Incidents | Alert rules, runbooks, logs as evidence | B5; process is Owner |
| 5.29, 5.30 Continuity | Queueing at senders, restore drill, stated recovery time | B5. **Gap:** single site, single public address |
| 5.31 to 5.34 Law, records, personal data | Explicit retention, deletion procedure, record of processing | B5, Owner |
| 5.37 Operating procedures | `INSTALL.md`, runbooks | B5 |
| 7.1 to 7.14 Physical | Private home | **Gap.** Compensated only by R14 and R16 once closed |
| 8.2, 8.3 Privileged access | Key-only SSH from the mothership, no admin interface, installer group | Built |
| 8.5 Secure authentication | App passwords, direct bind | **Gap:** no multi-factor for mail clients |
| 8.7 Malware | Rspamd, attachment blocking, optional ClamAV | B1 |
| 8.8 Vulnerabilities | Nightly sweep, re-pin per release; the satellite's own sweep | B1, B5 |
| 8.9, 8.32 Configuration and change | Declarative files in git, snapshot and rollback on update | Built |
| 8.10 Deletion | Mailbox purge procedure | B5 |
| 8.12 Data leakage prevention | None | **Gap**, stated to users |
| 8.13 Backup | PBS, encrypted, restore drill | B1, B5; off-site per R16 |
| 8.14 Redundancy | `cluster:ha` for the VM | **Gap:** public address and MX are single |
| 8.15 to 8.17 Logging, monitoring, time | Loki, alert rules, time sync | B1, B5 |
| 8.20 to 8.22 Network security and segregation | dmz, OPNsense rules and IDS, VM firewall | B3 |
| 8.24 Cryptography | TLS policy, DKIM 2048, WireGuard, key locations and rotation in a runbook | B4, B5; at rest per R14 |
| 8.25 to 8.31 Secure development, testing, separation | Test tiers of section 15; pilot domain separate from production | B1 onwards |

### 12.2 ISO/IEC 27017

The operator has two roles.

**As cloud customer of the VPS provider (Satellite scenario):**

| Control | Met by |
|---|---|
| CLD.6.3.1 Shared roles | Written split: provider owns hardware, hypervisor and network; operator owns OS, ruleset and keys |
| CLD.8.1.5 Removal of assets | Destroy the server, rotate the tunnel keys, repoint DNS. The edge holds no mail |
| CLD.9.5.1, CLD.9.5.2 Segregation and hardening | Minimal Debian, default-drop ruleset, key-only SSH, no other service |
| CLD.12.1.5 Administrator security | Multi-factor on the provider account, scoped API tokens, rebuild runbook |
| CLD.12.4.5 Monitoring | Satellite tunnel and blocklist checks, provider status feed |
| CLD.13.1.4 Virtual and physical network alignment | Satellite forwards, OPNsense natRules and VM firewall; provider firewall as second layer |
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
| Processor agreements (Art. 28) | Needed with the DNS provider, and with the VPS provider in the Satellite scenario. The satellite sees addresses, and content of mail sent without TLS |
| Record of processing (Art. 30) | One entry for mail; Owner |
| Security (Art. 32) | Sections 10 and 11 |
| Breach notification (Art. 33) | 72 hours; runbook in B5 |
| Storage limitation, erasure (Art. 5, 17) | D9 sets mailbox and backup retention. Backups cannot delete one mailbox; the period must be short enough to accept that |
| Transfers | None when both providers are in the EU |
| Access to mailboxes by administrators | A written rule on who may open a mailbox and when; Owner |

### 12.5 What regulated use still needs

A server room instead of a home; a second public address and MX; mailbox redundancy (Dovecot 2.4 CE has no replication); retention, legal hold and journaling; multi-factor for client access; on-call monitoring; a tested incident plan; periodic penetration tests.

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
| Satellite | Satellite module with its mail forwarding (needs the foundation extension) | B3 |
| NAT | `network:nat` natRules for 25, 465, 587, 993 | B3 |
| DNS | `lib/dns-records.sh` with the mail-zone token | B4 |
| Web | MTA-STS policy file published through Caddy | B5 |
| Console | Standard module page | B1 |
| Nextcloud | Mail app account setup, Sieve, `provides: mailbox` if a service is needed | N1 |
| Other modules' outbound mail | `mailserver:smtp`, separate design | Later |

Order of work inside `update.sh`: read fields; ensure secrets; ensure Authentik objects (when `authBackend` is `ldap`); declare natRules (from B3); publish DNS records (when `mailDomain` is real); print what is still manual. Every step is idempotent and skips cleanly when its inputs are missing, so the same script serves B1 to B6.

## 15. Test structure

### 15.1 Tiers

| Tier | Runs | Where | Rule |
|---|---|---|---|
| S Static | Before every commit | Checkout | No VM needed |
| F Fast | `test.sh`; before and after every update | Mothership → VM | Read-only, under two minutes, safe at any time |
| D Deep | `test.sh` with `TAPPAAS_TEST_DEEP=1` | Mothership → VM | May create test mail and a test user; cleans up |
| E External | `tests/external.sh` and named public testers | Outside the site | Only after the exposure gate |
| R Drills | By hand, on a schedule | Live system | Each leaves a dated record |
| C Evidence | Checklist | Documents | Each item names its artefact |

Port 25 leaves the home blocked, so the mothership cannot probe inbound SMTP from outside. External port-25 tests run from a third host or a public tester.

### 15.2 Catalogue

"0.2" is the test number in `Next.md`.

**Static**

| # | Test | Pass when |
|---|---|---|
| S1 | `bash -n` and shellcheck on all scripts | Clean |
| S2 | `module-manager validate`, `jq` on JSON files | Clean |
| S3 | Nix evaluation of `mailserver.nix` with sample fields | Evaluates |
| S4 | nixos-mailserver branch against the templates channel | Equal |
| S5 | `natRules` in the module JSON | Exactly TCP 25, 465, 587, 993 |
| S6 | Repository scan | No domain but `invalid.example`, no secret |

**Fast**

| # | Test | Pass when | 0.2 |
|---|---|---|---|
| F1 | Services | Postfix, Dovecot, Rspamd, outpost active | |
| F2 | Listeners | Exactly 25, 465, 587, 993 and 22 on the zone NIC; 3389 on loopback | T21 |
| F3 | Closed ports | 110, 143, 995, 4190 closed | T21 |
| F4 | Certificate | Name correct, more than 14 days left | T3 |
| F5 | Public ports | The public address answers on exactly 25, 465, 587, 993 | |
| F6 | Client address | Mail VM logs show the real client IP (no SNAT) | |
| F7 | Visible address | Outbound mail leaves with the scenario's public address: SPF pass, PTR match | T20 |
| F8 | Forwarding | Nothing else is forwarded | |
| F9 | DNS | MX, A, SPF, DKIM, DMARC, CAA, SRV, reverse DNS match | T1 |
| F10 | Queue | No message older than four hours | |
| F11 | Disk | Mail volume under 80 % | |
| F12 | Outpost | Version equals Authentik's; service account bind works | |
| F13 | Backup | Last snapshot younger than 26 hours | |
| F14 | Blocklists | The public mail address is not listed | |
| F15 | Satellite | Covered by the satellite module's own test | |
| F16 | Alert path | A test notice sent with `site-notify.sh` reaches the outside mailbox (first run, then monthly). On a site whose provider blocks port 25 this needs `site-relay.sh`: the nodes relay through the mail server | |
| F17 | Certificate transparency | Every certificate for `mail.<mailDomain>` in the CT logs (crt.sh) was issued to the site's ACME account | |
| F18 | Hardening | No packet forwarding; secrets readable by root only; no bring-up passwords left; the outpost container unprivileged, read-only and pinned by digest; the per-client and per-user limits on | |
| F19 | Resolver | The VM resolves the site's internal names and sees the mail domain's own SPF record. Its resolver resolves public names itself and validates DNSSEC; only `*.internal` and Authentik's name go to the zone resolver | |
| F20 | DANE | In a signed zone: the TLSA record matches the server's key (with F9), and the server finds it through its own resolver, which proves the DNSSEC validation that verifying other servers' DANE records depends on | |
| F21 | MTA-STS | The policy is served under the domain's name with a certificate that verifies, in the configured mode, naming `mail.<mailDomain>`; its DNS record is part of F9 | |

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
| D14 | Closed ports | From the internet: SSH and other ports on the public address are closed | T4, T5 |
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
| E5 | HELO and reverse DNS as the receiver sees them | Name and the public address, IPv4 | T13, T20 |
| E6 | Client on the LAN | Connects to `mail.<mailDomain>` with a valid certificate | T22 |
| E7 | internet.nl mail test | STARTTLS, DKIM, DMARC, SPF pass; score recorded | |
| E8 | MTA-STS and TLS-RPT validators | Policy fetched and valid | |
| E9 | Certificate request over HTTP-01 for `mail.<mailDomain>` | Refused by CAA | |

**Drills**

| # | Drill | Pass when | 0.2 |
|---|---|---|---|
| R1 | Satellite tunnel down, then up | Outbound queues at home and delivers; inbound resumes | T16 |
| R2 | Authentik down | Inbound deferred, not bounced; logins fail cleanly | T17 |
| R3 | VM reboot and HA move to the other node | Service returns without manual steps | |
| R4 | Satellite rebuilt on a fresh server (Satellite scenario) | Mail flows again after the DNS repoint; the satellite module's runbook | |
| R5 | Restore to a scratch VM | Mailbox readable; time recorded | |
| R6 | Forced certificate renewal | Postfix and Dovecot serve the new certificate | |
| R7 | Mail volume full | Mail deferred, nothing lost, alert raised | |
| R8 | Key rotation: DKIM, outpost token, bind secret | Each by runbook, no outage beyond a restart | |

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
| G3, exposure | Publishing MX | All F and D green; D14 green from the internet; no local account; R1 and R2 done (for the pilot domain, R1 by the watch F17 alone) |
| G4, pilot users | B6 | E green; alerts proven by F16 and D15; R5 done; user notice sent |
| G5, real domain | N2 | R14 and R16 closed; CAA published (R1 in full); C1 to C7 on file; DMARC at `reject` |

## 16. Build-out phases

All of B0 to B6 run without Nextcloud.

| Phase | Content | Exit |
|---|---|---|
| **B0** Decisions and proofs | Decide D3 and the rest of D9. Order the netcup VPS; check the address on blocklists before keeping it. Lock the domain at the registrar. Three proofs: (P1) nixos-mailserver `nixos-26.05` evaluates with the overrides of section 5; (P2) a dmz VM reaches `https://identity.<site domain>`; (P3) an LDAP bind through a hand-made outpost works with an app password and fails with the account password | Proofs recorded; VPS ordered |
| **B1** Module at home | Rewrite to section 8. VM in dmz, `authBackend: local`, one test account, placeholder domain. Backups, logs, alert path | G1 |
| **B2** Identity | `lib/authentik-ldap.sh`, outpost, `mail-users`, `revoke-sessions.sh`, token lifetime policy | G2 |
| **B3** Satellite | Install the satellite module with its mail forwarding (needs the foundation extension). Declare natRules. Certificate already done (DNS-01, B2). No MX yet; tests by address | F5 to F8, D14, R1, R2 |
| **B4** Publish | Reverse DNS, A, MX, SPF, DKIM, DMARC `none`, CAA, SRV. First mail in and out | G3 before, E1 to E6 and E9 after |
| **B5** Hardening and operations | MTA-STS in testing mode, TLS-RPT, DANE if possible. Alert rules. Drills R3 to R8. Runbooks, deletion procedure, evidence C1 to C7 | G4 |
| **B6** Pilot | Two to five informed users for two to four weeks at low volume. DMARC to `quarantine`, then `reject`. MTA-STS to enforce. SPF to `-all` | Clean DMARC and TLS reports; E7, E8 |
| **N1** Nextcloud | Webmail, filter editor, vacation replies; ManageSieve opens; sign-in method chosen | Nextcloud tests |
| **N2** Real domain | Move from the pilot domain | G5 |
| Later | Console section, `mailserver:smtp`, second public address, promotion to foundation. Direct-scenario test with TAPPaaS hosted on netcup | Maintainer |

B2 comes before the exposure on purpose: nothing with a static test password is ever reachable from the internet.

## 17. Alternatives considered

| Option | Why not |
|---|---|
| nginx stream with PROXY protocol on the edge | Needs a second listener set outside nixos-mailserver, and a proxy that can claim any client address |
| OIDC password grant in Dovecot | Broken for wrong passwords up to 2.4.5; no nixos-mailserver option. Revisit after a Dovecot release carries the fix |
| Outpost on the identity VM | A foundation change, and a dmz → mgmt path that main refuses |
| Tunnel ending in the mail VM | Bypasses OPNsense's rules, IDS and bans; foundation maintainer chose the satellite/direct design (D2) |
| Stalwart | Maturity and vendor location; app passwords would live in the mail server; several operations features are in the paid edition |
| mox, Maddy | No Authentik login (mox); IMAP storage still beta and no spam filter (Maddy) |
| Mail on the VPS | Against principle 3 |
| Commercial relay or filter in front | Cost, and all mail passes a third party |

## 18. Decisions needed

| # | Decision | Owner | Needed by |
|---|---|---|---|
| D1 | Move the LDAP provisioning verbs into `authentik-controller` later | Foundation maintainer | After B6 |
| D2 | **Decided (2026-11-21).** Option B: the tunnel does not end in the mail VM. Two scenarios, Direct and Satellite (section 4.2). Satellite mail forwarding is built by the foundation maintainer | Foundation maintainer | Done; extension needed by B3 |
| D3 | A registered domain on a DNS host that takes every record (DMARC, CAA, SRV, TLS-RPT). **In use from 2026-11-22:** the site's own domain at Cloudflare, with the certificate challenge delegated to a name in a throwaway zone (`acmeChallengeAlias`). Free names do not work for mail: `opik.net` is on the Spamhaus domain blocklist with every name under it, Dynu's free plan holds four records, and Gmail refused every mail sent under the free name and accepted the first one sent under the registered one | Module author | B0 |
| D4 | VPS: **decided.** A mail-only VPS, separate from any web satellite (proposed by the foundation maintainer), on netcup, now hosting the satellite module (EU, port 25 opened by the customer, reverse DNS in the control panel). Plan and address still to pick | Module author | B0 |
| D6 | Client ports: natRules include 465, 587, 993 (default) or port 25 only | Module author | B3 |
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
5. That NixOS issues its placeholder certificate when the DNS credential is still absent, so the first activation succeeds.
6. ~~How long a direct bind takes per login.~~ About 300 ms in P3. Whether mail clients notice is still open.
7. Where the MTA-STS policy file is best published for a domain that is not the site domain.
8. The reputation of the address the provider assigns.
9. The site's Proxmox storage encryption and off-site backup state. Neither was inspected.
10. The legal statements in section 12.
11. That one module can be pruned on a shorter schedule than the site's PBS job, which keeps 14 daily and 8 weekly by default. The module field takes a single duration.
12. That the satellite keeps the client address and routes replies back through the tunnel.
13. That outbound 25 from the mail VM leaves through the satellite.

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
