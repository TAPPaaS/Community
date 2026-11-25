# Design: architecture and security

For an operator or reviewer deciding whether to run the `mailserver` module. The full specification is in [SPEC.md](SPEC.md); the compliance settings are in [COMPLIANCE.md](COMPLIANCE.md).

## What it is

- Mail for a domain of your own, on one NixOS VM in the `dmz` zone: Postfix, Dovecot 2.4, Rspamd and ClamAV, through simple-nixos-mailserver.
- All mail stays on that VM. The optional satellite in front of it stores no mail and holds no TLS or DKIM key.
- Users log in with Authentik app passwords. The module adds no user store and no admin interface.
- Webmail is the site's Nextcloud. The module sets it up, so a user's mail account is there on opening Mail, with filters and vacation replies.
- The public ports arrive on the site's own address, or through a `mail-relay` satellite when the home line cannot carry mail.
- It replaces the July draft, a proof of concept that ran at home but could not deliver to the internet.

## Architecture

### Parts on the mail VM

| Part | What it is for |
|---|---|
| Postfix | SMTP: inbound mail on 25, client submission on 465 and 587, outbound delivery. IPv4 only |
| Dovecot 2.4 | Mailbox storage, IMAP on 993, final delivery, login checks for itself and for Postfix |
| Rspamd | Spam scoring, SPF, DKIM and DMARC checks, DKIM signing, the per-user sending limit |
| ClamAV | Malware scan, called by Rspamd. On by default (`virusScanning`) |
| Authentik LDAP outpost | A container that answers LDAP on `127.0.0.1:3389` and asks Authentik. It runs with its own uid, no capabilities, a read-only root and no new privileges |
| Local validating resolver (kresd) | Resolves public names itself and validates DNSSEC, which outbound DANE needs. It also sees the domain's own MX and SPF records, which the site's resolver does not answer for a name that is published inside the site (a website on the bare domain, say). Hands `*.internal` and the name of Authentik to the site's resolver |
| Small web server (nginx) | Serves one file, the MTA-STS policy, on port 8080 for the site's proxy only. Present when the domain is real and `mtaStsMode` is not `none` |
| ACME client | Orders and renews the certificate for `mail.<mailDomain>` by DNS-01 and keeps the certificate's key across renewals |

### Paths

```
 Other mail servers                 Mail clients
        | 25                  465, 587, 993 |
        v                                   v
 +---------------------------------------------------+
 |  Site WAN address            or   mail-relay      |
 |  (direct)                         satellite       |
 |                                   (WireGuard,     |
 |                                    no source NAT) |
 +----------------------------+----------------------+
                              |
                        OPNsense firewall
                  (forwards 25, 465, 587, 993 only)
                              |
                              v
        +-------------------------------------------+
        |  mail VM (dmz)                            |
        |  Postfix  Dovecot  Rspamd  ClamAV         |
        |  LDAP outpost (loopback)   kresd          |
        |  nginx :8080 (policy file)  ACME client   |
        +--+--------+----------+---------+----------+
           |        |          |         ^
           |        |          |         | notices from the
           |        |          |         | Proxmox nodes
           |        |          |         | (submission 587)
           |        |          v
           |        |   Loki (logging module)
           |        v
           |   Backups (PBS, daily, five weeks)
           v
   Site proxy (Caddy, dmz gateway)
     |-- https://identity.<site domain> --> Authentik (mgmt)
     '-- https://mta-sts.<mailDomain>  <-- policy file from :8080
                (published to the internet)

 Outbound mail leaves on port 25 through the WAN, or through the
 satellite (source-NATed to its address).
```

### Mail in and out

- **In.** The sender connects to port 25 on the public address. OPNsense forwards it to the VM. Rspamd checks SPF, DKIM and DMARC, scores spam and scans attachments. Mail for an address that does not exist is refused during the SMTP conversation, so there is no backscatter. Dovecot delivers into the mailbox.
- **Out.** A user submits on 465 or 587 after login. The sender address must match the login. Rspamd signs with the DKIM key and counts the message against the user's hourly limit. Postfix delivers on port 25 over IPv4. With a satellite, outbound port 25 is policy-routed through it and source-NATed to its public address, so SPF and reverse DNS match.
- **Clients.** Plain IMAP (143) and POP3 are off. ManageSieve (4190) runs only for a module of the site that has an opening for it, such as the webmail. TLS 1.2 or newer is required on 465, 587 and 993, and no login works without TLS.
- **Queue.** Delivery is retried for two days. A delay warning goes out after four hours.
- **Attachments.** Types with no business in mail (for example `.exe`, `.js`, `.scr`) are refused outright.

