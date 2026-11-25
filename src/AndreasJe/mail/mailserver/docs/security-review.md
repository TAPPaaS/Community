# Security and compliance review

Reviewed 22 November 2026, on the pilot: the module as built (version 0.3.0), running at
home behind a `mail-relay` satellite. Measured against the module's own risk register
(SPEC section 11) and against ISO/IEC 27001:2022 Annex A, ISO/IEC 27017 and NIS2
Article 21(2).

Method: an audit of the running VM (listeners, accounts, secrets, firewall, the outpost
container, Postfix, Dovecot and Rspamd settings, keys, backups), a read of the module's
code, the module's 62 automated checks, and outside testers (`trust-scores.md`).

The findings' status was last brought up to date on 25 November 2026 (module 0.5.0), when
finding 23 and risk R28 were added with the webmail's login; the current control mapping is
in `COMPLIANCE.md`.

This is a technical review by the module's authors. It is not an audit and not legal
advice: certification and NIS2 duties apply to the organisation that runs the mail
service, and its policies, risk acceptance, contracts and training are its own work
("Owner" below).

## Verdict

The server is hardened and its defaults are now the strict ones; every setting that
loosens them is an explicit field with its cost written down (`performance.md`). As a
technical base it supports an ISO 27001 or NIS2 programme. It is not ready to carry
regulated mail yet, for four reasons that lie outside the mail software:

1. Mail is not encrypted at rest (finding 2).
2. The mail VM can read the site's whole user directory (finding 1).
3. There is no copy of the backups off the site (finding 3).
4. Mail clients log in with one factor (finding 13).

One default trades strictness for function: where the operator lets the site's Nextcloud
reach the mail server, Nextcloud gets a login that opens every mailbox (finding 23).

The fifth reason at review time is reduced: the runbooks and the user notice are written
and part of them drilled; the restore and incident drills remain (finding 18).

## Findings

