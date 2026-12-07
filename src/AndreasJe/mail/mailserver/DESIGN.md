# Design: architecture and security

For an operator or reviewer deciding whether to run the `mailserver` module. The specification is in [SPEC.md](SPEC.md); the compliance settings are in [COMPLIANCE.md](COMPLIANCE.md); planned work is in [ROADMAP.md](ROADMAP.md). Terms (mothership, satellite, zone, pinhole, outpost, environment) are explained in the [README](README.md#terms). The ids in the controls table (F, N, D) are checks in `test.sh`; `./test.sh` prints them.

## What it is

- Mail for a domain of your own, on one NixOS VM in the `dmz` network zone: Postfix, Dovecot 2.4, Rspamd and ClamAV, through simple-nixos-mailserver.
- All mail stays on that VM. The satellite, where there is one, stores no mail and holds no TLS or DKIM key.
- Users log in with Authentik app passwords. The module adds no user store and no admin interface.
- Webmail is the site's Nextcloud. The module sets it up, so a user's mail account is there on opening Mail, with filters and vacation replies.
- The public ports arrive through a satellite (a rented public server running the `satellite` module with the `mail-relay` role), or on the site's own address where the operator opens them there. Installing the module opens nothing to the internet.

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
           |   Backups (Proxmox Backup Server, daily, five weeks)
           v
   Site proxy (Caddy, dmz gateway)
     |-- https://identity.<site domain> --> Authentik (mgmt)
     '-- https://mta-sts.<mailDomain>  <-- policy file from :8080
                (published to the internet)

 Outbound mail leaves on port 25 through the WAN, or through the
 satellite, where there is one (source-NATed to its address).
```

### Mail in and out

- **In.** The sender connects to port 25 on the public address. OPNsense forwards it to the VM. Rspamd checks SPF, DKIM and DMARC, scores spam and scans attachments. Mail for an address that does not exist is refused during the SMTP conversation, so there is no backscatter. Dovecot delivers into the mailbox.
- **Out.** A user submits on 465 or 587 after login. The sender address must match the login. Rspamd signs with the DKIM key and counts the message against the user's hourly limit. Postfix delivers on port 25 over IPv4. Where a satellite is used, outbound port 25 is policy-routed through it and source-NATed to its public address, so SPF and reverse DNS match.
- **Clients.** Plain IMAP (143) and POP3 are off. ManageSieve (4190) runs only for a module of the site that has an opening for it, such as the webmail. TLS 1.2 or newer is required on 465, 587 and 993, and no login works without TLS.
- **Queue.** Delivery is retried for two days. A delay warning goes out after four hours.
- **Attachments.** Types with no business in mail (for example `.exe`, `.js`, `.scr`) are refused outright.

### Login

- A user has a mailbox when they are a member of the instance's Authentik group: `mail-users`, or `mail-users-<environment>` for an instance `mailserver-<environment>` (the mail server of one environment, with its own domain). The group is managed with `identity-manager`.
- The address is `<Authentik username>@<mailDomain>`. It does not come from the user's Authentik e-mail. The bare username also works as a login name; another domain does not exist. With `extraDomains`, `<Authentik username>@<extra domain>` is the same mailbox: the LDAP lookup accepts every domain of the server, and Dovecot turns each name into `<username>@<mailDomain>`, for delivery as for login. Its owner may send as it; nobody else may.
- The credential is an Authentik app password, one per device. The bind flow's password stage accepts app passwords only, so the account password never works for mail.
- Postfix and Dovecot ask the outpost on every login (direct bind), so a revoked password or a removed user stops at once. The outpost's directory view refreshes every five minutes, so a new member can log in, and a removed member stops receiving mail, within about five minutes. `loginCacheSeconds` trades this for speed.
- The outpost reaches Authentik at its public name, `identity.<site domain>`, through the site's proxy, with the certificate verified.
- `lib/authentik-ldap.sh` creates the objects listed under "What the update changes outside the mail VM", named after the instance. Each instance has its own set.
- `postmaster@` and `abuse@` of every domain forward to `postmasterTarget`.
- With `mailAliases`, an Authentik group `mail-alias-<name>` is the shared address `<name>@<every domain>`: a Postfix LDAP map finds the group's members that are also in the mail group, for delivery and as the owners allowed to send as it. No member with a mailbox, no address. `<user>+<anything>` reaches `<user>` (recipient delimiter); `recipientDelimiter: "+-"` adds `<user>-<anything>`.
- The site's Nextcloud can have a login of its own (`webmailLogin: true`; off by default). It signs its users in through Authentik and holds no password of theirs, so it opens their mailboxes only with a master user `webmail-<module>` that opens any mailbox of the mail group, for IMAP, sending and filters. The mail server accepts it from the Nextcloud VM's address only and keeps a hash of its password. `update.sh` makes the password, hands it to both sides and keeps no copy; every update checks that they still match. Without it, users add their account in Nextcloud by hand, with an app password.
- Nextcloud makes the account for a user whose e-mail address is at the mail domain. A member of the mail group with no address in Authentik gets `<username>@<mailDomain>` from `update.sh`; a member with an address elsewhere is named by the update and left alone.

### DNS, certificate and transport security

`lib/dns-records.sh publish` writes these records for `<mailDomain>`; an update runs it the first time, for a domain with no MX yet, once the DNS host's token is on the mothership. Publishing is implemented for Cloudflare only; with any other DNS host, set by hand what `lib/dns-records.sh print` shows.

| Record | Purpose | When |
|---|---|---|
| A `mail` | The public address (satellite or WAN). No AAAA | Always |
| MX | `mail.<mailDomain>` | Always |
| SPF | `v=spf1 mx -all` on the domain; `v=spf1 a -all` on `mail` | Always |
| DKIM | `<dkimSelector>._domainkey` | Always |
| DMARC | `p=quarantine` by default (`dmarcPolicy`), reports to `postmaster@` | Always |
| CAA | On `mail`: Let's Encrypt, DNS-01 only | Always |
| TLS-RPT | `_smtp._tls`, reports to `postmaster@` | Always |
| SRV | `_imaps._tcp`, `_submissions._tcp`, `_submission._tcp` for client setup | Always |
| `_acme-challenge.mail` CNAME | Delegates the certificate challenge to another zone | With `acmeChallengeAlias` |
| TLSA (DANE) | `_25._tcp.mail`, `3 1 1` of the certificate's key | Zone is DNSSEC-signed |
| `_mta-sts` TXT | Id of the MTA-STS policy | Policy is served and `mtaStsMode` is not `none` |

Each of `extraDomains` gets, in its own zone, MX to `mail.<mailDomain>`, SPF, its own DKIM key, DMARC and TLS-RPT with reports to its own `postmaster@`, the SRV records and `_mta-sts`. The address, CAA, the challenge alias and TLSA belong to the server's one name and stay in the primary's zone; the certificate names `mail.<mailDomain>` alone (SPEC.md, section 9.1).

- **Certificate.** Let's Encrypt, by DNS-01. CAA allows nothing else, so whoever controls the public address cannot get a certificate by an HTTP challenge. With `acmeChallengeAlias` the challenge name is a CNAME to a zone kept for the purpose, and the DNS credential on the VM can change only that zone.
- **Key kept across renewals.** The renewal reuses the key (`--reuse-key`). The key changes only when the certificate is issued anew (`rotate-credentials.sh certificate-key`, or a VM rebuilt without its state).
- **DNSSEC and DANE.** In a signed zone the module publishes the TLSA record. Senders that verify DANE (Microsoft 365 among them) hold their mail back when the record does not match the key, so the update republishes the three records the server determines (DKIM, TLSA, MTA-STS id) when they differ from DNS, once the domain's records have been published. The VM's own resolver validates DNSSEC for outbound DANE.
- **MTA-STS.** Mode `enforce` by default: senders that honour it (Gmail, Microsoft 365) deliver only over TLS to `mail.<mailDomain>` with a valid certificate. The policy file is served at `https://mta-sts.<mailDomain>/.well-known/mta-sts.txt` by the site's proxy from the VM's port 8080, never from the satellite. `pre-update.sh` sets the proxy route from `mailDomain` and closes it when there is no mail domain or `mtaStsMode` is `none`; each extra domain gets a route `mta-sts.<domain>` of its own to the same file. It also has ca-manager publish those names (A and AAAA at the site's address, with the proxy's owner and names) before the proxy runs, so the names get their certificates under any `dnsMode`, also outside the environment's domain. `check` fails until each policy is read over HTTPS with a valid certificate and its `_mta-sts` id matches.
- **Publishing gate.** `publish` refuses a domain or address on a blocklist (`--force` overrides) and refuses `authBackend: local`.
- **Not in DNS.** Reverse DNS of the public address is set at the address's provider.

## What the update changes outside the mail VM

`module-manager update mailserver` (and the install, which runs the same steps) acts on these places. `pre-update.sh` runs first; `update.sh` follows the NixOS rebuild.

| Where | What | By |
|---|---|---|
| Authentik | The group `mail-users` (or `mail-users-<environment>`); a bind flow `<instance>-bind` with its identification, password (app passwords only, five failed attempts) and login stages; an LDAP provider and the application `Mail (<instance>)`, usable by the group and the service account; a role `<instance>-ldap-search` that may search the whole directory; the outpost `<instance>`; the service account `<instance>-bind` with a non-expiring app password. With `relaySiteNotices`, the service account `site-notify` and its non-expiring app password. The e-mail address `<username>@<mailDomain>` of mail-group members who have none | `update.sh`, `lib/authentik-ldap.sh`, `site-relay.sh`, `lib/webmail-login.sh`, using the platform's API credential on the mothership. Nothing is deleted |
| Nextcloud | Over SSH as `tappaas`: `sudo nextcloud-occ` and a database read for the Mail app's settings row and stored password; the Mail app's own HTTP interface on 127.0.0.1 with an administrator token `tappaas-mailserver`, made for the call and removed at its end; the Mail app's provisioning for the mail domain and the accounts made from it; the `email` setting of users Nextcloud knows without one. When the password is rotated, `occ mail:account:update` puts it briefly in a command line on the Nextcloud VM. Nothing happens where the Mail app is missing or the user ids are not the Authentik user names | `lib/webmail-login.sh`, `lib/webmail-nextcloud.sh` |
| Proxmox nodes | With `relaySiteNotices`: the package `libsasl2-modules` where missing; Postfix `relayhost`, `/etc/postfix/sasl_passwd`, `sender_canonical`; the original `main.cf` kept as `main.cf.before-site-relay`. Setting the field back undoes nothing | `site-relay.sh` |
| Public DNS (ca-manager) | The A and AAAA records of `mta-sts.<each domain>`, owner `<instance>`, as `network:proxy` makes them | `pre-update.sh` |
| The installed config | The MTA-STS proxy route; `natDomain`; the module's whole `ingress` list (client zones and client modules) and port 4190 among its ports only while a module has that opening; the outpost image at Authentik's version, pinned by digest (asked of `ghcr.io` anonymously) | `pre-update.sh` |
| DNS host | The records in the DNS table, first when the domain has no MX and the token file exists (or ca-manager can), later those the server determines; the DNS credential and the certificate order | `update.sh`, `lib/dns-records.sh` |
| ca-manager on the mothership | Where it can (SPEC.md, section 9.2): the records owned by `<instance>` (`record put`); with `natVia` `wan` the mail A record, owner `<instance>-mx` (`record converge --ipv4-only`); the certificate named `<instance>` for `mail.<mailDomain>` (`acme-cert issue --reuse-key`, `cert deliver`); with `rotate-credentials.sh certificate-key`, `cert remove`. `pre-update.sh` sets `certificateSource` to `platform` once | `update.sh`, `pre-update.sh`, `lib/platform.sh` |
| Backups | Retention five weeks, where none is set | `update.sh` |

## Exposure and trust boundaries

### What answers from the internet

| Port | Service | Through |
|---|---|---|
| 25 | SMTP, inbound mail | Site WAN or satellite |
| 465, 587 | Submission (implicit TLS, STARTTLS) | Site WAN or satellite |
| 993 | IMAP over TLS | Site WAN or satellite |
| 443 on `mta-sts.<mailDomain>` | The policy file only | The site's proxy |

Nothing else. Ports 110, 143 and 995 are closed; 4190 is never on the public address. SSH (22) is open on the zone interface, is reached from the mothership with a key, and forwards no connections. The VM does not forward packets, and neither the satellite tunnel nor the WAN is in Postfix `mynetworks` (the package default, shown by D6).

### Inside the site

| Who | Ports | Rule |
|---|---|---|
| Client zones | 465, 587, 993 | `clientZones`; unset, every active client zone that the mail server's zone takes openings from. Login is required |
| Client modules | 465, 587, 993, 4190 | `clientModules`; unset, the site's `nextcloud`, where its zone is allowed. The firewall opens these for that module's address alone |

The VM's own firewall opens 4190 to any source while ManageSieve is on; the site firewall restricts it to the modules above (check N1). `[]` closes either list.

### What the VM may reach

- The internet, by the dmz zone's default: ACME, DNS, the container registry, and outbound SMTP on port 25.
- Authentik, through the site's proxy at its public name. There is no path from the dmz into mgmt.
- The log receiver (`network:rules`) for shipping the journal.

### What leaves the site

| To | What | When |
|---|---|---|
| Other mail servers | Mail, over TLS where they offer it | Always |
| Let's Encrypt | The certificate order (DNS-01) | Issue and renewal |
| The DNS host | DNS records and the challenge name | Publication, issue |
| Blocklists (Spamhaus, Barracuda, SpamCop) | The domain and the public address, in DNS lookups | Preflight, update, test, publish |
| `ghcr.io` | An anonymous request for the outpost image's digest | `pre-update.sh` |
| The container registry and NixOS sources | The outpost image, the mail package (pinned by commit and hash) | Build |
| `api.ipify.org`, a large mail provider's server on port 25, public resolvers 1.1.1.1 and 8.8.8.8, `publicsuffix.org` | The site's public address; a connection probe; DNS queries | Tests and tools only |

### Secrets

| Secret | Where | Rotation | Notes |
|---|---|---|---|
| Mailboxes | Mail VM, `/var/vmail` | | Not encrypted at rest |
| DKIM private key | Mail VM, `/var/dkim/` | `dkimSelector` | Audited paths, see below |
| Certificate and its key | Mail VM, `/var/lib/acme/`; with `certificateSource: platform` in `/var/lib/mail-cert/` and in ca-manager's key dir on the mothership | `rotate-credentials.sh certificate-key` | |
| Outpost token | Mail VM, `/etc/secrets/mailserver-ldap.env` | `rotate-credentials.sh outpost-token` | Reads the whole directory, see below |
| Lookup account password | Mail VM, `/etc/secrets/mailserver-ldap-bind.pw` | `rotate-credentials.sh lookup-password` | An app password that does not expire |
| Certificate DNS credential | Mothership `~/secrets/mailserver-acme-dns.env`; copy on the VM at `/etc/secrets/acme-dns-credentials.env` | By the DNS host | With `acmeChallengeAlias`, valid for the challenge zone only. None with `certificateSource: platform`: the site's provider credential stays in ca-manager on the mothership |
| DNS publishing token | Mothership `~/secrets/mailserver-dns.env` only | By the DNS host | Never on the VM |
| Authentik API credential | Mothership `~/.authentik-credentials.txt` | The platform's | The platform's own; the scripts use it |
| `site-notify` app password | Held by the Proxmox nodes in `/etc/postfix/sasl_passwd`; non-expiring | `site-relay.sh --new-password <node>...` | |
| The webmail's login | The password: Nextcloud's database, in clear (the Mail app stores it so). A hash: mail VM, `/var/lib/mail-webmail/master`, readable by root and Dovecot. Nowhere on the mothership | `rotate-credentials.sh webmail-login` | Opens every mailbox of the mail group, from the Nextcloud VM's address only |
| Nextcloud administrator token `tappaas-mailserver` | Nextcloud, for the length of one update step | Exists only during an update | Removed at the end of the call |

All files under `/etc/secrets/` are readable by root only (test F18).

### What the satellite can and cannot see

Where a satellite is used:

- It sees every connection's addresses and the content of mail sent to or from the server without TLS.
- It holds no mail, no DKIM key and no TLS key. It holds its own tunnel key.
- It forwards four ports and nothing else, without source NAT, so the VM sees the real client address (test F6).
- It cannot get a certificate for `mail.<mailDomain>`: CAA permits DNS-01 only.
- A compromised satellite could send forged-source packets into the tunnel. They reach only the four forwarded ports.
- Replacing it is a runbook ([docs/runbooks.md](docs/runbooks.md), "Rebuild or replace the satellite").

### What the outpost can read in Authentik

The outpost's token and the lookup account can read the whole Authentik directory: every account and group of the site, with addresses, group membership and the superuser flag. Passwords are not readable. A compromised mail VM therefore exposes the directory (TAPPaaS issue #968). Rotation of both secrets is `rotate-credentials.sh outpost-token` and `lookup-password`.

## Logging and alerts

- **What is shipped.** The platform installs a log client on the VM because the module lists `logging:logs` in `integratesWith`; `network:rules` gives the pinhole to the receiver. The journal goes to the site's Loki with labels host, zone, unit and severity. The client drops units that handle secrets and scrubs values of password-, token- and secret-like keys. It does not scrub addresses: mail logs hold sender and recipient addresses, login names and client addresses.
- **Retention** is the site's Loki setting, 30 days by default; the platform's security streams are kept longer.
- **Audited paths.** `config."logging:logs".securityPaths` names `/var/lib/mail-webmail` and `/var/dkim`; with `/etc/secrets` and the SSH key directories, changes to them are recorded by the kernel's audit and shipped.
- **Nine alert rules** (`mailserver-alerts.json`). Four are operational and are mailed as ordinary alerts: the login backend unreachable (MailLoginBackendDown), refused outbound mail (MailOutboundRefused), a stuck queue (MailQueueDeferred) and a failed certificate renewal (MailCertificateRenewalFailed). Five are marked as security events: login failures (MailLoginFailed, warning), a refused login as the webmail (MailWebmailLoginRefused, critical), the sending limit (MailSendLimitHit, warning), viruses found (MailVirusFound, info) and relay probing (MailRelayProbing, info). The security rules apply only where the site's security monitoring is on (on by default on medium and large sites); without it the five do not exist. A hit is recorded (info), mailed on the first hit and held 24 hours (warning), or mailed at once and held until an operator acknowledges it (critical). A captured label such as the client address is part of the alert mail. Disk, backup age, certificate age, outpost version and blocklists are checked by `test.sh`, not by alert rules.
- **Where alert mail goes.** It goes to the site's recipients, mailed from a Proxmox node. Where the provider blocks outbound port 25 it does not leave unless the nodes relay through the mail server (`relaySiteNotices`); alerts about the mail server itself cannot arrive while it is down.

## Security controls

| Control | How | Check in `test.sh` |
|---|---|---|
| Only four mail ports open to the internet; legacy ports closed | VM firewall, site firewall forwards | F2, F3, F5, F8 |
| ManageSieve not on the public address; on only where a module has an opening | VM firewall, site firewall | N1 |
| No packet forwarding | `net.ipv4.ip_forward = 0` | F18 |
| Secrets readable by root only | File modes under `/etc/secrets/` | F18 |
| The webmail's login works from one address, reaches members' mailboxes only and cannot send as another mailbox's address | A master user bound to the Nextcloud VM's address, its password stored as a hash | N2 |
| Outpost confined, pinned by digest | Own uid, no capabilities, read-only root; digest resolved by `pre-update.sh` | F18 |
| Outpost matches Authentik's version | `pre-update.sh` sets it | F12 |
| App passwords only | Bind flow's password stage | D1, D2, D3 |
| Only group members have mailboxes | LDAP filter on the group | D4 |
| Removal stops access | Direct bind; `revoke-sessions.sh` ends open sessions | D5, D14 |
| No open relay; submission needs login | Postfix restrictions | D6, D7 |
| Sender must match the login | Postfix | D8; D15 for each extra domain |
| No backscatter | Unknown recipients refused in SMTP | D9 |
| DKIM signing | Rspamd, one key per domain | D10; D15 for each extra domain |
| Spam, virus and attachment filtering | Rspamd, ClamAV, blocked types | D11 |
| Mailbox quota | Dovecot quota (`mailQuota`) | D12 |
| TLS 1.2 or newer, no cleartext login | The mail package's default; tested on 465 and 993 | D13 |
| Connection, message and login rate limits | Postfix per-client limits (`smtpLimits`) | F18 |
| Per-user sending limit | Rspamd rate limit (`sendLimitPerHour`); alert MailSendLimitHit | F18 |
| Real client address kept | No source NAT on the edge | F6 |
| Outbound leaves from the public address | Policy routing, IPv4 only | F7 |
| A, MX, SPF, DKIM, the MTA-STS id, the challenge name and reverse DNS match; DMARC, TLS-RPT, SRV and CAA are reported when missing | `lib/dns-records.sh check` | F9 (fails on the first group, and on any of the second that is published but different) |
| DANE record matches the key; DNSSEC validated | kresd; TLSA published | F20 |
| MTA-STS policy served | nginx behind the site's proxy | F21 |
| Certificate valid with more than 14 days left | ACME; alert MailCertificateRenewalFailed | F4 |
| Blocklist listing is reported | Checked on every test and update; told, never failed | F14 |
| Backups exist and are recent | Proxmox Backup Server, daily | F13 |
| Mail volume and queue | Check (F10, F11); alert MailQueueDeferred | F10, F11 |
| Only this server may send for the domain | SPF `-all` | F9 (SPF record) |
| Certificates by DNS-01 only | CAA on `mail.<mailDomain>` | F9: a CAA record that differs fails; a missing one is reported |
| Certificate key kept across renewals, so the DANE record stays true | `--reuse-key` in `mailserver.nix` | F25 |
| Mail is IPv4 only; no AAAA record | `mailserver.nix` | F23 |
| SSH: key only, no root login, no TCP forwarding | `mailserver.nix` | F18 |
| Nothing on the VM trusts an address: `mynetworks` is the mail package's default, loopback only | Package default | D6 |
| Every login asks Authentik | Direct bind; no cache unless `loginCacheSeconds` | D5 |
| Bring-up test passwords removed from the VM when `authBackend` is `ldap` | A cleanup unit in `mailserver.nix` | F18 |
| Publishing refused from a blocklisted domain or address, and in `local` mode | `lib/dns-records.sh publish` (`--force` overrides the first) | F26 for `local` mode; the blocklist lookups are F14 |
| Message size 20 MB | The mail package's default | F24 |
| New group members seen within five minutes | The outpost's cached directory view | D1 (the run waits at most six minutes for its new test users) |
| Queue: retried two days, delay warning after four hours | `mailserver.nix` | F24 |
| Internal names resolve | kresd and the site resolver | F19, F22 |

## How it plugs into TAPPaaS

### Services

| Service | Used for |
|---|---|
| `cluster:vm`, `cluster:ha` | The VM and its restart on another node. Defaults: 2 cores, 4096 MB (ClamAV holds about 1 GB of it), a 32 GB disk, and a portable CPU model (`x86-64-v3`) so HA can move it between nodes with different CPUs |
| `templates:nixos` | Builds `mailserver.nix` with `mailserver.json` on the mothership |
| `backup:vm` | Daily Proxmox Backup Server backup. Retention is five weeks, set by the module where none is set; `backup-manager modify mailserver --retention <spec>` changes it |
| `network:nat` | Forwards for 25, 465, 587, 993, and `natDomain` for the inside name. The module ships with `natVia=satellite`: no forwards on the site's own address unless the operator sets `natVia=wan` |
| `network:proxy` | Publishes the MTA-STS policy file from port 8080 |
| `network:rules` | The pinhole to the log receiver and the openings for client zones and modules |
| `logging:logs` (integrates) | Ships the journal to Loki; renders `mailserver-alerts.json` into alert rules; records changes under `securityPaths` |

### Hooks

| Script | What it does |
|---|---|
| `pre-update.sh` | Sets the proxy route of the MTA-STS policy (closed without a mail domain or with `mtaStsMode` `none`) and has ca-manager publish the policy names; sets `natDomain`; rewrites the module's `ingress` (client zones, client modules) and the port 4190 entry; names client zones that have no opening and prints the command that allows one; sets the outpost image to Authentik's version, pinned by digest |
| `install.sh`, `update.sh` | With `ldap`: the Authentik objects and the outpost's secrets on the VM, a restart of the outpost and mail services; with `local`: waits for the test accounts. Then: first publication of the DNS records (`dnsHost` `cloudflare`, token file present, no MX yet); the DNS credential and the certificate order; republishing the DKIM, DANE and MTA-STS records the server determines when they differ; a blocklist notice; backup retention of five weeks where none is set; the webmail's login on the mail server and in Nextcloud; `site-relay.sh` for every node when `relaySiteNotices` is on |
| `test.sh` | Run by the update before and after each update; only failures the update introduced count |

Operating scripts: `set-field.sh`, `revoke-sessions.sh`, `delete-mailbox.sh`, `rotate-credentials.sh`, `audit-log.sh`, `site-relay.sh`, `lib/preflight.sh`, `lib/dns-records.sh`. Procedures are in [docs/runbooks.md](docs/runbooks.md); the notice for mail users is [docs/user-notice.md](docs/user-notice.md). There is no `delete.sh`: see INSTALL.md, "Before you delete the module".

### Fields

Set fields with `./set-field.sh <field> <value>` (INSTALL.md), then `module-manager update mailserver`. The full list is in [SPEC.md](SPEC.md), "Module fields"; what each default enforces is in [COMPLIANCE.md](COMPLIANCE.md), "Settings".

### Tests

`test.sh` runs in one pass: F (services, ports, certificate, DNS, public path, hardening), N (N1 ManageSieve, N2 the webmail's login) and D (login and mail flow with test accounts). With `ldap` it creates three temporary Authentik users with short-lived app passwords, their mailboxes and test mail (and, with `mailAliases`, a temporary alias group), and removes them. The public-path checks (F5 to F9, F20, F21) need the public address: a satellite that carries the module, or `MAILSERVER_PUBLIC_IP`. `tests/s3-eval.sh` evaluates `mailserver.nix` with sample settings. `module-manager validate --blueprint .` checks the module files. `tests/load.py` repeats the load figures in [docs/performance.md](docs/performance.md).

## Limits

- Publishing DNS records is implemented for Cloudflare only.
- Mail is IPv4 only.
- One mail domain per instance.
- The setup without a satellite is built but not run end to end.

Security findings, with their TAPPaaS issue numbers, are in [docs/security-review.md](docs/security-review.md); plans are in [ROADMAP.md](ROADMAP.md).