### Login

- A user has a mailbox when they are a member of the instance's Authentik group: `mail-users`, or `mail-users-<env>` for an instance `mailserver-<env>`. The group is managed with `identity-manager`.
- The address is `<Authentik username>@<mailDomain>`. It does not come from the user's Authentik e-mail. The bare username also works as a login name; another domain does not exist.
- The credential is an Authentik app password, one per device. The bind flow's password stage accepts app passwords only, so the account password never works for mail.
- Postfix and Dovecot ask the outpost on every login (direct bind), so a revoked password or a removed user stops at once. The outpost's directory view refreshes every five minutes, so a new member can log in, and a removed member stops receiving mail, within about five minutes. `loginCacheSeconds` trades this for speed.
- The outpost reaches Authentik at its public name through the site's proxy, with the certificate verified.
- `lib/authentik-ldap.sh` creates the group, bind flow, LDAP provider, application, outpost and the lookup service account (`<instance>-bind`), named after the instance. Each environment's mail server has its own set.
- `postmaster@` and `abuse@` forward to `postmasterTarget`.
- The site's Nextcloud has a login of its own, because it signs its users in through Authentik and holds no password of theirs: a master user `webmail-<module>` that opens any mailbox of the mail group, for IMAP, sending and filters. The mail server accepts it from the Nextcloud VM's address only and keeps a hash of its password. `update.sh` makes the password, hands it to both sides and keeps no copy; every update checks that they still match. `webmailLogin: false` turns it off, and users then add their account in Nextcloud by hand, with an app password.
- Nextcloud makes the account for a user whose e-mail address is at the mail domain. A member of the mail group with no address in Authentik gets `<username>@<mailDomain>` from `update.sh`; a member with an address elsewhere is named by the update and left alone.

### DNS, certificate and transport security

`lib/dns-records.sh publish` writes these records for `<mailDomain>`; an update runs it the first time, for a domain with no MX yet, once the DNS host's token is on the mothership. It publishes to Cloudflare; with any other DNS host, set by hand what `lib/dns-records.sh print` shows.

| Record | Purpose | When |
|---|---|---|
| A `mail` | The public address (satellite or WAN). No AAAA | Always |
| MX | `mail.<mailDomain>` | Always |
| SPF | `v=spf1 mx -all` on the domain; `v=spf1 a -all` on `mail` | Always |
| DKIM | `<dkimSelector>._domainkey`, 2048 bit | Always |
| DMARC | `p=quarantine` by default (`dmarcPolicy`), reports to `postmaster@` | Always |
| CAA | On `mail`: Let's Encrypt, DNS-01 only | Always |
| TLS-RPT | `_smtp._tls`, reports to `postmaster@` | Always |
| SRV | `_imaps._tcp`, `_submissions._tcp`, `_submission._tcp` for client setup | Always |
| `_acme-challenge.mail` CNAME | Delegates the certificate challenge to another zone | With `acmeChallengeAlias` |
| TLSA (DANE) | `_25._tcp.mail`, `3 1 1` of the certificate's key | Zone is DNSSEC-signed |
| `_mta-sts` TXT | Id of the MTA-STS policy | Policy is served and `mtaStsMode` is not `none` |

- **Certificate.** Let's Encrypt, by DNS-01. CAA allows nothing else, so whoever controls the public address cannot get a certificate by an HTTP challenge. With `acmeChallengeAlias` the challenge name is a CNAME to a zone kept for the purpose, and the DNS credential on the VM can change only that zone.
- **Key kept across renewals.** The renewal reuses the key (`--reuse-key`). The key changes only when the certificate is issued anew (`rotate-credentials.sh certificate-key`, or a VM rebuilt without its state).
- **DNSSEC and DANE.** In a signed zone the module publishes the TLSA record. Senders that verify DANE (Microsoft 365 among them) hold their mail back when the record does not match the key, so `update.sh` republishes the three records the server determines (DKIM, TLSA, MTA-STS id) when they differ from DNS, once the domain's records have been published. The VM's own resolver validates DNSSEC for outbound DANE.
- **MTA-STS.** Mode `enforce` by default: senders that honour it (Gmail, Microsoft 365) deliver only over TLS to `mail.<mailDomain>` with a valid certificate. The policy file is served at `https://mta-sts.<mailDomain>/.well-known/mta-sts.txt` by the site's proxy from the VM's port 8080, never from the satellite. `pre-update.sh` sets the proxy route from `mailDomain` and closes it when there is no mail domain.
- **Publishing gate.** `publish` refuses a domain or address on a blocklist (`--force` overrides) and refuses `authBackend: local`.
- **Not in DNS.** Reverse DNS of the public address is set at the address's provider.