| # | Severity | Finding | State |
|---|---|---|---|
| 1 | High | **The mail VM can read the whole Authentik directory.** Through the outpost its lookup account sees all 12 accounts and 27 groups of the site, with addresses, group membership and the superuser flag, not only the mail group as the specification said. The outpost's own token reaches the same. Passwords are not exposed | Open. Inherent in running the outpost on the mail VM. Proposal 4 to the foundation |
| 2 | High | **No encryption at rest.** Mailboxes, the DKIM key and the TLS key are on an unencrypted disk; a stolen or seized server gives them up | Open. Waits on foundation (ADR-051). Proposal 1 |
| 3 | High | **No off-site backup at this site.** A fire loses all mail | Open at the pilot site. Not automated by the module: the operator sets it up in TAPPaaS's backup service, as a remote peer that pulls the site's backups (`backup-manager peer add remote <name>`) or a satellite with the `backup` role |
| 4 | Medium | **A DNS credential on an internet-facing VM.** The key that renews the certificate can change every record of the DNS account. | **Reduced.** With `acmeChallengeAlias` the challenge name is delegated to a zone kept for it, and the VM's credential can change that zone only; in use on the pilot. A foundation service (proposal 2) would remove the credential from the VM |
| 5 | Medium | The default login backend was the bring-up mode with generated test accounts, and their plaintext passwords stayed on the VM after the switch to Authentik | **Fixed.** Default is `ldap`; the test passwords are removed; publishing refuses `local` |
| 6 | Medium | No limits on connections, logins or sending: nothing slowed password guessing, a flood, or a stolen account sending spam | **Fixed.** Per-client limits in Postfix; 200 messages per hour per user in Rspamd |
| 7 | Medium | The outpost container ran under the management account's uid, with default capabilities and a writable root | **Fixed.** Its own uid, no capabilities, read-only root, no new privileges |
| 8 | Medium | The outpost image was pinned by tag, which its publisher can move | **Fixed.** Pinned by digest, resolved once per version |
| 9 | Medium | No alert rules: nothing told the operator about login attacks, refused mail or a failed certificate renewal | **Fixed.** Eight rules, live in Grafana. Their delivery by mail is finding 16 |
| 10 | Medium | SPF and DMARC were published in their weakest form (`~all`, `p=none`) | **Fixed.** `-all` and `p=quarantine` by default; `dmarcPolicy` loosens or tightens |
| 11 | Low | Virus scanning was off by default | **Fixed.** On by default |
| 12 | Low | The lookup account was a member of the mail group and so had a mailbox of its own | **Fixed.** Removed; the setup script never adds it |
| 13 | Medium | **One factor for mail clients.** An app password is all a client needs. No ordinary mail client can do Authentik's second factor | Accepted, with mitigations: random, per device, revocable alone, revoked by the site after 180 days, useless outside mail, capped sending. Webmail behind Authentik gives two factors to those who use only that; it is built (N1) |
| 14 | Medium | **Logins depend on Authentik's capacity.** 1.4 logins per second on the pilot; an Authentik outage stops all logins and defers incoming mail | Open by design. More memory for the identity VM; the optional login cache trades revocation speed for it |
| 15 | Low | Idle data: DKIM keys of earlier domains stay on the VM, and several pre-update snapshots of the VM, each with every mailbox, sit on the node | Open. Snapshot age is a storage-limitation question; proposal 5 asks what the rule is |
| 16 | Medium | **Alerts did not reach anyone.** The site's alert mail leaves from a node, and this site's provider blocks it: 110 notices were found queued on one node | **Closed on the pilot** on 23 November: `site-relay.sh` makes the nodes relay through the mail server, and a test notice was accepted by the outside mailbox's provider. Alerts about the mail server itself still cannot arrive while it is down |
| 17 | Medium | **The mail domain's DNS records.** DMARC, CAA, TLS-RPT, SRV, DNSSEC and DANE must all be published for R1 and R2 | **Closed.** The pilot runs on a registered domain with all of them published |
| 18 | Medium | The documents and drills of an operated service are missing: incident and breach runbook, restore drill, mailbox deletion procedure, user notice, rule on administrator access to mailboxes | **Reduced.** `runbooks.md` and `user-notice.md` are written, with tools for mailbox deletion, credential rotation and the audit log. Drilled once on the pilot: mailbox deletion, rotation of the DKIM key, certificate key, outpost token and lookup password. Not drilled: restore, incident, satellite replacement. The rule on administrator access is the owner's to set |
| 19 | Low | Administrators can read every mailbox | Inherent without end-to-end encryption. A written rule is Owner. With the webmail's login the same holds for Nextcloud's administrators (finding 23) |
| 20 | Low | Lookups tell third parties who mails us: Spamhaus and other blocklists see sender addresses and domains, Let's Encrypt and the registry see the server | Accepted; listed under suppliers |
| 21 | Low | SSH on the VM listens on the zone interface and allows TCP forwarding; the management account has passwordless sudo | TAPPaaS baseline. Key-only, no root login. Proposal 6 |
| 22 | Info | Whether the firewall's IDS inspects traffic arriving through the satellite tunnel is not verified; its rules say "WAN" | Question to the foundation, proposal 3 |
| 23 | Medium | **The site's webmail holds a login that opens every mailbox.** Nextcloud signs its users in through Authentik and has no password of theirs, so its Mail app creates their mail accounts only with a master login. Whoever controls the Nextcloud VM can read and send as every member of the mail group | Accepted, with mitigations: the mail server accepts the login from the Nextcloud VM's address only, so a copy of Nextcloud's database is not enough; the mail server keeps a hash and the mothership no copy; it reaches no mailbox outside the mail group and cannot send as another address; every use is logged with the master user's name; a refused attempt raises an alert; one command rotates it; `webmailLogin: false` removes it. Tested on every run (N2). Added 25 November 2026 with the feature |

Severity: High means a single event exposes or loses all mail or the directory. Medium
needs a second failure or affects availability. Low is hygiene.

## Secure by default

What a new install gets without setting anything, and the field that changes it. Costs
and numbers are in `performance.md`.

