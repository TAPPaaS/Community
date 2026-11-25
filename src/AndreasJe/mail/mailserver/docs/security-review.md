# Security and compliance review

Reviewed 22 November 2026 at version 0.3.0. The status of the findings was brought up to
date on 25 November 2026 for version 1.0.0, which adds findings 23 to 27.

Subject: the module as built, running on a site in a private home and reached from the
internet through a satellite (a rented public server running the TAPPaaS `satellite`
module with the `mail-relay` role; it forwards the mail ports to the site and stores no
mail). The review is measured against the module's risk register, at the end of this file. The control
mapping to ISO/IEC 27001, 27017, NIS2 and GDPR is in [COMPLIANCE.md](../COMPLIANCE.md).

Method: an audit of the running VM (listeners, accounts, secrets, firewall, the outpost
container, Postfix, Dovecot and Rspamd settings, keys, backups), a read of the module's
code, the module's automated checks (`test.sh`, `tests/s3-eval.sh`), and outside testers
([trust-scores.md](trust-scores.md)). Two faults that showed only on a fresh install were
found and fixed in that pass: the update's default login backend when the field was
absent, and a missing SASL mechanisms package on the Proxmox nodes that relay the site's
notices.

This is a technical review by the module's authors. It is not an audit and not legal
advice. Certification and NIS2 duties apply to the organisation that runs the mail
service; its policies, risk acceptance, contracts and training are its own work
("Owner" below).

## Verdict

The server is hardened. Defaults are the strict ones; every setting that loosens them is
an explicit field with its cost written down in [performance.md](performance.md). Two
defaults trade strictness for function inside the site: mail programs in the site's client
zones reach the server directly (`clientZones`), and a Nextcloud of the site reaches it
through a pinhole (a firewall rule that lets one VM reach one service across zones;
`clientModules`). The login that lets that Nextcloud open every mailbox of the mail group
is off unless the operator turns it on (`webmailLogin`, finding 23).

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
| 23 | Medium | **The site's webmail holds a login that opens every mailbox.** Nextcloud signs its users in through Authentik and holds no password of theirs, so its Mail app creates their mail accounts only with a master login. Whoever controls the Nextcloud VM can read and send as every member of the mail group. To set the login up the update acts on Nextcloud over SSH as the management account, with an administrator token that exists for the length of the call | Off by default; a site that sets `webmailLogin` to `true` accepts it, with mitigations: the mail server accepts the login from the Nextcloud VM's address only, so a copy of Nextcloud's database is not enough; it keeps a hash and the mothership (the management VM) keeps no copy; it reaches no mailbox outside the mail group and cannot send as another address; every use is logged with the master user's name; a refused attempt raises an alert; one command rotates it; `webmailLogin: false` removes it. Test N2 checks the binding to the address, the hash-only file, the mail-group limit and the sender binding |
| 24 | Medium | **The update acts on other systems with administrator rights:** the Authentik API, Nextcloud (over SSH, with a temporary administrator token), the Proxmox nodes' Postfix when `relaySiteNotices` is on, and the installed module config | Accepted. [DESIGN.md](../DESIGN.md) lists each action. A service contract between modules would replace the Nextcloud part (issue #715) |
| 25 | Low | **Deleting the module leaves objects behind:** the Authentik group, flows, provider, application, outpost and service accounts with their tokens; the DNS records; Nextcloud's Mail settings and the accounts made from them; the nodes' relay, which then sends alert mail to a server that is gone; the MTA-STS proxy route; the credential files under `~/secrets/` | Open. The checklist is in [INSTALL.md](../INSTALL.md); a `delete.sh` is listed in [ROADMAP.md](../ROADMAP.md) |
| 26 | Low | **All alert rules were marked as security events.** On a site without security monitoring none of them existed, and operational faults were recorded as threats | Fixed. Four rules are operational and five are security events (finding 9) |
| 27 | Low | The hash file of the webmail's login and the DKIM keys lay outside the paths the platform audits for changes | Fixed. `securityPaths` in `mailserver.json` names `/var/lib/mail-webmail` and `/var/dkim` |

Severity: High means a single event exposes or loses all mail or the directory. Medium
needs a second failure or affects availability. Low is hygiene.

## The risk register

The risks the module is built against, each with the control as built, what remains, and
its state. A test id (F, D, N) is a check printed by `./test.sh`. State: **built** (the
control exists and a test or file shows it), **partly**, or **open** (it waits for the
platform or for the operator).

