# Compliance: settings and considerations

For an operator who must answer to ISO/IEC 27001, ISO/IEC 27017, NIS2 or GDPR and wants every setting and consideration in one place. How the module is built is in [DESIGN.md](DESIGN.md); the findings it rests on are in [docs/security-review.md](docs/security-review.md).

## Scope and standing

- **What the module covers.** The technical controls of one mail service: transport security, authentication, access, filtering, logging, alerting, backup, key rotation and deletion. It gives an operator evidence for those controls.
- **What it does not cover.** Policies, risk acceptance, supplier contracts, training, the record of processing, incident contacts and anything about the site's building and people. These belong to the organisation that runs the service. The module calls them "Operator".
- **Standing.** The module supports an ISO/IEC 27001 or NIS2 programme as a technical base. It is not ready to carry regulated mail yet, for four reasons:
  1. Mail is not encrypted at rest. A stolen disk or backup gives up every mailbox and key (#965).
  2. An off-site backup is not part of the module. It is a setting of the site's TAPPaaS backup service, and a site without one loses all mail in a fire.
  3. The mail VM can read the whole Authentik directory (#968).
  4. Mail clients log in with one factor, an app password.
- **Not legal advice, not certification.** Nothing here claims that any organisation or the module is certified or compliant with a standard or a law. Certification applies to an organisation's management system, and legal duties apply to the organisation that runs the service. Ask your own advisers.
- **Review.** The review in `docs/security-review.md` is a technical review by the module's authors, not an audit.

### Status words

| Status | Meaning |
|---|---|
| Built | The module does it, and a test, script or file shows it |
| Operator | The site owner must do it; the module cannot |
| Foundation | Waits on a TAPPaaS foundation change, with the issue number |
| Open | A gap with no owner outside the module yet |

## The principle

The module is secure by default. A new install gets the strict choice for every setting below, with one stated exception: where the operator has let the site's Nextcloud reach the mail server, Nextcloud also gets the webmail's login, which opens every mailbox (`webmailLogin`). Every loosening is a named field in `fields.json`, and `docs/performance.md` says what it costs. Some protections are not fields at all and cannot be switched off (next section but one).

## Settings

Set a field in `/home/tappaas/config/mailserver.json` and run `module-manager update mailserver`.

| Field | Default | What the default enforces | Looser values | What you give up |
|---|---|---|---|---|
| `authBackend` | `ldap` | Logins are checked with Authentik; only app passwords work | `local`: two generated test accounts | Real accounts. Publishing the DNS records is refused in this mode, and the test passwords are removed from the VM when it is not `local` |
| `loginCacheSeconds` | `0` | Every login asks Authentik: a revoked app password or removed user stops at once | A number of seconds, for example `120` | Logins are 40 times faster, but a revoked password or removed user keeps working for up to that long. `revoke-sessions.sh` clears one user's cache |
| `virusScanning` | `true` | ClamAV scans mail through Rspamd | `false` | Detection of known malware in allowed file types. Attachment-type blocking and Rspamd's checks stay. Saves about 1 GB of memory |
| `smtpLimits` | `true` | 60 connections, 120 messages and 20 login attempts per client address per minute | `false` | The brake on password guessing and floods |
| `sendLimitPerHour` | `200` | One user may send 200 messages an hour; the rest is deferred | A higher number, or `0` | The cap on what a stolen app password can send |
| `dmarcPolicy` | `quarantine` | Receivers are told to junk mail that fails SPF and DKIM | `reject` (stricter); `none` (reports only) | With `none`, no protection against forged mail in your domain's name |
| `mtaStsMode` | `enforce` | Senders that honour MTA-STS deliver only over TLS to `mail.<mailDomain>` with a valid certificate | `testing` (report only); `none` (no policy) | Protection against a stripped STARTTLS on inbound mail |
| `mailDomain` | none | Never falls back to the site domain; unset, the server runs on the placeholder `invalid.example` with a self-signed certificate and cannot be published | A domain of your own | Use a domain you registered yourself (`lib/preflight.sh` checks it). The site's own domain works; clients on the site's own network cannot use the mail name until #964 is solved |
| `acmeChallengeAlias` | none | Unset: the certificate challenge is written in the mail domain's zone, so the VM holds a credential that can change that zone | A name in another zone kept for this | Nothing in security: the VM's credential then reaches only the challenge zone. It needs one more zone |
| `acmeDnsProvider` | `desec` | The DNS host that takes the challenge. The credential is on the VM, limited to that zone where the host allows | Any lego provider | Some hosts issue only credentials that reach every record of the account |
| `dnsHost` | as `acmeDnsProvider` | Where the records are published: by the first update for a domain with no MX yet, and by `lib/dns-records.sh publish`. Existing mail records are never removed without `--replace`. Its token stays on the mothership | `cloudflare` | With any other DNS host, set by hand what `lib/dns-records.sh print` shows |
| `clientZones` | the site's active client zones | Devices in the client zones that the mail server's zone takes openings from reach the client ports (465, 587, 993) directly; login is still required. Service, IoT and guest zones do not | A list of zones, or an empty list | A list limits or widens it to the named zones. An empty list closes it: mail programs inside the site cannot reach the mail name |
| `clientModules` | the site's `nextcloud`, where installed and where the mail server's zone takes pinholes from its zone | That one VM reaches 465, 587, 993 and 4190 (filters, vacation replies) directly; login is still required. Without the zone's permission nothing is opened | A list of modules, or an empty list | Each named module's VM gets the same opening. An empty list closes it, and ManageSieve stops |
| `webmailLogin` | on, where a `nextcloud` module has the opening that `clientModules` gives | Nextcloud's Mail app creates each user's mail account itself, with a master login. The mail server accepts that login from the Nextcloud VM's address only and keeps a hash of its password; every use is logged with the master user's name, and a refused attempt raises an alert. A member of the mail group with no e-mail address in Authentik is given the mailbox's own address there | `false`, the stricter value | With the default: whoever controls the Nextcloud VM can read and send as every mailbox of the mail group. With `false`: no login opens more than one mailbox, and each user adds the account in Nextcloud by hand with an app password |
| `relaySiteNotices` | off | The module does not touch the Proxmox nodes | `true` | Every update sets each node's Postfix to relay through the mail server with the service account `site-notify`; its app password is then on every node, readable by root only |
| `dkimSelector` | `mail` | The selector of the DKIM key | A new name | Changing it rotates the key; the old record stays in DNS until you remove it |
| `outpostImage` | Set by `pre-update.sh` | The outpost runs Authentik's version, pinned by digest | A tag | A tag can be moved by its publisher. Not advised |
| `postmasterTarget` | none | Without it `postmaster@` and `abuse@` do not exist | A mailbox | Set it: reports and abuse notices go there |
| `mailQuota` | `5G` | A mailbox cannot fill the disk | A larger value | Disk use: users times quota, plus 30 %, plus 10 GB |

`natVia` (set with `module-manager modify mailserver --set natVia=satellite`) is a field of the `network:nat` service, not of this module. With `satellite`, the mail ports never open on the home line.

## Protections that are not settings

| Protection | Value | Where it is shown |
|---|---|---|
| Open ports | 25, 465, 587, 993 only; 143, 110 and 995 closed. 4190 (ManageSieve) only for a module of the site named in `clientModules`, never on the public address | `mailserver.nix`; tests F2, F3, N1 |
| TLS | 1.2 and 1.3 only; no login without TLS | Test D13 |
| Passwords in mail clients | App passwords only; the account password is never accepted | Tests D1, D2 |
| Who has a mailbox | Members of the instance's Authentik group only | Test D4 |
| The webmail's login | Accepted from the Nextcloud VM's address only. The mail server keeps a hash. It reaches members' mailboxes only and cannot send as another address | `mailserver.nix`; test N2 |
| Sender must match the login | Sending as another address is refused | Test D8 |
| Open relay and anonymous submission | Refused | Tests D6, D7 |
| Unknown recipients | Refused during SMTP, so no backscatter | Test D9 |
| Attachment types | `.exe`, `.js`, `.scr` and similar are refused | Test D11 |
| SPF | `-all`: only this server may send for the domain | `lib/dns-records.sh` |
| Certificates | DNS-01 only, enforced by CAA | `lib/dns-records.sh`; test F9 |
| Certificate key | Kept across renewals so the DANE record stays true | `mailserver.nix` |
| Mail transport | IPv4 only; no AAAA record | `mailserver.nix` |
| Forwarding | The VM forwards no packets | Test F18 |
| Trust | Nothing on the VM trusts an address; the edge is never in `mynetworks` | `mailserver.nix` |
| SSH | Key only, no root login, no TCP forwarding | `mailserver.nix`; test F18 |
| Secrets | Files under `/etc/secrets/` readable by root only | Test F18 |
| Outpost | Own uid, no capabilities, read-only root, no new privileges, loopback only, pinned by digest | Test F18 |
| Outpost version | Equals Authentik's | Test F12 |
| Login method | Direct bind: every login asks Authentik | Test D5 |
| Message size | 20 MB | `docs/performance.md` |
| Directory refresh | New group members seen within five minutes | `docs/performance.md` |
| Publishing | Refused from a blocklisted domain or address (`--force` overrides) and in `local` mode | `lib/dns-records.sh` |
| Bring-up passwords | Removed from the VM when `authBackend` is `ldap` | Test F18 |
| Queue | Retried for two days, warning after four hours | `mailserver.nix` |

## Control mapping

State as built on 23 November 2026. "Evidence" names a test id from `test.sh`, a script, or a document.

### ISO/IEC 27001:2022, Annex A

| Control | Status | What the module provides, and what remains |
|---|---|---|
| 5.9, 5.10 Inventory, acceptable use | Built; Operator | Module and fields in git. The user notice is written (`docs/user-notice.md`); the operator fills in its placeholders and hands it out |
| 5.14 Information transfer | Built | TLS 1.2+, DKIM, SPF `-all`, DMARC, MTA-STS, DANE in a signed zone, TLS-RPT. Tests F9, F20, F21, D13 |
| 5.15 to 5.18 Access and identity | Built; Operator | Authentik group per instance, app passwords revoked after 180 days, immediate offboarding (`docs/runbooks.md`, runbook 2). One privileged mail login where Nextcloud is the webmail (`webmailLogin`): bound to one address, rotated with `rotate-credentials.sh webmail-login`. The access review is the operator's |
| 5.19 to 5.23 Suppliers, cloud | Operator | Suppliers: VPS provider, DNS host and registrar, Let's Encrypt, container registry, Spamhaus and other blocklists, upstream projects. Agreements are the operator's |
| 5.24 to 5.28 Incidents | Built; Operator | Nine alert rules; logs kept centrally; incident and breach runbook with the NIS2 and GDPR deadlines; `audit-log.sh`. The incident runbook is not drilled. Contacts and decisions are the operator's |
| 5.29, 5.30 Continuity | Open | HA restart, daily backup, senders retry for days. Single site and single public address. The restore runbook is not drilled |
| 5.31 to 5.34 Law, records, personal data | Built; Operator | Backups kept five weeks; `delete-mailbox.sh`. The record of processing and the retention for leavers are the operator's |
| 5.37 Operating procedures | Built | `INSTALL.md`, `docs/runbooks.md`, `docs/performance.md` |
| 7.1 to 7.14 Physical | Operator | A private home compensates only once encryption at rest (#965) and an off-site backup exist |
| 8.2, 8.3 Privileged access | Built; Foundation | Key-only SSH, no root login, no TCP forwarding (test F18), no admin interface on the VM, secrets root-only. Limiting SSH sources to mgmt belongs to the platform's baseline and is not built |
| 8.5 Secure authentication | Open | One factor for mail clients. Mitigations: random, per device, revocable alone, revoked after 180 days, useless outside mail, capped sending. Webmail in Nextcloud is behind Authentik's sign-in: two factors for those who use only that, where the site requires a second factor there |
| 8.7 Malware | Built | ClamAV and Rspamd on by default; attachment types blocked. Test D11 (GTUBE, `.exe`, EICAR) |
| 8.8 Vulnerabilities | Built | Nightly updates with snapshot, test and rollback; sources pinned by commit, hash and digest |
| 8.9, 8.32 Configuration, change | Built | Declarative files in git; `test.sh` runs before and after every update; `tests/s3-eval.sh` |
| 8.10 Deletion | Built; Foundation | `delete-mailbox.sh` removes a mailbox from the VM. Backups and snapshots keep it until they expire; the snapshot rule is #969 |
| 8.12 Data leakage prevention | Open | None, by design |
| 8.13 Backup | Built; Operator | Daily PBS backup, five weeks, checked by test F13. An off-site copy is not automated by the module: it follows from how the site's TAPPaaS backup service is set up (Operator). Restore not drilled |
| 8.14 Redundancy | Open | HA for the VM; one public address and one MX |
| 8.15 to 8.17 Logging, monitoring, time | Built | Journal shipped to Loki, nine alert rules, time sync. Alert mail via the nodes' relay (`relaySiteNotices`); it cannot announce the mail server's own outage |
| 8.20 to 8.22 Network security | Built; Foundation | dmz zone, four forwarded ports (tests F5, F8), VM firewall, no forwarding. CrowdSec bans apply to traffic through the satellite tunnel; the intrusion detection inspects the WAN only, and failed mail logins do not feed the bans yet (#967) |
| 8.23 Web filtering | Not applicable | |
| 8.24 Cryptography | Built; Foundation | In transit: TLS policy, DKIM 2048, WireGuard to the satellite, DNSSEC and DANE. Rotation tools exist (`rotate-credentials.sh`, `dkimSelector`). At rest: none (#965) |
| 8.25 to 8.31 Development, testing | Built | The F and D test tiers, static evaluation, a separate pilot domain |

### ISO/IEC 27017

| Control | Status | What the module provides, and what remains |
|---|---|---|
| CLD.6.3.1 Shared roles | Operator | The VPS provider owns hardware, hypervisor and network; the site owns the OS, ruleset and keys. The operator writes this into a document and signs it off |
| CLD.8.1.5 Removal of assets | Built; Operator | The satellite holds no mail and no keys but its tunnel key; decommission is `module-manager delete satellite --decommission` and the replacement runbook. Destroying the VPS is the operator's |
| CLD.9.5.1 Segregation | Built | One instance, group and domain per environment; zone isolation; outpost confined |
| CLD.9.5.2 VM hardening | Built | Four public mail ports, key-only SSH, no forwarding, secrets root-only (test F18) |
| CLD.12.1.5 Administrator security | Built; Operator | Install, rotation and rebuild runbooks. A second factor on the provider and registrar accounts is the operator's |
| CLD.12.4.5 Monitoring | Built; Operator | The satellite watches the home site; blocklist and path checks on every run (F14). The provider's status feed is not watched |
| CLD.13.1.4 Network alignment | Built | The satellite forwards only the declared ports, verified from outside. No provider-side firewall as a second layer |
| As provider to users | Built; Operator | The user notice states where data is, who can read it, what is scanned, retention and contacts. The operator fills in the placeholders |

### NIS2, Article 21(2)

NIS2 binds an organisation by sector and size. For an in-scope organisation, a mail system falls under these measures.

| Measure | Status | What the module provides, and what remains |
|---|---|---|
| (a) Risk analysis and security policies | Operator | The risk register in SPEC section 11 and the review are inputs. The policy is the operator's |
| (b) Incident handling | Built; Operator | Nine alert rules; incident runbook with the 24-hour early warning, 72-hour notification and one-month final report. The runbook is not drilled; contacts and the decision to notify are the operator's |
| (c) Continuity, backup, crisis | Open; Operator | Daily backup, HA restart. An off-site copy depends on the site's backup setup; restore not drilled; single site |
| (d) Supply chain | Built; Operator | Components pinned; the satellite is replaceable by runbook. Contracts are the operator's |
| (e) Acquisition, development, vulnerability handling | Built | Nightly patching with tests and rollback; pinned upstream sources |
| (f) Assessing effectiveness | Built; Operator | Tests on every update, outside testers (`docs/trust-scores.md`), the review. Repeating them on a schedule is the operator's |
| (g) Cyber hygiene and training | Operator | The user notice is written; training is the operator's |
| (h) Cryptography and encryption | Built; Foundation | Strong in transit; DANE and MTA-STS. At rest: none (#965) |
| (i) HR security, access control, asset management | Built; Operator | Authentik lifecycle, immediate offboarding, instance inventory. The process is the operator's |
| (j) Multi-factor authentication, secured communications | Open | One factor for mail clients; webmail is behind Authentik's sign-in; secured communications are built |

### GDPR

| Topic | Status | What the module provides, and what remains |
|---|---|---|
| Security of processing (Art. 32) | Built; Open | The measures above. The gaps are encryption at rest (#965), the directory exposure (#968), and an off-site backup where the site has none |
| Storage limitation, erasure (Art. 5, 17) | Built; Operator | Backups five weeks; `delete-mailbox.sh`. One mailbox cannot be removed from a backup or snapshot; both age out. The retention for leavers is the operator's. Pre-update snapshots: #969 |
| Processors (Art. 28) | Operator | The VPS provider and the DNS host. The satellite sees addresses, and the content of mail that arrives without TLS. Agreements are the operator's |
| Record of processing (Art. 30) | Operator | One entry for mail |
| Breach notification (Art. 33, 34) | Built; Operator | Runbook 1 with the deadlines: 72 hours to the supervisory authority, and the people affected when the risk is high. Not drilled |
| Data minimisation (Art. 5) | Open | The mail VM can read more of the directory than it needs (#968). Logs hold addresses and client addresses for the logging module's retention |
| Access by administrators | Operator | Administrators of the mail server can technically read every mailbox, and so can whoever controls the Nextcloud VM where it holds the webmail's login. The operator writes the rule on who may open one and when |
| Transfers | Operator | None when the providers are in the same jurisdiction; the operator checks |
| Information to users | Built; Operator | `docs/user-notice.md` |

## What the operator must do

| Duty | Notes |
|---|---|
| Policies and risk acceptance | Accept or fix the residual risks in `docs/security-review.md` |
| Hand out the user notice | Fill in its placeholders; add the contacts |
| Rule on administrator access to mailboxes | Who may open a mailbox, when, and how it is recorded. Nextcloud's administrators are within the rule where `webmailLogin` is on. Use `audit-log.sh` for logins: `auth=<webmail-...>` marks one made by the webmail |
| The webmail's login | Accept the risk that control of the Nextcloud VM reaches every mailbox, or set `webmailLogin` to `false` |
| Retention for leavers | The module sets none. Decide how long a leaver's mailbox is kept, then run `delete-mailbox.sh` |
| Record of processing | One entry for mail |
| Supplier agreements | VPS provider, DNS host, registrar |
| Second factor and registrar lock | On the domain, DNS host and provider accounts |
| Off-site backup | Set up in TAPPaaS's backup service, not in this module: a remote peer that pulls the site's backups (`backup-manager peer add remote <name>`) or a satellite with the `backup` role. Test a restore from it |
| Incident contacts | The national CSIRT or competent authority and the data-protection supervisory authority, with their channels, written into the incident runbook |
| Drills | Restore, incident, satellite replacement (not yet drilled) |
| Access review | Review the members of the mail group, the holders of root and Nextcloud's administrators on a schedule |
| Training | Staff and mail users |
| Repeat the review | Re-run `test.sh`, the outside testers and the review on a schedule |

## Open gaps and what closes them

| Gap | Issue | What closes it |
|---|---|---|
| No encryption at rest | #965 | Foundation encryption for guest disks (ADR-051) |
| The outpost reads the whole directory | #968 | A foundation directory endpoint limited to the mail group |
| The DNS credential on the VM | #966 | A foundation certificate service for non-HTTP modules. Reduced today by `acmeChallengeAlias` |
| Failed mail logins do not feed the firewall's bans; the intrusion detection does not inspect the satellite tunnel | #967 | A way for a module to supply its log sources to CrowdSec (planned). Bans decided elsewhere already apply on the tunnel |
| Pre-update snapshots hold every mailbox: the newest five per guest, with no maximum age | #969 | A per-module value and a maximum age (planned) |
| The mail name is unreachable from inside a site whose wildcard covers the domain | #964 | Released: the name gets its own inside DNS entry that leads to the mail VM (`natDomain`), and the site's client zones may reach it (`clientZones`). A site on an older release cannot use the name from inside; everything works from outside |
| Off-site backup | | Not automated by the module. The operator sets it up in TAPPaaS's backup service: a remote peer that pulls the site's backups (`backup-manager peer add remote <name>`) or a satellite with the `backup` role. The mail VM's backups then go with the site's others |
| One-factor mail login | | Webmail behind Authentik, built, for those who use only webmail. For mail programs, planned as an option: a device certificate required at login, issued from a self-service page behind Authentik |
| The webmail holds a login that opens every mailbox | | A sign-in with each user's own Authentik token, which the Mail app has from its 6.0 line. Until the site's Nextcloud and Dovecot carry it: accepted with the protections above, or `webmailLogin: false` |
| Single site and single public address | | A second site and a second MX; to be designed |
| No certificate transparency watch | | To be designed |
| Restore, incident and satellite replacement not drilled | | The operator runs the drills |

## Evidence

| What | Where |
|---|---|
| Services, ports, certificate, DNS, public path, hardening (F tier) | `test.sh`; logs under `~/logs/tests/` on the mothership |
| Login, relay, filtering, quota and TLS behaviour (D tier) | `test.sh` |
| The configuration evaluates | `tests/s3-eval.sh` |
| Domain and address fitness, blocklists | `lib/preflight.sh`, test F14 |
| DNS records match | `lib/dns-records.sh check`, test F9 |
| Outside ratings | `docs/trust-scores.md` |
| Findings, risk register, control mapping at review time | `docs/security-review.md` |
| Cost of every loosening | `docs/performance.md` |
| Design and risk register | `SPEC.md` sections 11 and 12 |
| Procedures | `docs/runbooks.md` |
| Notice for users | `docs/user-notice.md` |

Drills run so far, by date:

| Drill | Date |
|---|---|
| Mailbox deletion with a temporary user | 2026-11-23 |
| DKIM key rotation (`dkimSelector`) | 2026-11-23 |
| Certificate key rotation and the new DANE record | 2026-11-23 |
| Outpost token rotation | 2026-11-23 |
| Lookup password rotation | 2026-11-23 |
| `site-notify` password rotation, with a test notice through the alert path | 2026-11-23 |
| Republishing the DANE record after a key change | 2026-11-22 |
| Removing an address from the Spamhaus policy blocklist | 2026-11-22 |

Ending a user's sessions (`revoke-sessions.sh`) is covered by the module's tests. Not drilled: restore, incident and breach, satellite replacement, the other runbooks.