| Protection | Default | Loosened by |
|---|---|---|
| Logins checked with Authentik, app passwords only | On | `authBackend: local` (bring-up; cannot be published) |
| A revoked credential or removed user stops at once | On | `loginCacheSeconds` |
| Malware scanning | On | `virusScanning: false` |
| Limits on connections and login attempts per client | On | `smtpLimits: false` |
| Limit on what one user can send | 200 per hour | `sendLimitPerHour` |
| Receivers told to quarantine forged mail | `quarantine` | `dmarcPolicy: none` |
| Only this server may send for the domain | SPF `-all` | Not a field |
| TLS 1.2 or newer; no login without TLS | On | Not a field |
| Public ports only through a satellite on a home line | When `natVia=satellite` is set | Site decision |
| Publishing refused from a blocklisted domain or address | On | `--force` |
| No login opens more than one mailbox | Holds, except for a Nextcloud of the site that the operator let reach the mail server: it gets a master login, accepted from its address only | Not loosened but tightened: `webmailLogin: false` |

## The risk register, as built

| # | Risk | As built |
|---|---|---|
| R1 | Whoever controls the public address gets a certificate | **Reduced.** CAA is published on `mail.<domain>`: Let's Encrypt, DNS-01 only. Not yet bound to the ACME account, and the transparency watch (F17) is not built |
| R2 | STARTTLS stripped on the way in | **Reduced.** Outbound, the server verifies DANE and MTA-STS of others (test F20 guards the DNSSEC validation this needs). Inbound, the pilot's zone is signed and the DANE record is published, which covers senders that verify DANE (Microsoft 365, Postfix sites). Our MTA-STS policy, which Gmail uses, is published in `enforce` mode through the site's proxy (test F21) |
| R3 | The satellite forges an internal source address | Met. Nothing on the VM trusts an address: Postfix trusts only itself |
| R4 | The satellite reaches other ports | Met and tested from outside: four ports answer, nothing else; the VM does not forward |
| R5 | A compromised satellite sends mail that passes SPF | Partly. DKIM keys stay at home; DMARC `quarantine` is the default but unpublished on the pilot |
| R6 | DNS credential on the VM | **Reduced**, finding 4: the credential on the VM is for a delegated challenge zone, not the mail domain's |
| R7 | The account password in mail clients | Met and tested: refused |
| R8 | A stolen app password | Mitigated as finding 13 says; one factor remains |
| R9 | Password guessing | Met: 2 s delay per failure, 20 attempts per minute per client, five per flow in Authentik, an alert at ten failures. Bans on the firewall: not verified for the tunnel (finding 22) |
| R10 | A disabled user keeps access | Met and tested: login stops at once; delivery within five minutes; `revoke-sessions.sh` ends open sessions |
| R11 | Compromise of the mail VM | Reduced: five public ports, nightly patching, dmz isolation, confined outpost. Impact stays high, more so without finding 2 closed |
| R12 | The mail VM exposes the directory | **Worse than specified**, finding 1 |
| R13 | The mail VM attacks Authentik | Met: it uses the endpoint the internet already reaches |
| R14 | Theft or seizure | **Open**, finding 2 |
| R15 | Backups kept seven years | Met: five weeks, verified |
| R16 | No off-site backup | **Open**, finding 3 |
| R17 | A compromised account sends spam | Met: sending limit, sender must match the login (tested), alert on refusals |
| R18 | Outbound leaves from the wrong address | Met and tested on every run |
| R19 | Outpost and Authentik drift apart | Met: the update sets the outpost to Authentik's version; tested on every run |
| R20 | Supply chain | Met for what the module pins: nixos-mailserver by commit and hash, the outpost by digest. Upstream compromise remains |
| R21 | Alerts depend on a blocked mail path | **Open**, finding 16 |
| R22 | Administrators read mail | Inherent, finding 19 |
| R23 | Domain hijack | Owner: registrar lock and second factor on both accounts. DNSSEC not on the pilot |
| R24 | Leavers' mailboxes are never deleted | **Open**: no procedure yet, finding 18 |
| R25 | A secret is committed | Partly: a secret scan runs on every commit; the static test S6 is not scripted |
| R26 | A flood through the public address | Partly: Postfix limits; the firewall's limits on the tunnel are not verified |
| R27 | Backscatter | Met and tested: unknown recipients are refused during SMTP |
| R28 | Nextcloud is compromised | Accepted, finding 23: the webmail's login is bound to Nextcloud's address, hashed on the mail server, logged, alerted on refusal, rotated by one command. Tested on every run (N2) |

