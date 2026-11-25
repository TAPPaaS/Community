# Compliance: settings and considerations

For an operator who must answer to ISO/IEC 27001, ISO/IEC 27017, NIS2 or GDPR and wants every setting and consideration in one place. How the module is built is in [DESIGN.md](DESIGN.md); the findings it rests on are in [docs/security-review.md](docs/security-review.md); planned work is in [ROADMAP.md](ROADMAP.md). Terms (mothership, satellite, zone, pinhole, outpost) are explained in the [README](README.md#terms). Test ids (F, N, D) are checks in `test.sh`, printed by `./test.sh`.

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

The module is secure by default. A new install gets the strict choice for every setting below, with three stated exceptions that open something inside the site: `clientZones` (the mail ports for the client zones the mail server's zone already takes openings from), `clientModules` (the pinhole for the site's Nextcloud, with ManageSieve) and `webmailLogin` (where Nextcloud has that opening, it gets a login that opens every mailbox). Each can be closed. Every loosening is a named field in `fields.json`, and `docs/performance.md` says what it costs. Some protections are not fields at all and cannot be switched off (next section but one).

## Settings

Set a field with `./set-field.sh <field> <value>` and run `module-manager update mailserver`.

| Field | Default | What the default enforces | Looser values | What you give up |
|---|---|---|---|---|
| `authBackend` | `ldap` | Logins are checked with Authentik; only app passwords work | `local`: two generated test accounts | Real accounts. Publishing the DNS records is refused in this mode, and the test passwords are removed from the VM when it is not `local` |
| `loginCacheSeconds` | `0` | Every login asks Authentik: a revoked app password or removed user stops at once | A number of seconds, for example `120` | Logins are 40 times faster, but a revoked password or removed user keeps working for up to that long. `revoke-sessions.sh` clears one user's cache |
| `virusScanning` | `true` | ClamAV scans mail through Rspamd | `false` | Detection of known malware in allowed file types. Attachment-type blocking and Rspamd's checks stay. Saves about 1 GB of memory |
| `smtpLimits` | `true` | 60 connections, 120 messages and 20 login attempts per client address per minute | `false` | The brake on password guessing and floods |
| `sendLimitPerHour` | `200` | One user may send 200 messages an hour; the rest is deferred | A higher number, or `0` | The cap on what a stolen app password can send |
| `dmarcPolicy` | `quarantine` | Receivers are told to junk mail that fails SPF and DKIM | `reject` (stricter); `none` (reports only) | With `none`, no protection against forged mail in your domain's name |
| `mtaStsMode` | `enforce` | Senders that honour MTA-STS deliver only over TLS to `mail.<mailDomain>` with a valid certificate | `testing` (report only); `none` (no policy) | Protection against a stripped STARTTLS on inbound mail |
| `mailDomain` | none | Never falls back to the site domain; unset, the server runs as `mail.invalid.example` with a self-signed certificate and cannot be published | A domain of your own | Use a domain you registered yourself (`lib/preflight.sh` checks it). The site's own domain works. On a platform release with the inside name (#964), the mail name leads to the mail VM from inside the site; on one without, clients inside use the public path |
| `acmeChallengeAlias` | none | Unset: the certificate challenge is written in the mail domain's zone, so the VM holds a credential that can change that zone | A name in another zone kept for this | Nothing in security: the VM's credential then reaches only the challenge zone. It needs one more zone |
| `acmeDnsProvider` | `desec` | The lego provider name of the DNS host that takes the certificate challenge; set it to your own. The credential is on the VM, limited to that zone where the host allows | Any lego provider | Some hosts issue only credentials that reach every record of the account |
| `dnsHost` | none | Where the records are published: by the first update for a domain with no MX yet, and by `lib/dns-records.sh publish`. Existing mail records are never removed without `--replace`. Its token stays on the mothership | `cloudflare`, the only host `publish` supports | With any other DNS host, set by hand what `lib/dns-records.sh print` shows |
| `clientZones` | the site's active client zones | Devices in the client zones that the mail server's zone takes openings from reach the client ports (465, 587, 993) directly; login is still required. Service, IoT and guest zones do not | A list of zones, or an empty list | A list limits or widens it to the named zones. An empty list closes it: mail programs inside the site cannot reach the mail name |
| `clientModules` | the site's `nextcloud`, where installed and where the mail server's zone takes pinholes from its zone | That one VM reaches 465, 587, 993 and 4190 (filters, vacation replies) directly; login is still required. Without the zone's permission nothing is opened | A list of modules, or an empty list | Each named module's VM gets the same opening. An empty list closes it, and ManageSieve stops |
| `webmailLogin` | on, where a `nextcloud` module has the opening that `clientModules` gives | Nextcloud's Mail app creates each user's mail account itself, with a master login. The mail server accepts that login from the Nextcloud VM's address only and keeps a hash of its password; every use is logged with the master user's name, and a refused attempt raises an alert. A member of the mail group with no e-mail address in Authentik is given the mailbox's own address there | `false`, the stricter value | With the default: whoever controls the Nextcloud VM can read and send as every mailbox of the mail group. With `false`: no login opens more than one mailbox, and each user adds the account in Nextcloud by hand with an app password |
| `relaySiteNotices` | off | The module does not touch the Proxmox nodes | `true` | Every update sets each node's Postfix to relay through the mail server with the service account `site-notify`; its app password is then on every node, readable by root only |
| `dkimSelector` | `mail` | The selector of the DKIM key | A new name | Changing it rotates the key; the old record stays in DNS until you remove it |
| `outpostImage` | Set by `pre-update.sh` | The outpost runs Authentik's version, pinned by digest | A tag | A tag can be moved by its publisher. Not advised |
| `postmasterTarget` | none | Without it `postmaster@` and `abuse@` do not exist | A mailbox | Set it: reports and abuse notices go there |
| `mailQuota` | `5G` | A mailbox cannot fill the disk | A larger value | Disk use: users times quota, plus 30 %, plus 10 GB |

`natVia` is a field of the `network:nat` service, not of this module. The module ships with `satellite`: the mail ports never open on the site's own connection, and until a satellite names the module it has no public ports at all. `module-manager modify mailserver --set natVia=wan` opens them on the site's own address.

Set the module's fields with `./set-field.sh <field> <value>` (INSTALL.md).

## Protections that are not settings

| Protection | Value | Where it is shown |
|---|---|---|
| Open ports | 25, 465, 587, 993 only; 143, 110 and 995 closed. 4190 (ManageSieve) only for a module of the site named in `clientModules`, never on the public address | `mailserver.nix`; tests F2, F3, N1 |
| TLS | 1.2 and 1.3 only (the mail package's default); no login without TLS | Test D13, on 465 and 993 |
| Passwords in mail clients | App passwords only; the account password is never accepted | Tests D1, D2 |
| Who has a mailbox | Members of the instance's Authentik group only | Test D4 |
| The webmail's login | Accepted from the Nextcloud VM's address only. The mail server keeps a hash. It reaches members' mailboxes only and, logged in to one mailbox, cannot send as another address | `mailserver.nix`; test N2 |
| Sender must match the login | Sending as another address is refused | Test D8 |
| Open relay and anonymous submission | Refused | Tests D6, D7 |
| Unknown recipients | Refused during SMTP, so no backscatter | Test D9 |
| Attachment types | `.exe`, `.js`, `.scr` and similar are refused | Test D11 |
| SPF | `-all`: only this server may send for the domain | `lib/dns-records.sh` |
| Certificates | DNS-01 only, enforced by CAA | `lib/dns-records.sh`; `check` reports a missing CAA record (test F9 does not fail on it) |
| Certificate key | Kept across renewals so the DANE record stays true | `mailserver.nix` |
| Mail transport | IPv4 only; no AAAA record | `mailserver.nix` |
| Forwarding | The VM forwards no packets | Test F18 |
| Trust | Nothing on the VM trusts an address; `mynetworks` is the mail package's default, loopback only | Test D6 |
| SSH | Key only, no root login, no TCP forwarding | `mailserver.nix`; test F18 |
| Secrets | Files under `/etc/secrets/` readable by root only | Test F18 |
| Outpost | Own uid, no capabilities, read-only root, no new privileges, loopback only, pinned by digest | Test F18 |
| Outpost version | Equals Authentik's | Test F12 |
| Login method | Direct bind: every login asks Authentik | Test D5 |
| Message size | 20 MB, the mail package's default | `docs/performance.md` |
| Directory refresh | New group members seen within five minutes | `docs/performance.md` |
| Publishing | Refused from a blocklisted domain or address (`--force` overrides) and in `local` mode | `lib/dns-records.sh` |
| Bring-up passwords | Removed from the VM when `authBackend` is `ldap` | Test F18 |
| Queue | Retried for two days, warning after four hours | `mailserver.nix` |

## Control mapping

State as built. "Evidence" names a test id from `test.sh`, a script, or a document.

### ISO/IEC 27001:2022, Annex A

| Control | Status | What the module provides, and what remains |
|---|---|---|
| 5.9, 5.10 Inventory, acceptable use | Built; Operator | Module and fields in git. The user notice is written (`docs/user-notice.md`); the operator fills in its placeholders and hands it out |
| 5.14 Information transfer | Built | TLS 1.2+, DKIM, SPF `-all`, DMARC, MTA-STS, DANE in a signed zone, TLS-RPT. Tests F9 (fails on A, MX, SPF, DKIM, TLSA, the MTA-STS id, the challenge name and reverse DNS; reports missing DMARC, TLS-RPT, SRV and CAA), F20, F21, D13 |
| 5.15 to 5.18 Access and identity | Built; Operator | Authentik group per instance, app passwords revoked after 180 days, immediate offboarding (`docs/runbooks.md`, runbook 2; `revoke-sessions.sh` has no test). One privileged mail login where Nextcloud is the webmail (`webmailLogin`): bound to one address, rotated with `rotate-credentials.sh webmail-login`. The access review is the operator's |
| 5.19 to 5.23 Suppliers, cloud | Operator | Suppliers: VPS provider, DNS host and registrar, Let's Encrypt, container registry, Spamhaus and other blocklists, upstream projects. Agreements are the operator's |
| 5.24 to 5.28 Incidents | Built; Operator | Nine alert rules; logs kept centrally; incident and breach runbook with the NIS2 and GDPR deadlines; `audit-log.sh`. The incident runbook is not drilled. Contacts and decisions are the operator's |
| 5.29, 5.30 Continuity | Open | HA restart, daily backup, senders retry for days. Single site and single public address. The restore runbook is not drilled |
| 5.31 to 5.34 Law, records, personal data | Built; Operator | Backups kept five weeks; `delete-mailbox.sh`. The record of processing and the retention for leavers are the operator's |
| 5.37 Operating procedures | Built | `INSTALL.md`, `docs/runbooks.md`, `docs/performance.md` |
| 7.1 to 7.14 Physical | Operator | A site in a private home compensates only once encryption at rest (#965) and an off-site backup exist |
| 8.2, 8.3 Privileged access | Built; Foundation | Key-only SSH, no root login, no TCP forwarding (test F18), no admin interface on the VM, secrets root-only. Limiting SSH sources to mgmt belongs to the platform's baseline and is not built |
| 8.5 Secure authentication | Open | One factor for mail clients. Mitigations: random, per device, revocable alone, revoked after 180 days, useless outside mail, capped sending. Webmail in Nextcloud is behind Authentik's sign-in: two factors for those who use only that, where the site requires a second factor there |
| 8.7 Malware | Built | ClamAV and Rspamd on by default; attachment types blocked. Test D11 (GTUBE, `.exe`, EICAR) |
| 8.8 Vulnerabilities | Built | Nightly updates with snapshot, test and rollback; sources pinned by commit, hash and digest |
| 8.9, 8.32 Configuration, change | Built | Declarative files in git; `test.sh` runs before and after every update; `tests/s3-eval.sh` |
| 8.10 Deletion | Built; Foundation | `delete-mailbox.sh` removes a mailbox from the VM. Backups and snapshots keep it until they expire; the snapshot rule is #969 |
| 8.12 Data leakage prevention | Open | None, by design |
| 8.13 Backup | Built; Operator | Daily PBS backup, five weeks, checked by test F13. An off-site copy is not automated by the module: it follows from how the site's TAPPaaS backup service is set up (Operator). Restore not drilled |
| 8.14 Redundancy | Open | HA for the VM; one public address and one MX |
| 8.15 to 8.17 Logging, monitoring, time | Built | Journal shipped to Loki, nine alert rules, time sync. See "Logging and security monitoring" below; the security alert rules exist only where the site's security monitoring is on. Alert mail via the nodes' relay (`relaySiteNotices`); it cannot announce the mail server's own outage |
| 8.20 to 8.22 Network security | Built; Foundation | dmz zone, four forwarded ports (tests F5, F8), VM firewall, no forwarding. Where a satellite is used, CrowdSec bans apply to traffic through its tunnel; the intrusion detection inspects the WAN only, and failed mail logins do not feed the bans yet (#967) |
| 8.23 Web filtering | Not applicable | |
| 8.24 Cryptography | Built; Foundation | In transit: TLS policy, DKIM 2048, WireGuard to the satellite, DNSSEC and DANE. Rotation tools exist (`rotate-credentials.sh`, `dkimSelector`). At rest: none (#965) |
| 8.25 to 8.31 Development, testing | Built | The F and D test tiers, static evaluation, a test domain separate from production |

### ISO/IEC 27017

| Control | Status | What the module provides, and what remains |
|---|---|---|
| CLD.6.3.1 Shared roles | Operator | The VPS provider owns hardware, hypervisor and network; the site owns the OS, ruleset and keys. The operator writes this into a document and signs it off |
| CLD.8.1.5 Removal of assets | Built; Operator | Where a satellite is used, it holds no mail and no keys but its tunnel key; decommission is `module-manager delete satellite --decommission` and the replacement runbook. Destroying the VPS is the operator's |
| CLD.9.5.1 Segregation | Built | One instance, group and domain per environment; zone isolation; outpost confined |
| CLD.9.5.2 VM hardening | Built | Four public mail ports, key-only SSH, no forwarding, secrets root-only (test F18) |
| CLD.12.1.5 Administrator security | Built; Operator | Install, rotation and rebuild runbooks. A second factor on the provider and registrar accounts is the operator's |
| CLD.12.4.5 Monitoring | Built; Operator | Where a satellite is used, it watches the site; blocklist and path checks on every run (F14). The provider's status feed is not watched |
| CLD.13.1.4 Network alignment | Built | Where a satellite is used, it forwards only the declared ports, verified from outside. No provider-side firewall as a second layer |
| As provider to users | Built; Operator | The user notice states where data is, who can read it, what is scanned, retention and contacts. The operator fills in the placeholders |

### NIS2, Article 21(2)

NIS2 binds an organisation by sector and size. For an in-scope organisation, a mail system falls under these measures.

| Measure | Status | What the module provides, and what remains |
|---|---|---|
| (a) Risk analysis and security policies | Operator | The risk register in SPEC section 11 and the review are inputs. The policy is the operator's |
| (b) Incident handling | Built; Operator | Nine alert rules; incident runbook with the 24-hour early warning, 72-hour notification and one-month final report. The runbook is not drilled; contacts and the decision to notify are the operator's |
| (c) Continuity, backup, crisis | Open; Operator | Daily backup, HA restart. An off-site copy depends on the site's backup setup; restore not drilled; single site |
| (d) Supply chain | Built; Operator | Components pinned; a satellite, where used, is replaceable by runbook. Contracts are the operator's |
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
| Processors (Art. 28) | Operator | The provider of the satellite's server, where there is one, and the DNS host. A satellite sees addresses, and the content of mail that arrives without TLS. Agreements are the operator's |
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

## Logging and security monitoring

- **Shipped.** The journal of the VM goes to the site's Loki (the module lists `logging:logs`; the platform installs the client). Units that handle secrets are dropped and values of password-, token- and secret-like keys are scrubbed. Addresses are not: mail logs hold sender and recipient addresses, login names and client addresses. The webmail's logins carry the master user's name in Dovecot's login lines.
- **Retention** is a site setting of the logging service, 30 days by default; its security streams are kept 90 or 180 days by site size.
- **Alerts.** Nine rules. Four are operational and mailed as ordinary alerts. Five are security events (login failures, a refused webmail login, the sending limit, viruses found, relay probing): they exist only where the site's security monitoring is on (default on medium and large sites, off on a small one unless the site turns it on). A warning is mailed on the first hit and held 24 hours, a critical one is mailed at once and held until an operator acknowledges it, an info one is recorded. The alert mail can carry a client address.
- **Audited paths.** Changes under `/etc/secrets`, the SSH key directories, `/var/lib/mail-webmail` and `/var/dkim` are recorded by the kernel's audit where security monitoring is on.
- **Not built.** Failed mail logins do not feed the firewall's bans (#967). The security logs are not immutable off-site copies.

## Considerations specific to the module

- **The update acts on other modules.** To set up the webmail's login it reaches the site's Nextcloud over SSH as `tappaas`, uses `sudo`, `nextcloud-occ` and a database read, and creates a temporary Nextcloud administrator token (`tappaas-mailserver`) that it removes at the end of the call. It also fills in the e-mail address of mail-group members who have none, in Authentik and in Nextcloud, and writes the Mail app's settings. The operator accepts this when leaving `webmailLogin` on (#715).
- **The update rewrites the module's installed config:** its `ingress` list, port list, `natDomain`, proxy route and outpost image. Own entries in `ingress` are replaced.
- **Deleting the module leaves objects behind:** Authentik objects and tokens, DNS records, Nextcloud's Mail app settings, the nodes' relay (INSTALL.md, "Before you delete the module").
- **Outside calls** of tests and tools are listed in DESIGN.md, "What leaves the site".

## Open gaps

| Gap | Issue |
|---|---|
| No encryption at rest | #965 |
| The outpost reads the whole directory | #968 |
| The DNS credential on the VM (reduced by `acmeChallengeAlias`) | #966 |
| Failed mail logins do not feed the firewall's bans; the intrusion detection does not inspect the satellite tunnel | #967 |
| Pre-update snapshots hold every mailbox: the newest five per guest, with no maximum age | #969 |
| The mail name is unreachable from inside a site on a platform release without the inside name; clients there use the public path | #964 (released) |
| The update sets up Nextcloud's Mail app over SSH with administrator rights | #715 |
| Deleting the module leaves objects behind | INSTALL.md, "Before you delete the module" |
| Off-site backup is not automated by the module. The operator sets it up in TAPPaaS's backup service: a remote peer that pulls the site's backups (`backup-manager peer add remote <name>`) or a satellite with the `backup` role | |
| One-factor mail login; webmail is behind Authentik's sign-in | |
| The webmail holds a login that opens every mailbox: accepted with the protections above, or `webmailLogin: false` | |
| Single site and single public address | |
| No certificate transparency watch | |
| Restore, incident and satellite replacement not drilled | |

What closes each gap is in [ROADMAP.md](ROADMAP.md).

## Evidence

| What | Where |
|---|---|
| Services, ports, certificate, DNS, public path, hardening (F tier) | `test.sh`; logs under `~/logs/tests/` on the mothership |
| ManageSieve and the webmail's login (N tier) | `test.sh` |
| Login, relay, filtering, quota and TLS behaviour (D tier) | `test.sh` |
| The configuration evaluates | `tests/s3-eval.sh` |
| Domain and address fitness, blocklists | `lib/preflight.sh`, test F14 |
| DNS records match | `lib/dns-records.sh check`, test F9 |
| Outside ratings | `docs/trust-scores.md` |
| Findings and risk register | `docs/security-review.md` |
| Cost of every loosening | `docs/performance.md` |
| Specification | `SPEC.md` |
| Procedures | `docs/runbooks.md` |
| Notice for users | `docs/user-notice.md` |

Drills run on the authors' test site, by date:

| Drill | Date |
|---|---|
| Mailbox deletion with a temporary user | 2026-11-23 |
| DKIM key rotation (`dkimSelector`) | 2026-11-23 |
| Certificate key rotation and the new DANE record | 2026-11-23 |
| Outpost token rotation | 2026-11-23 |
| Lookup password rotation | 2026-11-23 |
| `site-notify` password rotation, with a test notice through the alert path | 2026-11-23 |
| Webmail login rotation (`rotate-credentials.sh webmail-login`) | 2026-11-25 |
| Republishing the DANE record after a key change | 2026-11-22 |
| Removing an address from a blocklist | 2026-11-22 |

`revoke-sessions.sh` has no test of its own. Not drilled: restore, incident and breach, satellite replacement, the other runbooks.