## Exposure and trust boundaries

### What answers from the internet

| Port | Service | Through |
|---|---|---|
| 25 | SMTP, inbound mail | Site WAN or satellite |
| 465, 587 | Submission (implicit TLS, STARTTLS) | Site WAN or satellite |
| 993 | IMAP over TLS | Site WAN or satellite |
| 443 on `mta-sts.<mailDomain>` | The policy file only | The site's proxy |

Nothing else. Ports 110, 143 and 995 are closed; 4190 is open only to a module named in `clientModules`, never to the internet. SSH (22) is open on the zone interface, is reached from the mothership with a key, and forwards no connections. The VM does not forward packets, and neither the satellite tunnel nor the WAN is in Postfix `mynetworks`.

### What the VM may reach

- The internet, by the dmz zone's default: ACME, DNS, the container registry, and outbound SMTP on port 25.
- Authentik, through the site's proxy at its public name. There is no path from the dmz into mgmt.
- The log receiver (`network:rules`) for shipping the journal.

### Secrets

| Secret | Where | Notes |
|---|---|---|
| Mailboxes | Mail VM, `/var/vmail` | Not encrypted at rest |
| DKIM private key | Mail VM, `/var/dkim/` | |
| Certificate and its key | Mail VM, `/var/lib/acme/` | |
| Outpost token | Mail VM, `/etc/secrets/mailserver-ldap.env` | Reads the whole directory, see below |
| Lookup account password | Mail VM, `/etc/secrets/mailserver-ldap-bind.pw` | An app password that does not expire |
| Certificate DNS credential | Mothership `~/secrets/mailserver-acme-dns.env`; copy on the VM at `/etc/secrets/acme-dns-credentials.env` | With `acmeChallengeAlias`, valid for the challenge zone only |
| DNS publishing token | Mothership `~/secrets/mailserver-dns.env` only | Never on the VM |
| Authentik API credential | Mothership only | Used by the scripts |
| `site-notify` app password | Held by the Proxmox nodes in `/etc/postfix/sasl_passwd` | |
| The webmail's login | The password: Nextcloud's database. A hash of it: mail VM, `/var/lib/mail-webmail/master`, readable by root and Dovecot. Nowhere on the mothership | Opens every mailbox of the mail group, from the Nextcloud VM's address only |

All files under `/etc/secrets/` are readable by root only (test F18).

### What the satellite can and cannot see

- It sees every connection's addresses and the content of mail sent to or from the server without TLS.
- It holds no mail, no DKIM key and no TLS key. It holds its own tunnel key.
- It forwards four ports and nothing else, without source NAT, so the VM sees the real client address (test F6).
- It cannot get a certificate for `mail.<mailDomain>`: CAA permits DNS-01 only.
- A compromised satellite could send forged-source packets into the tunnel. They reach only the four forwarded ports.
- Replacing it is a runbook ([docs/runbooks.md](docs/runbooks.md), section 5).

### What the outpost can read in Authentik

The outpost's token and the lookup account can read the whole Authentik directory: every account and group of the site, with addresses, group membership and the superuser flag. Passwords are not readable. A compromised mail VM therefore exposes the directory (TAPPaaS issue #968). Rotation of both secrets is `rotate-credentials.sh outpost-token` and `lookup-password`.

## Security controls

