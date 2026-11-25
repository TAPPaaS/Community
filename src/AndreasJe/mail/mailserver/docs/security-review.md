# Security and compliance review

Reviewed 22 November 2026 at version 0.3.0. The status of the findings was brought up to
date on 25 November 2026 for version 0.5.0, which adds findings 23 to 27.

Subject: the module as built, running on a site in a private home and reached from the
internet through a satellite (a rented public server running the TAPPaaS `satellite`
module with the `mail-relay` role; it forwards the mail ports to the site and stores no
mail). The review is measured against the module's risk register (below). The control
mapping to ISO/IEC 27001, 27017, NIS2 and GDPR is in [COMPLIANCE.md](../COMPLIANCE.md).

Method: an audit of the running VM (listeners, accounts, secrets, firewall, the outpost
container, Postfix, Dovecot and Rspamd settings, keys, backups), a read of the module's
code, the module's automated checks (`test.sh`, `tests/s3-eval.sh`), and outside testers
([trust-scores.md](trust-scores.md)). Two faults that showed only on a fresh install were
found and fixed in the 0.5.0 pass: the update's default login backend when the field was
absent, and a missing SASL mechanisms package on the Proxmox nodes that relay the site's
notices.

This is a technical review by the module's authors. It is not an audit and not legal
advice. Certification and NIS2 duties apply to the organisation that runs the mail
service; its policies, risk acceptance, contracts and training are its own work
("Owner" below).

## Verdict

The server is hardened. Defaults are the strict ones; every setting that loosens them is
an explicit field with its cost written down in [performance.md](performance.md). Three
defaults trade strictness for function: mail programs in the site's client zones reach the
server directly (`clientZones`), a Nextcloud of the site reaches it through a pinhole (a
firewall rule that lets one VM reach one service across zones; `clientModules`), and that
Nextcloud gets a login that opens every mailbox of the mail group (`webmailLogin`,
finding 23).

As a technical base the module supports an ISO 27001 or NIS2 programme. It is not ready to
carry regulated mail, for four reasons that lie outside the mail software:

1. Mail is not encrypted at rest (finding 2).
2. The mail VM can read the site's whole user directory (finding 1).
3. There is no copy of the backups off the site unless the site's backup service makes one
   (finding 3).
4. Mail clients log in with one factor (finding 13).

## Findings

Status words: Open (a gap, with its issue where there is one), Reduced, Accepted (with
mitigations), Fixed, Closed. Issue numbers are TAPPaaS issues.