## Controls

State as built. "Owner" is the organisation running the service.

### ISO/IEC 27001:2022, Annex A

| Control | State | Evidence or gap |
|---|---|---|
| 5.9, 5.10 Inventory, acceptable use | Partly | Module and fields in git, instance in the site's inventory. User notice missing |
| 5.14 Information transfer | Partly | TLS 1.2+, A+ rating, DKIM, strict SPF. DMARC, MTA-STS, DANE wait on the DNS host |
| 5.15 to 5.18 Access and identity | Met; review is Owner | Authentik group per instance, app passwords revoked after 180 days, immediate offboarding (D5). One privileged mail login, the webmail's (finding 23) |
| 5.19 to 5.23 Suppliers, cloud | Owner | Suppliers: VPS provider, DNS host and registrar, Let's Encrypt, container registry, Spamhaus, upstream projects. Agreements are Owner |
| 5.24 to 5.28 Incidents | Partly | Eight alert rules, logs kept centrally. Runbook missing; alert delivery unproven (finding 16) |
| 5.29, 5.30 Continuity | Partly | HA restart, daily backup, senders queue for days. Single site and single address; no restore drill yet |
| 5.31 to 5.34 Law, records, personal data | Partly | Retention set (five weeks). Deletion procedure and record of processing missing |
| 5.37 Operating procedures | Partly | `INSTALL.md`, `performance.md`, this review. Runbooks missing |
| 7.1 to 7.14 Physical | **Gap** | A private home. Compensated only by findings 2 and 3 once closed |
| 8.2, 8.3 Privileged access | Met | Key-only SSH, no root login, no admin interface on the VM, secrets readable by root only |
| 8.5 Secure authentication | **Gap** | One factor for mail clients (finding 13). Webmail is behind Authentik's sign-in |
| 8.7 Malware | Met | ClamAV and Rspamd on by default; attachment types blocked; tested with EICAR |
| 8.8 Vulnerabilities | Met | Nightly updates with snapshot, test and rollback; TLS scan clean |
| 8.9, 8.32 Configuration, change | Met | Declarative, in git; every change tested before and after |
| 8.10 Deletion | **Gap** | No mailbox purge procedure; snapshots (finding 15) |
| 8.12 Data leakage prevention | **Gap** | None, by design |
| 8.13 Backup | Partly | Daily, encrypted, five weeks; checked on every run. No off-site copy, no restore drill |
| 8.14 Redundancy | Partly | HA for the VM; one public address, one MX |
| 8.15 to 8.17 Logging, monitoring, time | Met | Journal shipped to Loki, alert rules, time sync |
| 8.20 to 8.22 Network security | Met | dmz zone, four forwarded ports verified from outside, VM firewall, no forwarding |
| 8.23 Web filtering | Not applicable | |
| 8.24 Cryptography | Partly | TLS policy, DKIM 2048, WireGuard. Not at rest (finding 2); key rotation not documented |
| 8.25 to 8.31 Development, testing | Met | The module's automated checks, static evaluation, pilot domain separate from production |

### ISO/IEC 27017

| Control | State | Evidence or gap |
|---|---|---|
| CLD.6.3.1 Shared roles with the cloud provider | Partly | The VPS provider owns hardware, hypervisor and network; the site owns the OS, ruleset and keys. Not yet written into a document the Owner signs off |
| CLD.8.1.5 Removal of assets | Met in design | The satellite holds no mail and no keys but its tunnel key; decommission is a foundation command. Destroying the VPS is Owner |
| CLD.9.5.1 Segregation in virtual environments | Met | One instance, group and domain per environment; zone isolation; the outpost confined |
| CLD.9.5.2 Virtual machine hardening | Met | Audited: five public listeners, key-only SSH, no forwarding, secrets root-only |
| CLD.12.1.5 Administrator operational security | Partly | Install and tuning documented. Second factor on the provider accounts is Owner; rebuild runbook missing |
| CLD.12.4.5 Monitoring of cloud services | Partly | The satellite watches the home site; blocklist and path checks on every run. Provider status feed not watched |
| CLD.13.1.4 Alignment of virtual and physical networks | Met | The satellite forwards only the declared ports, verified from outside. No provider-side firewall as a second layer |
| As provider to users | **Gap** | The user notice (where data is, who can read it, what is logged, retention, exit) is not written |