| # | Risk | Control as built | Residual | State |
|---|---|---|---|---|
| R1 | The satellite's provider or the WAN's owner obtains a certificate for `mail.<domain>` and intercepts IMAP and submission | CAA on `mail` limited to Let's Encrypt and DNS-01 (SPEC.md, DNS and deliverability) | A certificate issued by Let's Encrypt to someone who controls the zone; no watch of issued certificates and no binding to the ACME account ([ROADMAP.md](../ROADMAP.md)) | Partly: `lib/dns-records.sh`, test F9 |
| R2 | The satellite strips STARTTLS on port 25 and reads inbound mail | MTA-STS (`mtaStsMode`), TLS-RPT, DANE in a signed zone | Senders that honour none of them | Built: F20, F21, F9 |
| R3 | The satellite forges an internal source address to pass an address-based trust rule | OPNsense rules on the forwarded path; no trust rule keyed on address; the edge is never in `mynetworks` | Low | Built: F6 |
| R4 | The satellite reaches other ports or routes into the dmz | natRules for four ports only; OPNsense rules and zone policy; forward chain drop on the VM | Low | Built: F8, F18 |
| R5 | A compromised satellite sends mail that passes SPF | The satellite holds no DKIM key. DMARC policy `dmarcPolicy`, `quarantine` by default, `reject` as an option | SPF-aligned forgery stays possible | Built: `lib/dns-records.sh` |
| R6 | The DNS credential on a dmz VM lets an attacker rewrite DNS | A token limited to one zone; with `acmeChallengeAlias`, a zone kept for the challenge; the site's own credential never on the VM | DNS of that zone (TAPPaaS issue #966, [ROADMAP.md](../ROADMAP.md)) | Partly: SPEC.md, Secrets |
| R7 | The account password ends up in every mail client | The bind flow accepts app passwords only | None | Built: D2 |
| R8 | A stolen app password gives full mailbox access with one factor | Per-device passwords, revocation, the per-user sending limit, `MailLoginFailed` where security monitoring is on | Single factor remains | Open: no multi-factor for mail clients |
| R9 | Password guessing on 587 and 993 | Postfix per-client limits (`smtpLimits`); `MailLoginFailed`; long random app passwords | Failed logins do not feed the firewall's bans (TAPPaaS issue #967, [ROADMAP.md](../ROADMAP.md)) | Partly: F18 |
| R10 | A disabled user keeps access through cached sessions | Direct bind; Dovecot's auth cache is off by default; `revoke-sessions.sh` ends sessions and clears the cache | Up to five minutes for the outpost's search; up to `loginCacheSeconds` more if set | Built: D5 |
| R11 | A mail VM compromise exposes all mailboxes and the DKIM and TLS keys | Minimal services, nightly patching, dmz isolation, no path into mgmt, unprivileged outpost container | High impact, by nature | Built: F18 |
| R12 | A mail VM compromise exposes the user directory through the outpost | Dmz isolation, patching, the confined outpost; `rotate-credentials.sh outpost-token` | Names, addresses and group membership of every user of the site. No passwords (TAPPaaS issue #968, [ROADMAP.md](../ROADMAP.md)) | Open |
| R13 | The mail VM attacks Authentik over the path it needs | It uses the same published endpoint the internet already reaches; no pinhole into mgmt | As for any internet client | Built |
| R14 | Theft or seizure of the server | Nothing on the module's side | The disk is unencrypted (TAPPaaS issue #965, [ROADMAP.md](../ROADMAP.md)) | Open |
| R15 | Backups hold every mailbox for a long time | Retention five weeks, set by `update.sh`; the backup store encrypts on the client | Pre-update snapshots on the node are unencrypted and follow `snapshotRetention` (issue #969) | Built: F13; snapshots partly |
| R16 | No off-site backup: one fire loses all mail | The module does not automate it | Depends on the site's backup service | Open |
| R17 | A compromised account sends spam and burns the address reputation | Per-user rate limit, sender-login match, `MailSendLimitHit` and `MailOutboundRefused` | One burst | Built: D8, F18 |
| R18 | Outbound falls back to IPv6 or a wrong address | IPv4 only; with a satellite, outbound 25 is policy-routed and source-NATed to it | Low | Built: F7 |
| R19 | Outpost and Authentik versions drift apart after an identity upgrade | `pre-update.sh` sets the outpost to Authentik's version at each update; test F12 compares them | A login outage between the identity upgrade and the next update, visible as `MailLoginBackendDown` | Partly: F12 |
| R20 | Supply chain: nixos-mailserver, the outpost image | Pin by commit and hash, and by digest; the platform's nightly vulnerability scan | Upstream compromise | Built: F18 |
| R21 | Alert mail depends on a mail path that is itself blocked | With `relaySiteNotices`, the nodes relay through the mail server | A notice about the mail server itself cannot arrive while it is down | Partly: `site-relay.sh` |
| R22 | Administrators can read every mailbox | SSH key-only, no root login, no admin interface, SSH logins in the logs | Inherent without end-to-end encryption; the rule on who may open a mailbox is the operator's | Partly: F18 |
| R23 | The domain is hijacked at the registrar or DNS host | Registrar lock, multi-factor on both accounts, DNSSEC where offered: the operator's | Provider compromise | Open: operator |
| R24 | Mailboxes of departed users are never deleted | `delete-mailbox.sh` | The module sets no period; backups hold the mailbox until they expire | Partly: the operator sets the rule |
| R25 | A real domain or secret is committed | Settings come from JSON; the placeholder domain is `invalid.example` | The repository scan for secrets is not scripted ([ROADMAP.md](../ROADMAP.md)) | Partly |
| R26 | A flood through the public address saturates the line | OPNsense limits and Postfix limits | A determined flood wins | Built: F18 |
| R27 | Bounces to forged senders (backscatter) | Unknown recipients are refused during SMTP; an Authentik outage defers | Low | Built: D9 |
| R28 | Nextcloud is compromised: the webmail's login opens every mailbox of the mail group | Accepted from the Nextcloud VM's address only; a hash on the mail server and no copy on the mothership; every use logged with the master user's name; every refusal alerted; rotation by one command; `webmailLogin: false` | Control of the Nextcloud VM is control of the group's mail | Built: N2, `MailWebmailLoginRefused` |

## Where the rest is

- How the module is protected, with the check that shows each control: [DESIGN.md](../DESIGN.md).
- What each setting's default enforces, the mapping to ISO/IEC 27001:2022 Annex A,
  ISO/IEC 27017, NIS2 Article 21(2) and GDPR, and the operator's duties:
  [COMPLIANCE.md](../COMPLIANCE.md).
- What is planned to close the open findings: [ROADMAP.md](../ROADMAP.md).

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