| Control | How | Test |
|---|---|---|
| Only four mail ports open; legacy ports closed | VM firewall, OPNsense forwards | F2, F3, F5, F8 |
| No packet forwarding | `net.ipv4.ip_forward = 0` | F18 |
| Secrets readable by root only | File modes under `/etc/secrets/` | F18 |
| The webmail's login works from one address and reaches members' mailboxes only | A master user bound to the Nextcloud VM's address, its password stored as a hash; sending stays bound to the mailbox's own address | N2 |
| Outpost confined, pinned by digest | Own uid, no capabilities, read-only root; digest resolved by `pre-update.sh` | F18 |
| Outpost matches Authentik's version | `pre-update.sh` sets it | F12 |
| App passwords only | Bind flow's password stage | D1, D2, D3 |
| Only group members have mailboxes | LDAP filter on the group | D4 |
| Removal stops access | Direct bind; `revoke-sessions.sh` | D5 |
| No open relay; submission needs login | Postfix restrictions | D6, D7 |
| Sender must match the login | Postfix | D8 |
| No backscatter | Unknown recipients refused in SMTP | D9 |
| DKIM signing | Rspamd | D10 |
| Spam, virus and attachment filtering | Rspamd, ClamAV, blocked types | D11 |
| Mailbox quota | Dovecot quota (`mailQuota`) | D12 |
| TLS 1.2 or newer, no cleartext login | Postfix and Dovecot settings | D13 |
| Connection, message and login rate limits | Postfix per-client limits (`smtpLimits`) | F18 |
| Per-user sending limit | Rspamd rate limit (`sendLimitPerHour`) | Configuration; alert `send-limit` |
| Real client address kept | No source NAT on the edge | F6 |
| Outbound leaves from the public address | Policy routing, IPv4 only | F7 |
| SPF, DKIM, DMARC, CAA, SRV, reverse DNS match | `lib/dns-records.sh check` | F9 |
| DANE record matches the key; DNSSEC validated | kresd; TLSA published | F20 |
| MTA-STS policy served | nginx behind the site's proxy | F21 |
| Certificate valid with more than 14 days left | ACME, alert on renewal failure | F4 |
| Not on a blocklist | Checked on every test and update | F14 |
| Backups exist and are recent | PBS, daily | F13 |
| Mail volume and queue healthy | Alert and check | F10, F11 |
| Internal names resolve | kresd and the site resolver | F19 |

Nine alert rules (`mailserver-alerts.json`) watch login failures, an unreachable login backend, a refused login as the webmail, refused outbound mail, a stuck queue, the sending limit, viruses found, relay probing and certificate renewal. Alert mail reaches the operator through the mail server itself once `site-relay.sh` has been run, so alerts about the mail server do not arrive while it is down.

## How it plugs into TAPPaaS

### Services

| Service | Used for |
|---|---|
| `cluster:vm`, `cluster:ha` | The VM and its restart on another node. Defaults: 2 cores, 4096 MB (ClamAV holds about 1 GB of it), a 32 GB disk, and a portable CPU model (`x86-64-v3`) so HA can move it between nodes with different CPUs |
| `templates:nixos` | Builds `mailserver.nix` with `mailserver.json` on the mothership |
| `backup:vm` | Daily PBS backup. Retention is five weeks, set by the module where none is set; `backup-manager modify mailserver --retention <spec>` changes it |
| `network:nat` | Forwards for 25, 465, 587, 993. A module with `natVia=satellite` has no forwards on the WAN |
| `network:proxy` | Publishes the MTA-STS policy file from port 8080 |
| `network:rules` | The pinhole to the log receiver |
| `logging:logs` (integrates) | Ships the journal to Loki; renders `mailserver-alerts.json` into alert rules |

### Hooks

| Script | What it does |
|---|---|
| `pre-update.sh` | Sets the outpost image to Authentik's version, pinned by digest; sets or closes the MTA-STS proxy route |
| `install.sh`, `update.sh` | Authentik objects, secrets on the VM, the certificate order, republishing the records the server determines, the webmail's login on the mail server and in Nextcloud, a blocklist heads-up |
| `test.sh` | Run by the update sweep before and after each update |

Operating scripts: `revoke-sessions.sh`, `delete-mailbox.sh`, `rotate-credentials.sh`, `audit-log.sh`, `site-relay.sh`, `lib/preflight.sh`, `lib/dns-records.sh`. Procedures are in [docs/runbooks.md](docs/runbooks.md); the notice for mail users is [docs/user-notice.md](docs/user-notice.md).

### Fields

Set in `/home/tappaas/config/mailserver.json`, then `module-manager update mailserver`. Full text in [fields.json](fields.json).