| # | Severity | Finding | Status |
|---|---|---|---|
| 1 | High | **The mail VM can read the whole Authentik directory.** Through the outpost (Authentik's LDAP front end, a container on the mail VM) its lookup account sees every account and group of the site, with addresses, group membership and the superuser flag, not only the mail group. The outpost's own token reaches the same. Passwords are not exposed | Open, issue #968. Inherent in running the outpost on the mail VM |
| 2 | High | **No encryption at rest.** Mailboxes, the DKIM key and the TLS key are on an unencrypted guest disk, and pre-update snapshots on the node's storage are unencrypted too; a stolen or seized node gives them up. Backups are encrypted by the platform's backup store | Open, issue #965 |
| 3 | High | **No off-site backup.** The module sets daily backups with five weeks' retention. An off-site copy is a setting of the platform's backup service (a remote peer that pulls the site's backups, or a satellite with the `backup` role), not of this module. Without it a fire loses all mail | Open unless the operator sets it up |
| 4 | Medium | **A DNS credential on an internet-facing VM.** The key that renews the certificate can change every record of its DNS account | Reduced. With `acmeChallengeAlias` the challenge name is delegated to a zone kept for it, and the VM's credential can change that zone only. Issue #966 would remove the credential from the VM |
| 5 | Medium | The bring-up login backend with generated test accounts could leave their passwords on the VM | Fixed. Default is `ldap`; the test passwords are removed when it is not `local`; publishing refuses `local` |
| 6 | Medium | No limits on connections, logins or sending: nothing slowed password guessing, a flood, or a stolen account sending spam | Fixed. Per-client limits in Postfix; 200 messages per hour per user in Rspamd |
| 7 | Medium | The outpost container could run under the management account's uid, with default capabilities and a writable root | Fixed. Own uid, no capabilities, read-only root, no new privileges |
| 8 | Medium | The outpost image pinned by tag, which its publisher can move | Fixed. Pinned by digest, resolved once per version |
| 9 | Medium | No alert rules: nothing told the operator about login attacks, refused mail or a failed certificate renewal | Fixed. Nine rules: four operational (login backend down, outbound refused, queue deferred, certificate renewal failed) and five security events (login failures, refused webmail login, sending limit, virus found, relay probing). Delivery by mail is finding 16; the security rules apply only where the site's security monitoring is on (finding 26) |
| 10 | Medium | SPF and DMARC published in their weakest form (`~all`, `p=none`) | Fixed. `-all` and `p=quarantine` by default; `dmarcPolicy` loosens or tightens |
| 11 | Low | Virus scanning off by default | Fixed. On by default |
| 12 | Low | The lookup account was a member of the mail group and so had a mailbox of its own | Fixed. The setup script never adds it |
| 13 | Medium | **One factor for mail clients.** An app password is all a client needs; no ordinary mail client can do Authentik's second factor | Accepted, with mitigations: random, per device, revocable alone, revoked by the platform after 180 days by default, useless outside mail, capped sending. Webmail in Nextcloud is behind Authentik's sign-in, which gives two factors to those who use only webmail where the site requires a second factor there |
| 14 | Medium | **Logins depend on Authentik's capacity.** Every login asks Authentik; an Authentik outage stops all logins and defers incoming mail | Open by design. More memory and cores for the identity VM; the optional login cache trades revocation speed for it ([performance.md](performance.md)) |
| 15 | Low | Idle data: DKIM keys of earlier selectors stay on the VM, and pre-update snapshots of the VM, each holding every mailbox and unencrypted, sit on the node. The site keeps the newest five per guest, with no maximum age | Open, issue #969 |
| 16 | Medium | **Alerts may reach nobody.** The platform mails the site's alerts from a Proxmox node; on a site whose provider blocks outbound port 25 that mail does not leave | Closed by `relaySiteNotices`: `site-relay.sh` makes the nodes relay through the mail server. Alerts about the mail server itself cannot arrive while it is down |
| 17 | Medium | **The mail domain's DNS records.** DMARC, CAA, TLS-RPT, SRV, MTA-STS and, in a signed zone, DANE must all be published for R1 and R2 | Closed. `lib/dns-records.sh publish` writes them at Cloudflare and `print` lists them for any other DNS host; `check` and test F9 compare them with public DNS; F20 and F21 test DANE and MTA-STS |
| 18 | Medium | The documents and drills of an operated service: incident and breach runbook, restore drill, mailbox deletion procedure, user notice, rule on administrator access to mailboxes | Reduced. [runbooks.md](runbooks.md) and [user-notice.md](user-notice.md) are written, with tools for mailbox deletion, credential rotation and the audit log. The restore, incident and satellite-replacement drills have not been run. The rule on administrator access is the owner's to set |
| 19 | Low | Administrators can read every mailbox | Inherent without end-to-end encryption. A written rule is Owner. With the webmail's login the same holds for Nextcloud's administrators (finding 23) |
| 20 | Low | Lookups tell third parties who mails the domain: blocklists see sender addresses and domains, Let's Encrypt and the registry see the server | Accepted; the suppliers are named in [COMPLIANCE.md](../COMPLIANCE.md) |
| 21 | Low | SSH on the VM listens on the zone interface, and the management account has passwordless sudo | Reduced. Key-only, no root login, TCP forwarding off (test F18). Limiting SSH sources to the management zone belongs to the platform baseline |
| 22 | Info | The firewall's intrusion detection inspects the WAN only, so it does not see traffic that arrives through the satellite tunnel. CrowdSec bans decided elsewhere do apply there; failed mail logins feed no bans | Open, issue #967 |
| 23 | Medium | **The site's webmail holds a login that opens every mailbox.** Nextcloud signs its users in through Authentik and holds no password of theirs, so its Mail app creates their mail accounts only with a master login. Whoever controls the Nextcloud VM can read and send as every member of the mail group. To set the login up the update acts on Nextcloud over SSH as the management account, with an administrator token that exists for the length of the call | Accepted, with mitigations: the mail server accepts the login from the Nextcloud VM's address only, so a copy of Nextcloud's database is not enough; it keeps a hash and the mothership (the management VM) keeps no copy; it reaches no mailbox outside the mail group and cannot send as another address; every use is logged with the master user's name; a refused attempt raises an alert; one command rotates it; `webmailLogin: false` removes it. Test N2 checks the binding to the address, the hash-only file, the mail-group limit and the sender binding |
| 24 | Medium | **The update acts on other systems with administrator rights:** the Authentik API, Nextcloud (over SSH, with a temporary administrator token), the Proxmox nodes' Postfix when `relaySiteNotices` is on, and the installed module config | Accepted. [DESIGN.md](../DESIGN.md) lists each action. A service contract between modules would replace the Nextcloud part (issue #715) |
| 25 | Low | **Deleting the module leaves objects behind:** the Authentik group, flows, provider, application, outpost and service accounts with their tokens; the DNS records; Nextcloud's Mail settings and the accounts made from them; the nodes' relay, which then sends alert mail to a server that is gone; the MTA-STS proxy route; the credential files under `~/secrets/` | Open. The checklist is in [INSTALL.md](../INSTALL.md); a `delete.sh` is listed in [ROADMAP.md](../ROADMAP.md) |
| 26 | Low | **All alert rules were marked as security events.** On a site without security monitoring none of them existed, and operational faults were recorded as threats | Fixed. Four rules are operational and five are security events (finding 9) |
| 27 | Low | The hash file of the webmail's login and the DKIM keys lay outside the paths the platform audits for changes | Fixed. `securityPaths` in `mailserver.json` names `/var/lib/mail-webmail` and `/var/dkim` |

Severity: High means a single event exposes or loses all mail or the directory. Medium
needs a second failure or affects availability. Low is hygiene.

## Secure by default

What a new install gets without setting anything, and the field that changes it. Costs
and numbers are in [performance.md](performance.md).

| Protection | Default | Loosened by |
|---|---|---|
| Logins checked with Authentik, app passwords only | On | `authBackend: local` (bring-up; cannot be published) |
| A revoked credential or removed user stops at once | On | `loginCacheSeconds` |
| Malware scanning | On | `virusScanning: false` |
| Limits on connections and login attempts per client | On | `smtpLimits: false` |
| Limit on what one user can send | 200 per hour | `sendLimitPerHour` |
| Receivers told to quarantine forged mail | `quarantine` | `dmarcPolicy` |
| Only this server may send for the domain | SPF `-all` | Not a field |
| TLS 1.2 or newer; no login without TLS | On | Not a field |
| No mail port opens on the site's own connection | On: the module ships with `natVia=satellite` and has no public ports until a satellite carries them | `natVia=wan`, for a site whose own address can carry mail |
| Publishing refused from a blocklisted domain or address | On | `--force` |
| Mail programs in the site's client zones reach the server | On where the mail server's zone takes openings from them | `clientZones` |
| No login opens more than one mailbox | Holds, except for a Nextcloud of the site that has the opening: it gets a master login, accepted from its address only | `webmailLogin: false` removes it |

## The risk register, as built

| # | Risk | As built |
|---|---|---|
| R1 | Whoever controls the public address gets a certificate | **Reduced.** CAA on `mail.<mailDomain>` allows Let's Encrypt, DNS-01 only. It is not bound to the ACME account, and a certificate transparency watch is not built |
| R2 | STARTTLS stripped on the way in | **Reduced.** Outbound, the server verifies the DANE and MTA-STS policies of others (test F20 guards the DNSSEC validation this needs). Inbound, where the zone is signed the module publishes the DANE record, which covers senders that verify DANE; the MTA-STS policy, which Gmail uses, is published in `enforce` mode through the site's proxy (test F21) |
| R3 | The satellite forges an internal source address | Met. Nothing on the VM trusts an address: Postfix trusts only itself |
| R4 | The satellite reaches other ports | Met, tested from outside: four ports answer, nothing else; the VM does not forward (tests F5, F8) |
| R5 | A compromised satellite sends mail that passes SPF | Partly. DKIM keys stay on the site. DMARC `quarantine` is the default and is published; `reject` is the operator's choice. SPF-aligned forgery stays possible |
| R6 | DNS credential on the VM | **Reduced**, finding 4: with `acmeChallengeAlias` the credential is for a delegated challenge zone, not the mail domain's |
| R7 | The account password in mail clients | Met, tested: refused (D2) |
| R8 | A stolen app password | Mitigated as finding 13 says; one factor remains |
| R9 | Password guessing | Partly. Dovecot's default 2-second delay per failed login, 20 login attempts per minute per client in Postfix, an alert at more than ten failures in ten minutes. Failed mail logins feed no bans on the firewall (issue #967) |
| R10 | A disabled user keeps access | Met, tested: login stops at once; delivery within five minutes; `revoke-sessions.sh` ends open sessions |
| R11 | Compromise of the mail VM | Reduced: four public mail ports, nightly patching, dmz zone isolation, confined outpost. Impact stays high, more so while finding 2 is open |
| R12 | The mail VM exposes the directory | **Open**, finding 1, issue #968. The exposure is the whole directory, not the mail group |
| R13 | The mail VM attacks Authentik | Met: it uses the endpoint the internet already reaches |
| R14 | Theft or seizure | **Open**, finding 2 |
| R15 | Backups kept too long | Met: five weeks. Pre-update snapshots are kept by count (finding 15) |
| R16 | No off-site backup | **Open** unless the operator sets one up, finding 3 |
| R17 | A compromised account sends spam | Met: sending limit, sender must match the login (tested), alert on refusals |
| R18 | Outbound leaves from the wrong address | Met, tested on every run (F7) |
| R19 | Outpost and Authentik drift apart | Met: the update sets the outpost to Authentik's version; tested on every run (F12) |
| R20 | Supply chain | Met for what the module pins: nixos-mailserver by commit and hash, the outpost by digest. Upstream compromise remains |
| R21 | Alerts depend on a blocked mail path | **Closed** by `relaySiteNotices`, finding 16 |
| R22 | Administrators read mail | Inherent, finding 19 |
| R23 | Domain hijack | Owner: registrar lock and a second factor on the registrar and DNS host accounts; DNSSEC where the DNS host offers it |
| R24 | Leavers' mailboxes are never deleted | Reduced. `delete-mailbox.sh` and a runbook exist. How long a leaver's mailbox is kept is the operator's decision |
| R25 | A secret is committed | Partly: settings come from JSON, and the repository scans every commit for secrets; a static scan of the module itself is not scripted |
| R26 | A flood through the public address | Partly: Postfix limits; the firewall's limits on the tunnel are not verified |
| R27 | Backscatter | Met, tested: unknown recipients are refused during SMTP (D9) |
| R28 | Nextcloud is compromised | Accepted, finding 23: the webmail's login is bound to Nextcloud's address, hashed on the mail server, logged, alerted on refusal, rotated by one command. Tested on every run (N2) |

## Controls and open items

The current mapping to ISO/IEC 27001:2022 Annex A, ISO/IEC 27017, NIS2 Article 21(2) and
GDPR is in [COMPLIANCE.md](../COMPLIANCE.md). Planned work is in
[ROADMAP.md](../ROADMAP.md); the operator's duties are in COMPLIANCE.md under "What the
operator must do".

## Evidence

Test ids (F, D, N) are printed by `./test.sh`.

| What | Where |
|---|---|
| Automated checks, run before and after every update | `test.sh`; the output of a failed run is kept under `~/logs/tests/` on the mothership |
| The webmail's login (N2) | `test.sh` |
| The module's configuration evaluates | `tests/s3-eval.sh` |
| Outside ratings | [trust-scores.md](trust-scores.md) |
| Domain and address fitness | `lib/preflight.sh` |
| Costs of every loosening option | [performance.md](performance.md) |
| Risk register and design | [SPEC.md](../SPEC.md), [DESIGN.md](../DESIGN.md) |