### NIS2, Article 21(2)

| Measure | State | Evidence or gap |
|---|---|---|
| (a) Risk analysis and security policies | Partly | Risk register and this review as input. Policy is Owner |
| (b) Incident handling | Partly | Detection: eight alert rules. Handling and the 24-hour, 72-hour and one-month reports need a runbook and an Owner |
| (c) Business continuity, backup, crisis | Partly | Daily backup, HA restart. No off-site copy, no restore drill, single site |
| (d) Supply chain | Partly | Suppliers listed, components pinned, the satellite replaceable. Contracts are Owner |
| (e) Secure acquisition, development, vulnerability handling | Met | Nightly patching with tests and rollback; pinned upstream; findings tracked upstream |
| (f) Assessing effectiveness | Met | The module's automated checks on every update, outside testers, this review. Repeat on a schedule: Owner |
| (g) Cyber hygiene and training | **Gap** | User notice missing; training is Owner |
| (h) Cryptography and encryption | Partly | In transit: strong. At rest: none (finding 2) |
| (i) HR security, access control, asset management | Met; process is Owner | Authentik lifecycle, immediate offboarding, instance inventory |
| (j) Multi-factor authentication, secured communications | **Gap** | One factor for mail clients (finding 13). Webmail is behind Authentik's sign-in |

### GDPR

| Topic | State |
|---|---|
| Security of processing (Art. 32) | The measures above; findings 1 to 3 are the gaps |
| Storage limitation, erasure (Art. 5, 17) | Backups five weeks. A single mailbox cannot be removed from a backup or a snapshot; deletion procedure missing |
| Processors (Art. 28) | VPS provider and DNS host: agreements are Owner. The satellite sees addresses, and content of mail that arrives without TLS |
| Breach notification (Art. 33) | 72 hours; runbook missing |
| Data minimisation (Art. 5) | Finding 1: the mail VM can read more of the directory than it needs. Logs hold addresses and client addresses for the logging module's retention |
| Access to mailboxes | Administrators of the mail server (finding 19) and, with the webmail's login, whoever controls the Nextcloud VM (finding 23). The written rule is Owner |

## Open items by owner

**Module (next phases)**

- Runbooks: incident and breach, restore, satellite rebuild, key rotation, mailbox deletion (finding 18).
- User notice (finding 18).
- Test alert to an outside mailbox, F16 (finding 16); certificate transparency watch, F17 (R1).
- MTA-STS policy and, on a signed zone, DANE (R2).
- Remove DKIM keys of domains no longer served (finding 15).
- Script the static repository scan, S6 (R25).

**Foundation** (proposals sent to the maintainer)

1. Encryption at rest for guest disks (finding 2).
2. Certificates for non-HTTP modules without a DNS credential on the VM (finding 4).
3. Whether the firewall's IDS and bans cover the satellite tunnel (finding 22).
4. A directory endpoint that does not hand a dmz VM the whole directory (finding 1).
5. The retention rule for pre-update snapshots (finding 15).
6. Baseline SSH: no TCP forwarding, sources limited to mgmt (finding 21).
7. A non-HTTP service reachable by its public name inside a wildcard site.

**Operator (Owner)**

- Off-site backup (finding 3).
- Policies, risk acceptance, supplier agreements, record of processing, training.
- Second factor and registrar lock on the domain and provider accounts.
- A written rule on administrator access to mailboxes, Nextcloud's administrators included.
- Acceptance of the webmail's login, or `webmailLogin: false` (finding 23).

## Evidence

| What | Where |
|---|---|
| Automated checks, run before and after every update | `test.sh`; logs under `~/logs/tests/` on the mothership |
| Outside ratings | `trust-scores.md` |
| Domain and address fitness | `lib/preflight.sh` |
| Costs of every loosening option | `performance.md` |
| Risk register and design | `../SPEC.md` sections 11 and 12 |