| Field | One line |
|---|---|
| `mailDomain` | The mail domain. Unset, the server runs as `mail.invalid.example` |
| `authBackend` | `ldap` (default) or `local` (two test accounts, never publishable) |
| `postmasterTarget` | Mailbox for `postmaster@` and `abuse@` |
| `mailQuota` | Per-mailbox quota, default 5G |
| `virusScanning` | ClamAV on or off, default on |
| `smtpLimits` | Per-client connection, message and login limits, default on |
| `sendLimitPerHour` | Messages per user per hour, default 200 |
| `loginCacheSeconds` | How long a successful login is remembered, default 0 |
| `dmarcPolicy` | `quarantine` (default), `reject` or `none` |
| `mtaStsMode` | `enforce` (default), `testing` or `none` |
| `dkimSelector` | Selector of the DKIM key; changing it rotates the key |
| `clientZones` | Zones inside the site whose mail programs reach the server directly; the site's active client zones by default |
| `clientModules` | Modules that reach the server directly, filters included; the site's `nextcloud` by default |
| `webmailLogin` | The site's Nextcloud gets a login of its own that opens any mailbox, so it creates its users' mail accounts itself; on by default |
| `relaySiteNotices` | The site's nodes send their notices through the mail server; off by default |
| `acmeDnsProvider` | lego provider for the DNS-01 challenge |
| `acmeChallengeAlias` | Delegates the challenge to a name in another zone |
| `dnsHost` | `cloudflare`, for publishing the records |
| `outpostImage` | Set by `pre-update.sh` |

### Tests

`test.sh` runs the F tier (services, ports, certificate, DNS, public path, hardening), the D tier (login and mail flow with test accounts) and the N checks (the webmail's path and its login). `tests/s3-eval.sh` evaluates `mailserver.nix` with sample fields. `module-manager validate --blueprint .` checks the module files. `tests/load.py` repeats the load figures in [docs/performance.md](docs/performance.md).

## Limits today and what is coming

| Limit | Issue | What changes in the module when it lands |
|---|---|---|
| The mail name is unreachable from inside a site whose wildcard DNS covers the domain | #964, released | The foundation gives each published name its own inside DNS entry: with `natDomain` (set by `pre-update.sh`) the mail name leads to the mail VM, and the field `clientZones` names the zones whose mail programs may reach ports 465, 587 and 993. A zone must be in the dmz's `pinhole-allowed-from`. Test F22 checks it |
| No encryption at rest | #965 | Waits on the foundation (ADR-051). To be designed in the module |
| The certificate DNS credential sits on the VM (reduced by `acmeChallengeAlias`) | #966 | A foundation certificate service would remove the credential from the VM, and the module would stop copying `acme-dns-credentials.env` |
| Failed mail logins do not feed the firewall's bans, and the intrusion detection does not inspect the satellite tunnel | #967 | Confirmed by the foundation: CrowdSec bans do apply to traffic through the tunnel, since the real client address is kept. Planned: a module supplies its own log sources for CrowdSec, and failed logins are then banned at the firewall |
| The outpost on the VM can read the whole directory | #968 | A foundation directory endpoint limited to the mail group would replace the outpost's token and lookup account |
| Pre-update snapshots: the site keeps the newest five per guest (`snapshotRetention`), with no maximum age and no per-module value | #969 | Planned: a per-module value and a maximum age; the module then keeps one |
| Off-site backup is not automated by the module | | It depends on how the site's TAPPaaS backup service is set up: a remote peer that pulls the site's backups (`backup-manager peer add remote <name>`) or a satellite with the `backup` role. The module changes nothing |
| Mail login is one factor | | Webmail in Nextcloud is behind Authentik's sign-in, which gives two factors to those who use only webmail. Planned as an option for mail programs: a device certificate the server requires at login, issued from a self-service page behind Authentik |
| The webmail holds a login that opens every mailbox | | Accepted from the Nextcloud VM's address only, logged, and alerted when refused (`webmailLogin`). A sign-in with each user's own Authentik token needs no such login: the Mail app has it from its 6.0 line, and the module moves to it when the site's Nextcloud and Dovecot both carry it |
| The update sets up Nextcloud's Mail app over SSH | #715 | A `mailbox` service between the two modules would replace that, once the foundation has service contracts for it |
| The setup without a satellite is built but not verified end to end | | Needs a test on a site with its own mail-capable address |
| No certificate transparency watch | | To be designed |
| No optional outbound relay | | To be designed |
