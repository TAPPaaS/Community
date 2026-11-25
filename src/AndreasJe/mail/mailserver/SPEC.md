# TAPPaaS mail module: specification

Describes module version 0.5.0 as built. Planned work is in [ROADMAP.md](ROADMAP.md).

## 1. Summary

The module runs a mail server for one domain on one NixOS VM in the `dmz` zone of a TAPPaaS site.

- It runs Postfix, Dovecot 2.4, Rspamd and ClamAV, through simple-nixos-mailserver.
- All mail stays on that VM.
- It takes identity from Authentik. It adds no user store, no admin interface and no webmail of its own.
- Webmail, the filter editor and vacation replies come through the site's Nextcloud (section 6.5).
- The public ports reach the VM through the site's own WAN address, or through a satellite when the site's provider cannot carry mail.
- It is a community module. It changes nothing under `src/foundation`.

Terms used here:

| Term | Meaning |
|---|---|
| Mothership | The management VM where `module-manager` runs and `~/secrets` lives |
| Satellite | A rented public server running the TAPPaaS `satellite` module with the `mail-relay` role. It forwards the mail ports to the site through a tunnel, carries outbound port 25 and stores no mail |
| Zone | A firewalled network segment of the site |
| Pinhole | A firewall rule that lets one named VM or zone reach one service across zones |
| Client zone | A zone of the site where people use their devices |
| Outpost | Authentik's LDAP front end, a container on the mail VM |
| Environment | One stack on a site. Its mail server is `mailserver-<environment>`, with its own domain and its own group `mail-users-<environment>` |

Section 14 says where the module stands against regulated use.

## 2. Principles

1. **Single purpose.** The module stores and moves mail.
2. **No foundation changes.** Nothing under `src/foundation` is modified.
3. **Mail content stays at home.** The satellite stores no mail and holds no TLS or DKIM key.
4. **Always current.** The module follows the NixOS release TAPPaaS builds on.
5. **Declarative.** Configuration is in the module's Nix and JSON files. Section 8.4 lists every place a secret sits.
6. **Closed by default.** A port, protocol or credential exists only when a requirement names it. Each loosening is a field (section 8.2).
7. **Honest about limits.** Known weaknesses are written down for users and auditors (sections 10.5, 13, 14, 15).

## 3. Scope

| In scope | Out of scope |
|---|---|
| Send and receive for one mail domain per instance | Several domains per instance |
| IMAP and submission for ordinary mail clients | POP3 |
| ManageSieve for modules of the site (`clientModules`) | ManageSieve towards the internet |
| Authentik login with app passwords | OAuth2 sign-in in mail clients |
| SPF, DKIM, DMARC, reverse DNS, CAA, MTA-STS, TLS-RPT; DANE in a DNSSEC-signed zone | Several MX hosts, backup MX, mailbox high availability beyond the VM's own |
| The setup with a satellite and the setup without one (section 4.2) | Retention, legal hold, journaling |
| Webmail, filters and vacation replies through the site's Nextcloud | A webmail of the module's own |
| The standard console page, alert rules, managed backups | A tailored console section |
| Offboarding by `revoke-sessions.sh`, mailbox deletion by `delete-mailbox.sh` | A service other modules consume for outbound mail |

What is planned beyond this is in [ROADMAP.md](ROADMAP.md).

## 4. Architecture

```mermaid
flowchart LR
  subgraph Internet
    MTA[Other mail servers]
    CL[Mail clients]
  end
  SAT[Satellite<br/>only with a satellite]
  subgraph Site[TAPPaaS site]
    OPN[OPNsense<br/>natRules 25, 465, 587, 993]
    subgraph VM[mailserver VM, dmz]
      PF[Postfix]
      DC[Dovecot 2.4]
      RS[Rspamd, ClamAV]
      OP[Authentik LDAP outpost<br/>127.0.0.1 only]
    end
    CADDY[Caddy on the dmz gateway]
    AK[Authentik, mgmt]
    NC[Nextcloud]
  end
  MTA -->|25| SAT
  CL -->|465, 587, 993| SAT
  SAT -->|WireGuard, no source NAT| OPN
  MTA -.->|without satellite: site WAN| OPN
  CL -.->|without satellite: site WAN| OPN
  OPN -->|forward| PF
  PF -->|outbound 25, IPv4| OPN
  NC -->|pinhole: 465, 587, 993, 4190| DC
  OP -->|HTTPS| CADDY --> AK
```

### 4.1 Components

| Component | Job |
|---|---|
| Postfix | SMTP: inbound on 25, client submission on 465 and 587, outbound delivery. IPv4 only |
| Dovecot 2.4 | Mailbox storage, IMAP, final delivery, Sieve and ManageSieve, login checks for itself and Postfix |
| Rspamd | Spam scoring, SPF/DKIM/DMARC checks, DKIM signing, per-user send limits |
| Attachment blocking | Postfix refuses mail with a dangerous attachment type (executables, scripts, shortcuts). Always on |
| ClamAV | Malware scan called by Rspamd. On by default (`virusScanning`) |
| Local resolver | Knot Resolver on the VM. It resolves public names itself and validates DNSSEC. Only `*.internal` and Authentik's name go to the zone resolver |
| LDAP outpost | Authentik's LDAP front end, in a container bound to loopback |
| nginx | Serves the one MTA-STS policy file on port 8080 to the site's proxy |
| OPNsense | Forwards the mail ports to the VM (`network:nat`). Its firewall rules apply to mail traffic |
| Satellite | With a satellite only: public IPv4 and a WireGuard tunnel to OPNsense. Stores no mail and holds no TLS or DKIM key |

The VM runs no WireGuard client. The edge is the satellite or OPNsense's WAN.

### 4.2 The edge

| | Without a satellite | With a satellite |
|---|---|---|
| Use when | The site's own WAN address can carry mail: the provider allows outbound port 25 and sets reverse DNS | The site's provider blocks port 25 or cannot set reverse DNS |
| Public address | The site's WAN address | The satellite's public IPv4 |
| Inbound | OPNsense forwards TCP 25, 465, 587, 993 from its WAN to the VM through the module's `network:nat` natRules | The satellite forwards the same ports through its tunnel to OPNsense, which forwards them to the VM as without a satellite |
| Outbound port 25 | Leaves through the WAN | Policy-routed through the satellite and source-NATed to its public IPv4 |
| Reverse DNS | Set at the WAN provider | Set at the satellite's provider |
| Where the module learns the public address | `MAILSERVER_PUBLIC_IP=<public-address>` in the environment of `lib/dns-records.sh`, of `update.sh` and of `test.sh` | From the satellite's configuration: the module is listed in its `mailRelay.modules` and has `natVia=satellite` |

The module ships with `natVia` set to `satellite`: installing it opens no port to the internet, and until a satellite names it the module has no public ports. A site whose own address can carry mail sets `natVia=wan`. That setup is built but has not been run end to end.

What the module needs from a satellite:

- No source NAT inbound, so the VM sees the real client address (test F6).
- Replies return through the tunnel.
- Outbound TCP 25 from the mail VM is policy-routed through the satellite and source-NATed to its public IPv4 (test F7).
- IPv4 only.

The server's name is `mail.<mailDomain>`. It is the MX target, the HELO name, the certificate name and the reverse DNS of the public address.

### 4.3 Listeners and firewall

One listener set. There are no proxy twins.

| Interface | TCP port | Open when | Source |
|---|---|---|---|
| Zone NIC | 25, 465, 587, 993 | Always | Internet clients, through the OPNsense forwards; inside the site, the zones and modules that `ingress` names |
| Zone NIC | 22 | Always | The mothership (the management zone reaches the dmz by zone policy) |
| Zone NIC | 8080 | A real `mailDomain` and `mtaStsMode` other than `none` | The site's proxy, which publishes the MTA-STS policy file |
| Zone NIC | 4190 | A module of the site has an opening for ManageSieve (`clientModules`) | That module's address only |
| Loopback | 3389 | `authBackend` is `ldap` | Postfix and Dovecot to the outpost (LDAP) |
| Loopback | 6636, 9300 | `authBackend` is `ldap` | The outpost's LDAPS and metrics listeners |

Rules that hold:

1. Ports 110, 143 and 995 are closed everywhere. POP3 and plain IMAP are off.
2. ManageSieve never faces the internet. It runs only while a module has an opening for it.
3. SSH is key-only and reachable from the management zone only. Root login and TCP forwarding are off.
4. The VM does not forward packets. Podman turns forwarding on, so the module forces it off again.
5. The edge (satellite tunnel, OPNsense WAN) is never in Postfix `mynetworks` or in a Dovecot trusted network.
6. Postfix uses `inet_protocols = ipv4`. No AAAA record is published.
7. Clients inside the site use `mail.<mailDomain>` like outside clients. `natDomain` (section 8.1) makes the name lead to the mail VM from inside the site. `ingress` opens ports 465, 587 and 993 for the zones in `clientZones` and ports 465, 587, 993 and 4190 for the modules in `clientModules`. A client zone without an opening reaches the server through the public address.

## 5. Base and versions

| Item | Value |
|---|---|
| Base | simple-nixos-mailserver, branch `nixos-26.05`, pinned by commit and hash in `mailserver.nix` |
| NixOS channel | `nixos-26.05`, as `templates/flake.nix` in main |
| nixos-mailserver `stateVersion` | 5 |
| Dovecot | 2.4 |
| Outpost image | `ghcr.io/goauthentik/ldap`, the same version as the site's Authentik, pinned by digest. `pre-update.sh` sets it |

Settings that follow from nixos-mailserver 26.05 and Dovecot 2.4:

- The certificate for a real domain is `mailserver.x509.useACMEHost`. For the placeholder domain it is a self-signed certificate in `/var/lib/mail-tls`.
- Rspamd signs with DKIM (`mailserver.dkim.enable`).
- The LDAP login uses `ldap.attributes = { uuid = "uid"; username = "cn"; mail = "mail"; }`, `ldap.base` and `ldap.scope`. Authentik needs `uuid = "uid"`.
- Cleartext authentication is off (`auth_allow_cleartext = no`, the default).
- The webmail's login is a passwd-file passdb in 2.4 syntax (section 6.5).

`tests/s3-eval.sh` evaluates `mailserver.nix` with 13 sample settings (section 16.3). Test F12 compares the outpost version with Authentik's. The nixos-mailserver branch is re-pinned at each NixOS release.

## 6. Identity and login

### 6.1 Design

| Topic | Specification |
|---|---|
| Backend | Authentik LDAP provider and outpost. The outpost container runs on the mail VM, bound to `127.0.0.1:3389` |
| Path to Authentik | `https://identity.<site domain>` through Caddy on the dmz gateway, certificate verified. The VM's resolver sends Authentik's name to the zone resolver |
| Credential in mail clients | An Authentik app password. The bind flow's password stage accepts app passwords only, so the account password never works for mail (test D2) |
| Bind mode | Direct. Every login asks Authentik, so a disabled user stops at once |
| Search mode | Cached, refreshed every five minutes |
| Dovecot auth cache | Off by default. `loginCacheSeconds` turns it on at the cost of slower revocation (`docs/performance.md`). Failed logins are never cached |
| Who has a mailbox | Members of the instance's Authentik group, managed with `identity-manager`: `mail-users` for `mailserver`, `mail-users-<environment>` for `mailserver-<environment>`. The LDAP application is bound to that group |
| Mailbox address and login name | `<Authentik username>@<mailDomain>` of that instance. The address is never taken from the user's Authentik e-mail, so one user has a mailbox in every environment whose group they belong to. Dovecot rewrites every login name to `<local part>@<mailDomain>`: the bare username works, another domain does not exist. The mailbox directory follows Authentik's stable `uid`, so a rename keeps it |
| Service account | `<instance>-bind`, used by Postfix and Dovecot for lookups. Its secret is a non-expiring app password |
| Role addresses | `postmaster@<mailDomain>` and `abuse@<mailDomain>` exist when `postmasterTarget` is set and forward to it. Set it: DMARC and TLS-RPT reports and the certificate authority's notices go to `postmaster@<mailDomain>` |
| Bring-up only | `authBackend: local` gives two generated test accounts, `test1@` and `test2@`. It is never the default, and publishing the DNS records refuses it |

### 6.2 Provisioning

`lib/authentik-ldap.sh` runs on the mothership. It creates, idempotently and named after the instance, so each environment's mail server has its own set: the group, the bind flow and its stages, the LDAP provider and application, the group binding, a role that may search the directory, the outpost and the service account. It uses the Authentik API with the credential file `~/.authentik-credentials.txt`. It never deletes. It writes the outpost token and the bind secret to a temporary directory, and `update.sh` installs them in `/etc/secrets/` on the VM.

### 6.3 Lifecycle

| Event | What happens |
|---|---|
| Join | `identity-manager user modify <username> --add-groups mail-users --email <username>@<mailDomain>` (the group is `mail-users-<environment>` for an environment's instance). The mailbox appears at first delivery. The user creates an app password in Authentik for a mail program. Webmail needs none (section 6.5) |
| Lost device | The user or an admin revokes that one app password |
| Suspend or leave | `identity-manager` changes the user's state or group. Login and delivery stop within the search refresh. `revoke-sessions.sh <mail-address>` ends open IMAP sessions and clears the cached login |
| Deletion | After the user has left the group, `delete-mailbox.sh <mail-address>` prints the mailbox directory, and `delete-mailbox.sh <mail-address> --delete <directory>` removes it. Backups and snapshots hold the mailbox until they expire. How long a leaver's mailbox is kept is the operator's rule |

### 6.4 Limits

- An app password is a single factor. No ordinary mail client can do Authentik's multi-factor login. The password is random, per device, revocable alone and useless outside mail.
- The outpost token and the lookup account on the VM can read the whole Authentik directory: every account and group of the site, with addresses, membership and the superuser flag, not only the members of the mail group. A compromised mail VM exposes that. Passwords are not readable (TAPPaaS issue #968, [ROADMAP.md](ROADMAP.md)).
- Authentik limits the lifetime of every token by its `default_token_duration` setting, 30 minutes unless the site changes it. App passwords that last months need that setting raised for the whole site. The module's own service accounts use non-expiring tokens.

### 6.5 The webmail's own login

Nextcloud signs its users in through Authentik and never sees a password, so its Mail app creates a user's mail account by itself only with a login that opens any mailbox. Where a Nextcloud of the site has the webmail opening (`clientModules`), the module gives it one. `webmailLogin: false` turns it off. Users then add their mail account in Nextcloud by hand, with an app password, and set the Sieve server themselves.

| Topic | Specification |
|---|---|
| Form | A Dovecot master user `webmail-<module>`. The Mail app logs in as `<mailbox>*webmail-<module>` for IMAP, sending and ManageSieve |
| Reach | Any mailbox of the instance's mail group and no other: the mailbox is looked up as for any login. Sending stays bound to the mailbox's own address and to its sending limit (test N2) |
| Where it is accepted | From that module's address only, over TLS, through its pinhole. Not from the internet path, a client zone or the mothership |
| Password | 48 random characters, made by `update.sh` and handed to both sides in one run. The mail server keeps a bcrypt hash in `/var/lib/mail-webmail/master` (mode 0640, owner root, group `dovecot2`). Nextcloud keeps the password in its database, where the Mail app stores it in clear. The mothership keeps nothing |
| Keeping in step | Every update compares the address, the Mail app's settings and Nextcloud's password against the hash, and issues a new login when one of them differs |
| Accounts in Nextcloud | The Mail app's provisioning settings for `<mailDomain>`: a user whose e-mail address in Nextcloud is at that domain gets the account `<user id>@<mailDomain>` on opening Mail, with the Sieve server set. Nextcloud's user ids must be the Authentik user names; where they are not, the update does nothing there and warns. Turning the login off or on deletes and recreates the accounts the Mail app made. Mail stays on the server |
| Members' addresses | Nextcloud takes a user's e-mail address from Authentik at sign-in. A member of the mail group with no address there gets `<username>@<mailDomain>` from `update.sh`, in Authentik (through `identity-manager` for a user it manages) and in a Nextcloud that knows the user already. A member with an address elsewhere is named by the update and not changed |
| How the update acts on Nextcloud | SSH from the mothership as `tappaas`; `sudo nextcloud-occ` and `psql` on Nextcloud's database (it reads the settings row and the stored password); and the Mail app's own HTTP interface on `127.0.0.1` with an administrator token named `tappaas-mailserver`, which it creates for the call and removes at the end. On rotation it sets the new password on existing accounts with `occ mail:account:update`, so the password is briefly in a command line on the Nextcloud VM. Where Nextcloud has no Mail app, the update does nothing there |
| Trace | Every login line carries `auth=<...>`: the master user where the webmail logged in, the mailbox's own name otherwise. A refused login as the master user raises `MailWebmailLoginRefused` |
| Rotation and removal | `rotate-credentials.sh webmail-login` issues a new one and sets it on the accounts in Nextcloud. `webmailLogin: false` removes it from the mail server even when the Nextcloud VM cannot be reached. The update then only warns that Nextcloud's own mail settings stay |

What it costs: whoever controls the Nextcloud VM can read and send as every mailbox of the mail group, including those of people who never use webmail (R28). A copy of Nextcloud's database alone does not give that: the login is refused from every other address.

## 7. User-facing features

| Need | Provided by |
|---|---|
| App passwords | Authentik user settings |
| Reading and sending mail | Any IMAP client, set up from the SRV records |
| Server-side spam folder | Dovecot Sieve, fixed rule |
| Webmail, filter editor, vacation replies | Nextcloud's Mail app |

Nextcloud reaches the mail server by the mail name through a pinhole from its own VM (`clientModules`): IMAP, sending and ManageSieve. Its Mail app creates each user's account with the webmail's own login (section 6.5), so webmail, filters and vacation replies need no setup by the user.

## 8. Module contract

### 8.1 `mailserver.json`

| Field | Value |
|---|---|
| `kind`, `stack` | `vm`, `collaboration` (environment-scoped) |
| `version`, `status` | 0.5.0, Development |
| `vmname`, `vmid` | `mailserver`, 160 |
| `zone0` | `dmz` |
| `dependsOn` | `backup:vm`, `cluster:ha`, `cluster:vm`, `network:nat`, `network:proxy`, `network:rules`, `templates:nixos` |
| `integratesWith` | `logging:logs` |
| `provides` | none |
| `config."cluster:vm"` | 2 cores, 4096 MB memory, 32 G disk, `cputype: x86-64-v3`. With `virusScanning: false` 2048 MB is enough. Disk: users × quota, plus 30 %, plus 10 GB for the system |
| `config."logging:logs"` | `securityPaths`: `/var/lib/mail-webmail` and `/var/dkim`. Changes under them are recorded where the site has security monitoring |
| `config."network:nat"` | `natVia: satellite`; `natRules`: TCP 25, 465, 587, 993 to the VM. `pre-update.sh` adds `natDomain: mail.<mailDomain>` where the platform knows the field |
| `config."network:proxy"` | `proxyPort: 8080`. `pre-update.sh` sets the route `mta-sts.<mailDomain>` for the zone `internet`, and closes it (`proxyAllowedZones: ["none"]`) while there is no mail domain or `mtaStsMode` is `none` |
| `config."network:rules"` | `ingress`, written by `pre-update.sh`: ports 465, 587, 993 for each zone in `clientZones`, and ports 465, 587, 993 and 4190 for each module in `clientModules`. The update replaces the whole list each time |
| `ports` | 25, 465, 587, 993, 8080. `pre-update.sh` adds 4190 while a module has the ManageSieve opening, because an update waits for every declared port to answer |
| `egress` | TCP 25 to the internet |

The dmz zone reaches the internet by default, which covers ACME, DNS and the outpost image. Backup: `backup:vm` runs a daily PBS job. The installer does not write a retention into the module JSON. `update.sh` sets five weeks with `backup-manager modify <vmname> --retention 5w` where the module has none yet. The operator changes it with the same command.

### 8.2 Module fields

Fields are in `fields.json`, module tier. Defaults are the strict choice. Each loosening is a field, and `docs/performance.md` says what it costs. Set a field with `./set-field.sh <field> <value>`, then `module-manager update <vmname>`. `mailserver.nix` reads the fields from `mailserver.json`.

| Field | Default | Meaning |
|---|---|---|
| `mailDomain` | none | The mail domain. The server is `mail.<mailDomain>`. May be the site's own domain. Unset, the server runs as `mail.invalid.example` with a self-signed certificate. It never falls back to the site domain |
| `authBackend` | `ldap` | `ldap`, or `local` for a bring-up with two test accounts (`test1@`, `test2@`). Publishing the DNS records is refused in `local` mode |
| `postmasterTarget` | none | Mailbox that receives `postmaster@` and `abuse@`. Without it those addresses do not exist (with `authBackend: local` it defaults to `test1@`) |
| `mailQuota` | `5G` | Per-mailbox quota |
| `virusScanning` | `true` | ClamAV through Rspamd. `false` saves about 1 GB of memory and leaves attachment-type blocking and Rspamd's own checks |
| `acmeDnsProvider` | `desec` | The lego DNS provider of the DNS host that takes the certificate challenge. Set your own. Its credential goes in `/etc/secrets/acme-dns-credentials.env` on the VM, limited to the zone that takes the challenge |
| `clientZones` | the site's active client zones that the mail server's zone takes openings from | Zones whose mail programs reach ports 465, 587 and 993 directly, by the mail name. A list limits it to those zones, each of which must be in the mail zone's `pinhole-allowed-from`. `[]` closes it |
| `clientModules` | the site's `nextcloud`, where installed | Modules that reach ports 465, 587, 993 and 4190 directly, each from its own address. ManageSieve runs only while a module has such an opening. Each module's zone must be in the mail zone's `pinhole-allowed-from`; where it is not, the update names the command that allows it and opens nothing. `[]` closes it |
| `webmailLogin` | `true` | Where a Nextcloud of the site has the webmail opening, it gets a login of its own that opens any mailbox, accepted from its address only (section 6.5). `false`: users add their account in Nextcloud by hand |
| `relaySiteNotices` | `false` | Every update sets each Proxmox node's Postfix to relay the site's own alerts through the mail server (section 12). Off by default because it changes the nodes' mail setup |
| `dkimSelector` | `mail` | Selector of the DKIM key. Changing it rotates the key. The update publishes the new record, and the old one stays in DNS until you remove it |
| `mtaStsMode` | `enforce` | MTA-STS policy for mail sent to the domain: `enforce`, `testing` (senders report failures only) or `none` (no policy published) |
| `acmeChallengeAlias` | none | A name in another zone that takes the certificate challenge. `_acme-challenge.mail` is published as a CNAME to it, `acmeDnsProvider`'s credential belongs to that zone, and the VM holds no credential for the mail domain's own DNS |
| `outpostImage` | `ghcr.io/goauthentik/ldap:2026.8.5` | The outpost image. `pre-update.sh` sets it to Authentik's version, pinned by digest (test F12) |
| `dnsHost` | none | Where the mail domain's DNS is hosted, for `lib/dns-records.sh publish`. `cloudflare` is the only value `publish` writes to. Its token stays on the mothership. With another DNS host, set by hand what `lib/dns-records.sh print` shows |
| `loginCacheSeconds` | `0` | How long Dovecot remembers a successful login before asking Authentik again. `0` asks every time. A revoked app password keeps working for up to that long |
| `dmarcPolicy` | `quarantine` | The published DMARC policy: `none`, `quarantine` or `reject` |
| `smtpLimits` | `true` | Per-client limits per minute: 60 connections, 120 messages, 20 login attempts |
| `sendLimitPerHour` | `200` | Messages one logged-in user may send per hour; the rest is deferred. `0` lifts the limit |

### 8.3 Files

| File | Content |
|---|---|
| `mailserver.json`, `fields.json` | Sections 8.1 and 8.2 |
| `mailserver.nix` | Imports the TAPPaaS baseline. Mail stack, firewall, outpost container, resolver, MTA-STS file. Placeholder domain `invalid.example` when no domain is set |
| `mailserver-alerts.json` | The nine alert rules (section 10.2) |
| `install.sh` | Runs `update.sh` |
| `pre-update.sh` | Before each update: the MTA-STS proxy route, `natDomain`, the inside openings, the outpost image (section 11.2) |
| `update.sh` | Secrets, Authentik objects, DNS records, certificate order, backup retention, webmail login, node relay (section 11.1). No Nix push and no rebuild: `templates:nixos` does both |
| `test.sh` | The scripted checks (section 16) |
| `set-field.sh` | Sets one of the module's own fields in the installed config, keeping the file's owner and mode |
| `rotate-credentials.sh`, `revoke-sessions.sh`, `delete-mailbox.sh`, `audit-log.sh`, `site-relay.sh` | Operating tools (section 12) |
| `lib/authentik-ldap.sh` | The Authentik objects (section 6.2) |
| `lib/dns-records.sh` | The DNS records (section 9) |
| `lib/blocklists.sh`, `lib/preflight.sh` | Blocklist lookups; the check of a domain and address before installing |
| `lib/webmail-login.sh`, `lib/webmail-nextcloud.sh` | Section 6.5: the mothership's part, and the part it runs on the Nextcloud VM |
| `tests/s3-eval.sh`, `tests/load.py` | Evaluation of the Nix file with sample settings; a load benchmark |
| `README.md`, `INSTALL.md`, `DESIGN.md`, `COMPLIANCE.md`, `ROADMAP.md`, `AUTHORS.md`, `LICENSE` | Overview, install steps, design for reviewers, compliance settings, planned work, authors, licence |
| `docs/` | `runbooks.md`, `user-notice.md`, `security-review.md`, `trust-scores.md`, `performance.md` |

### 8.4 Secrets

| Where | File | Content | Written by |
|---|---|---|---|
| Mail VM | `/etc/secrets/mailserver-ldap.env` | Outpost host and token | `update.sh` |
| Mail VM | `/etc/secrets/mailserver-ldap-bind.pw` | Service account app password | `update.sh` |
| Mail VM | `/etc/secrets/acme-dns-credentials.env` | DNS token for the certificate challenge, limited to the zone that takes it | `update.sh`, from the mothership |
| Mail VM | `/etc/secrets/mail-test1.pw`, `mail-test2.pw` and `.hash` | Test account passwords and hashes (`authBackend: local` only; removed otherwise) | The VM |
| Mail VM | `/var/lib/mail-webmail/master` | Hashes of the webmail logins, each with the one address it is accepted from. No password | `update.sh` |
| Mail VM | `/var/lib/mail-tls/key.pem` | Key of the self-signed certificate (placeholder domain only) | The VM |
| Mail VM | `/var/dkim/`, `/var/lib/acme/` | The DKIM key and the certificate with its key | Rspamd setup, ACME |
| Mothership | `~/secrets/mailserver-dns.env` | The DNS host's API token for `lib/dns-records.sh publish` (Cloudflare: Zone:Read and DNS:Edit on the zone) | The operator |
| Mothership | `~/secrets/mailserver-acme-dns.env` | The certificate challenge credential in lego's format | The operator |
| Mothership | `~/.authentik-credentials.txt` | The platform's own Authentik API credential | The platform |
| Proxmox nodes | `/etc/postfix/sasl_passwd` | App password of the service account `site-notify` (`relaySiteNotices` only) | `site-relay.sh` |
| Nextcloud's database | The Mail app's settings row | The webmail login's password, in clear | `update.sh`, through the Mail app |

The site's own DNS credential is never copied to the mail VM.

## 9. DNS and deliverability

`lib/dns-records.sh print` lists the records, `publish` writes them to the DNS host named by `dnsHost`, and `check` compares them with public DNS. A domain has one MX, one SPF and one DMARC record: `publish` lists other ones it finds, removes them only with `--replace`, and refuses a blocklisted domain or address unless `--force` is given.

| Record | Value |
|---|---|
| A `mail` | The public address: the satellite's IPv4, or the site's WAN address. No AAAA. Never proxied |
| MX | `10 mail.<mailDomain>` |
| SPF | `v=spf1 mx -all` on the domain, and `v=spf1 a -all` on `mail` for receivers that check the HELO name |
| DKIM | Rspamd's 2048-bit public key at `<dkimSelector>._domainkey` |
| DMARC | `v=DMARC1; p=<dmarcPolicy>; rua=mailto:postmaster@<mailDomain>`. `dmarcPolicy` is `quarantine` by default |
| CAA | On `mail`, not on the domain: `issue "letsencrypt.org; validationmethods=dns-01"`. It binds the mail certificate and nothing else of a domain that also carries a site. It is not bound to the ACME account |
| Challenge alias | With `acmeChallengeAlias`: `_acme-challenge.mail` CNAME to that name |
| TLSA (DANE) | Only in a DNSSEC-signed zone: `_25._tcp.mail` `3 1 1` with the digest of the certificate's key. The key is kept across renewals (`--reuse-key`), so the record changes only when the certificate is issued anew. `update.sh` then publishes the new one |
| SRV | `_imaps._tcp`, `_submissions._tcp`, `_submission._tcp` pointing at `mail` |
| MTA-STS | `_mta-sts` TXT with the policy's id, published once the policy file is served as the server holds it at `https://mta-sts.<mailDomain>/.well-known/mta-sts.txt`: mode `mtaStsMode`, `mx: mail.<mailDomain>`, one week |
| TLS-RPT | `_smtp._tls` with a report address at `postmaster@<mailDomain>` |

Why CAA matters here: the A record points at the public address, so whoever controls it (the satellite's provider, or the site's WAN) could otherwise pass an HTTP challenge and obtain a valid certificate for `mail.<mailDomain>`. Restricting issuance to DNS-01 closes that.

The MTA-STS policy file is served from the site through Caddy, never from the satellite. The mail VM serves the one file on port 8080, and `network:proxy` publishes it as `mta-sts.<mailDomain>` with the site's certificate. `pre-update.sh` sets that name from `mailDomain`. For a mail domain outside the site's domain the name needs its own public record and certificate (`proxyTls`); that case is not verified.

The operator sets, at the provider of the public address, the reverse DNS. In a satellite setup the satellite's provider may also block outbound port 25 by a default firewall rule; the operator removes it.

A new address has no reputation. Mail to Microsoft mailboxes may be junked or refused in the first weeks. Spamhaus, Barracuda and SpamCop listings are looked up by `lib/blocklists.sh`: a listing for abuse stops `publish`, and test F14 and `update.sh` report it.

## 10. Operations

### 10.1 Baseline

| Area | Specification |
|---|---|
| Updates | TAPPaaS's nightly sweep, with snapshot, test and rollback. `update-module.sh` runs `test.sh` before and after and counts only failures the update introduced. The nixos-mailserver pin is renewed at each NixOS release |
| Satellite patching | The satellite module's own nightly sweep |
| Backups | `backup:vm`: daily PBS snapshot, encrypted by the platform's backup store. Retention five weeks. Pre-update snapshots on the node's storage are not encrypted and follow the site's `snapshotRetention` (TAPPaaS issue #969, [ROADMAP.md](ROADMAP.md)). An off-site copy is a setting of the platform's backup service, not of this module |
| Queue | `delay_warning_time = 4h`, `maximal_queue_lifetime = 2d`, `bounce_queue_lifetime = 2d` |
| Message size | nixos-mailserver's default limit |
| TLS | nixos-mailserver's defaults: TLS 1.2 or newer on 465 and 993 (test D13). Port 25 stays opportunistic for inbound |
| Outbound abuse | Rspamd rate limit per authenticated user; the sender address must match the login |
| Malware | Attachment-type blocking always on; ClamAV when `virusScanning` is true |
| Time | The baseline's time sync |

### 10.2 Alerts

`mailserver-alerts.json` holds nine rules. `logging:logs` renders them into alert rules on the site's Loki. The class decides how a rule is applied:

- **Operational** rules carry no `security` mark. They are mailed as ordinary alerts on every site.
- **Security** rules carry a `security` mark. They are applied only where the site's security monitoring is on (on by default on medium and large sites, off on a small site unless `site.json` turns it on). On a site without it these five rules do not exist. Where it is on, a hit becomes a threat finding: `info` is recorded only, `warning` is mailed on the first hit and held 24 hours, `critical` is mailed at once and held until an operator acknowledges it with `health-manager ack`.

| Rule | Alert | Class | Fires when |
|---|---|---|---|
| `login-failed` | `MailLoginFailed` | Security, warning | More than 10 failed mail logins in 10 minutes. The client address is a label of the alert |
| `login-backend-down` | `MailLoginBackendDown` | Operational | More than 3 errors reaching the LDAP outpost in 5 minutes. Nobody can log in and incoming mail is deferred |
| `webmail-refused` | `MailWebmailLoginRefused` | Security, critical | Any failed login as a `webmail-*` master user. From Nextcloud's address the two sides are out of step (update the module or run `rotate-credentials.sh webmail-login`); from any other address it is an incident |
| `outbound-refused` | `MailOutboundRefused` | Operational | More than 5 messages refused by receiving servers in an hour |
| `queue-deferred` | `MailQueueDeferred` | Operational | More than 50 deferred delivery attempts in an hour |
| `send-limit` | `MailSendLimitHit` | Security, warning | A logged-in user exceeded `sendLimitPerHour`. The log text this rule matches is not confirmed on a live hit |
| `virus-found` | `MailVirusFound` | Security, info | ClamAV found malware in a message and it was refused |
| `relay-probing` | `MailRelayProbing` | Security, info | More than 20 refused relay attempts in 10 minutes |
| `cert-renewal-failed` | `MailCertificateRenewalFailed` | Operational | The Let's Encrypt renewal failed (checked over 24 hours) |

Alert mail goes to the site's recipients through the platform's notifier, which mails from a Proxmox node. On a site whose provider blocks outbound port 25 that mail leaves only when the nodes relay through the mail server (`relaySiteNotices`, section 12). An alert about the mail server itself cannot arrive while it is down.

### 10.3 Checks by `test.sh` instead of alerts

| What | Check |
|---|---|
| Disk | F11: the mail volume is below 80 % |
| Backup age | F13: the last snapshot is younger than 26 hours |
| Certificate age | F4: more than 14 days left |
| Outpost version | F12: equal to Authentik's |
| Old deferred mail | F10: nothing deferred for more than four hours |
| Blocklists | F14: the domain and the public address are listed nowhere |

### 10.4 Logging

The VM's journal is shipped to the site's Loki by the client the platform installs because the module lists `logging:logs` in `integratesWith`; `network:rules` in `dependsOn` gives the pinhole to the receiver. The labels are host, zone, unit, severity, and container where there is one. The client drops units that handle secrets and scrubs values of keys that look like passwords, tokens or secrets. It does not scrub addresses. Mail logs therefore carry sender and recipient addresses, login names and client addresses. Retention is the site's Loki setting, 30 days by default. The site's security streams (audit records, sshd, Authentik) are kept 90 or 180 days by site size.

Where the site has security monitoring, kernel audit records of changes under `/etc/secrets`, the SSH key directories and this module's `securityPaths` (`/var/lib/mail-webmail`, `/var/dkim`) also go to Loki.

### 10.5 Known limitations

- **Home down, or the satellite tunnel down.** Mail cannot be read. Senders retry for days. There is no backup MX.
- **No encryption at rest** on the VM's disk (TAPPaaS issue #965).
- **The outpost reads the whole directory** (issue #968, section 6.4).
- **The certificate's DNS credential sits on the VM,** limited to one zone, and with `acmeChallengeAlias` to a zone kept for the challenge (issue #966).
- **Failed mail logins do not feed the firewall's bans** (issue #967). The intrusion detection inspects the WAN only. CrowdSec bans decided elsewhere do apply on the satellite tunnel, because the real client address is kept.
- **The update acts on Nextcloud over SSH** (issue #715).
- **Site domain as mail domain.** Works from outside and from inside: `network:nat` makes an inside DNS entry for `mail.<site domain>` from `natDomain`. For a name that has its own inside entry the site resolver answers address records only. That covers the mail name and, on a site with a website on the bare domain, the domain itself: its MX and SPF records are then empty inside. The VM's own resolver and the module's record check ask public DNS, so neither is affected. Do not edit the Unbound zone by hand.
- **Several mail servers on one site** need one public address each, because one address has one owner of port 25.
- **Console.** The module gets the standard page.
- **Delete.** There is no `delete.sh`; `module-manager delete mailserver` removes the VM and its config only (INSTALL.md lists what stays behind).

The plans for each limit are in [ROADMAP.md](ROADMAP.md).

## 11. What the update does

### 11.1 Order of work in `update.sh`

`install.sh` runs the same script. Every step is idempotent and skips when its inputs are missing.

1. Read the fields. The login backend is `ldap` unless the field says `local`.
2. `ldap`: ensure the Authentik objects, install the outpost token and the bind secret on the VM, restart the outpost, Dovecot and Postfix when something changed, and wait for the outpost to answer. `local`: wait for the generated test accounts.
3. First publication of the DNS records, only with `dnsHost: cloudflare`, the token file `~/secrets/mailserver-dns.env` present and no MX at the domain yet.
4. Install the certificate's DNS credential (`~/secrets/mailserver-acme-dns.env`) on the VM and order the certificate when there is none.
5. Publish again the records the server determines (DKIM key, DANE record, MTA-STS id) when they differ from DNS.
6. Report a blocklisting of the domain or the public address.
7. Set the backup retention to five weeks unless the operator set one.
8. The webmail's login (section 6.5).
9. With `relaySiteNotices: true`, set every node to relay the site's notices through the mail server (`site-relay.sh`).

### 11.2 What the update changes outside the mail VM

| Where | What |
|---|---|
| The installed config (`~/config/<vmname>.json`), by `pre-update.sh` before the update | The MTA-STS proxy route; `natDomain`; `ingress` (replaced on every update); port 4190 among the `ports` while a module has the opening; `outpostImage` at Authentik's version, pinned by digest (it asks `ghcr.io` anonymously). When `clientZones` is unset it prints, for each active client zone the mail zone takes no openings from, that its mail programs go through the public address, and the command that allows the zone: `network-manager modify <mail-zone> --set pinhole-allowed-from=<current list>,<zone>` |
| Authentik | The group, bind flow and stages, LDAP provider and application, role, outpost, service accounts and their tokens; the e-mail address of a mail group member that has none |
| Nextcloud | The Mail app's provisioning settings and accounts, an administrator token that lives for one call, the e-mail address of a user that has none (section 6.5) |
| The Proxmox nodes | With `relaySiteNotices`: `libsasl2-modules` where missing, Postfix `relayhost`, `/etc/postfix/sasl_passwd` and `sender_canonical`; the original `main.cf` is kept as `/etc/postfix/main.cf.before-site-relay` |
| DNS | The records of section 9, when the DNS host is `cloudflare` |
| The platform's backup service | The module's retention |

Outside calls made by the update, the tests and the tools: the DNS host's API, `ghcr.io`, `api.ipify.org`, a large mail provider's MX on port 25, the public resolvers 1.1.1.1 and 8.8.8.8, `publicsuffix.org` (preflight) and the blocklists' DNS.

## 12. Operating tools

All run on the mothership.

| Tool | Job |
|---|---|
| `./set-field.sh <field> <value>\|--unset [vmname]` | Sets one of the module's own fields in the installed config. Values: `true`, `false`, a number, plain text or JSON such as `'["home"]'`. Apply with `module-manager update <vmname>` |
| `./rotate-credentials.sh lookup-password\|outpost-token\|certificate-key\|webmail-login [vmname]` | Sets a new secret and lets `update.sh` install it. Logins pause while the outpost restarts. `certificate-key` orders a new certificate with a new key; the update publishes the new DANE record |
| `./revoke-sessions.sh <mail-address> [vmname]` | Ends a user's open IMAP sessions and clears the cached login |
| `./delete-mailbox.sh <mail-address> [vmname] [--delete <directory>]` | Prints a mailbox's directory; with `--delete` removes it once the address has left the mail group |
| `./audit-log.sh <username> [days] [vmname]` | Prints Authentik's events for the user and the mail server's login lines, with client addresses. `auth=<webmail-...>` marks a login by the webmail |
| `./site-relay.sh [--new-password] <node>...` | Makes the named Proxmox nodes relay the site's own alerts through the mail server: submission with login over TLS, every sender rewritten to `site-notify@<mailDomain>`. It creates the Authentik service account `site-notify` in the mail group with a non-expiring app password. Without the inside mail name the nodes relay to `<vmname>.<zone>.internal`, encrypted but without certificate verification. Setting `relaySiteNotices` back to `false` undoes nothing on the nodes |
| `lib/preflight.sh <mail-domain> <public-ipv4> [--via <ssh-host>]` | Before installing: blocklists, shared suffix, reverse DNS, outbound port 25. Changes nothing |
| `lib/dns-records.sh print\|publish\|check [vmname]` | Section 9 |

`docs/runbooks.md` has the procedures that use them.

## 13. Security: risk register

State: **built** (the control exists and a test or file shows it), **partly**, **open** (the platform or the operator must act).

| # | Risk | Control as built | Residual | State |
|---|---|---|---|---|
| R1 | The satellite's provider or the WAN's owner obtains a certificate for `mail.<domain>` and intercepts IMAP and submission | CAA on `mail` limited to Let's Encrypt and DNS-01 (section 9) | A certificate issued by Let's Encrypt to someone who controls the zone; no watch of issued certificates and no binding to the ACME account ([ROADMAP.md](ROADMAP.md)) | Partly: `lib/dns-records.sh`, test F9 |
| R2 | The satellite strips STARTTLS on port 25 and reads inbound mail | MTA-STS (`mtaStsMode`), TLS-RPT, DANE in a signed zone | Senders that honour none of them | Built: F20, F21, F9 |
| R3 | The satellite forges an internal source address to pass an address-based trust rule | OPNsense rules on the forwarded path; no trust rule keyed on address; the edge is never in `mynetworks` | Low | Built: F6 |
| R4 | The satellite reaches other ports or routes into the dmz | natRules for four ports only; OPNsense rules and zone policy; forward chain drop on the VM | Low | Built: F8, F18 |
| R5 | A compromised satellite sends mail that passes SPF | The satellite holds no DKIM key. DMARC policy `dmarcPolicy`, `quarantine` by default, `reject` as an option | SPF-aligned forgery stays possible | Built: `lib/dns-records.sh` |
| R6 | The DNS credential on a dmz VM lets an attacker rewrite DNS | A token limited to one zone; with `acmeChallengeAlias`, a zone kept for the challenge; the site's own credential never on the VM | DNS of that zone (TAPPaaS issue #966, [ROADMAP.md](ROADMAP.md)) | Partly: section 8.4 |
| R7 | The account password ends up in every mail client | The bind flow accepts app passwords only | None | Built: D2 |
| R8 | A stolen app password gives full mailbox access with one factor | Per-device passwords, revocation, the per-user sending limit, `MailLoginFailed` where security monitoring is on | Single factor remains | Open: no multi-factor for mail clients |
| R9 | Password guessing on 587 and 993 | Postfix per-client limits (`smtpLimits`); `MailLoginFailed`; long random app passwords | Failed logins do not feed the firewall's bans (TAPPaaS issue #967, [ROADMAP.md](ROADMAP.md)) | Partly: F18 |
| R10 | A disabled user keeps access through cached sessions | Direct bind; Dovecot's auth cache is off by default; `revoke-sessions.sh` ends sessions and clears the cache | Up to five minutes for the outpost's search; up to `loginCacheSeconds` more if set | Built: D5 |
| R11 | A mail VM compromise exposes all mailboxes and the DKIM and TLS keys | Minimal services, nightly patching, dmz isolation, no path into mgmt, unprivileged outpost container | High impact, by nature | Built: F18 |
| R12 | A mail VM compromise exposes the user directory through the outpost | Dmz isolation, patching, the confined outpost; `rotate-credentials.sh outpost-token` | Names, addresses and group membership of every user of the site. No passwords (TAPPaaS issue #968, [ROADMAP.md](ROADMAP.md)) | Open |
| R13 | The mail VM attacks Authentik over the path it needs | It uses the same published endpoint the internet already reaches; no pinhole into mgmt | As for any internet client | Built |
| R14 | Theft or seizure of the server | Nothing on the module's side | The disk is unencrypted (TAPPaaS issue #965, [ROADMAP.md](ROADMAP.md)) | Open |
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
| R25 | A real domain or secret is committed | Settings come from JSON; the placeholder domain is `invalid.example` | The repository scan for secrets is not scripted ([ROADMAP.md](ROADMAP.md)) | Partly |
| R26 | A flood through the public address saturates the line | OPNsense limits and Postfix limits | A determined flood wins | Built: F18 |
| R27 | Bounces to forged senders (backscatter) | Unknown recipients are refused during SMTP; an Authentik outage defers | Low | Built: D9 |
| R28 | Nextcloud is compromised: the webmail's login opens every mailbox of the mail group | Accepted from the Nextcloud VM's address only; a hash on the mail server and no copy on the mothership; every use logged with the master user's name; every refusal alerted; rotation by one command; `webmailLogin: false` | Control of the Nextcloud VM is control of the group's mail | Built: N2, `MailWebmailLoginRefused` |

## 14. Compliance

The module supplies technical controls and evidence. Policies, risk acceptance, training and supplier contracts are the operator's.

- `COMPLIANCE.md` maps the module's settings to ISO/IEC 27001 Annex A, ISO/IEC 27017, NIS2 Article 21(2) and GDPR.
- `docs/security-review.md` is the dated review with the findings and the standing against those frameworks.
- The module is not ready to carry regulated mail. What stands between it and regulated use is in `COMPLIANCE.md`, and the planned work in [ROADMAP.md](ROADMAP.md).

## 15. What users are told

In `docs/user-notice.md` and the enrolment message:

- Mail to Outlook, Hotmail and some company addresses may land in junk in the first weeks. Confirm important mail another way.
- No bounce does not prove delivery to an inbox.
- Mail clients use an app password from Authentik, one per device, never the normal password.
- Do not auto-forward to outside mailboxes. Do not send newsletters.
- If the site is offline, incoming mail is delayed, normally not lost.
- Webmail is in Nextcloud: sign in and open Mail. The account is there without a password, because Nextcloud opens the mailbox for the user who signed in.
- Administrators of the mail server and of Nextcloud can technically read stored mail. Backups are kept five weeks.
- Stored mail is not encrypted on disk. Do not use the module for sensitive mail.

## 16. Tests

### 16.1 Running them

`./test.sh [vmname]` runs every scripted check in one run, from the mothership. `module-manager test <module>` runs the same script. Exit 0: all passed. Exit 1: a check failed. Exit 2: the VM cannot be reached or a tool is missing. The ids below are the ones `test.sh` prints. A check that cannot run (no real domain, no public address, no module with the webmail opening) is skipped or not run.

A run changes the site and calls outside:

- With `authBackend: ldap` it creates three temporary Authentik users, two in the mail group and one outside it, each with a short-lived app password. It sends test mail and creates their mailboxes. It removes the users and the mailboxes at the end. It waits up to six minutes for the outpost's cached search to see them.
- With `authBackend: local` it uses the generated test accounts.
- It opens connections to the public address and to a large mail provider's MX on port 25, asks `api.ipify.org` for the address it leaves from, queries public DNS, the blocklists, Authentik's API and the site's backup storage.
- N2 runs commands on the Nextcloud VM over SSH that read the Mail app's settings, and opens one mailbox through the webmail's login.

### 16.2 Catalogue

**Function, hardening, public path**

| # | Test | Pass when |
|---|---|---|
| F1 | Services | Postfix, Dovecot, Rspamd and `redis-rspamd` are active; `clamav-daemon` too when `virusScanning` is true |
| F2 | Listeners | 25, 465, 587 and 993 listen |
| F3 | Closed ports | 110, 143 and 995 do not listen and do not answer |
| F4 | Certificate | On 993 for `mail.<mailDomain>`: issued by Let's Encrypt (for a real domain) and more than 14 days left |
| F5 | Public ports | With a real domain and a known public address: 465, 587, 993 and 25 answer on the public address (port 25 is skipped where the test machine's provider blocks outbound 25) |
| F6 | Client address | The mail VM logs the real address this machine connects from (no source NAT) |
| F7 | Visible address | Outbound mail leaves with the public address (the address a large provider's MX reports) |
| F8 | Forwarding | 110, 143, 995, 4190, 80 and 443 are closed on the public address |
| F9 | DNS | Address, MX, SPF, DKIM and reverse DNS match public DNS. An unpublished DMARC, TLS-RPT, SRV or CAA record is reported, not failed |
| F10 | Queue | No deferred message older than four hours |
| F11 | Disk | The mail volume is below 80 % |
| F12 | Outpost | `ldap` only: the outpost's version equals Authentik's |
| F13 | Backup | The last backup is younger than 26 hours |
| F14 | Blocklists | The domain and the public address are on no blocklist. A listing is reported, never failed |
| F18 | Hardening | No packet forwarding; SSH forwards no connections; every file in `/etc/secrets` is readable by root only; no bring-up passwords left (`ldap`); the outpost container runs unprivileged, read-only, without capabilities and pinned by digest (`ldap`); per-client limits are on (`smtpLimits`); the per-user sending limit is on (`sendLimitPerHour` not 0) |
| F19 | Resolver | The VM resolves the site's internal names and sees the mail domain's own SPF record |
| F20 | DANE | In a signed zone: the server finds the domain's DANE record through its own resolver, which shows the resolver validates DNSSEC |
| F21 | MTA-STS | The policy is served under the domain's name with a certificate that verifies, in the configured mode, naming `mail.<mailDomain>`. Its DNS record is part of F9 |
| F22 | Inside name | With `natDomain` set, `mail.<mailDomain>` leads to the mail VM from inside the site |

**Webmail and ManageSieve**

| # | Test | Pass when |
|---|---|---|
| N1 | ManageSieve | With no module opening: port 4190 is off. With an opening: it answers with STARTTLS and is not reachable on the public address |
| N2 | The webmail's login | For each Nextcloud with the opening: bound to that VM's address and in step with the password Nextcloud holds; from Nextcloud it opens a member's mailbox; logged in to one mailbox it cannot send as another mailbox's address; it opens no mailbox for a user outside the mail group. The mail server keeps hashes only, each bound to one address, readable by root and Dovecot alone. Where no module is to have a master login, none exists |

**Login and mail flow**

| # | Test | Pass when |
|---|---|---|
| D1 | Login with an app password | Works on 993 and 587; the bare username opens the same account |
| D2 | Login with the account password | Refused on 993 |
| D3 | Wrong password | An authentication failure (535), not a temporary error |
| D4 | User outside the mail group | Login refused; mail to the address refused |
| D5 | Remove a user from the group | Login stops at once, or after `loginCacheSeconds` when set |
| D6 | Relay attempt on 25 | Rejected |
| D7 | Submission without login | Rejected |
| D8 | Send as another user's address, or as the own name at another domain | Rejected |
| D9 | Unknown recipient | Rejected during SMTP |
| D10 | Local round trip between two test mailboxes, submitted on 465 | Delivered within a minute, DKIM-signed |
| D11 | GTUBE; a blocked attachment type; EICAR when ClamAV is on | Rejected |
| D12 | Quota | A storage quota is set on the mailbox |
| D13 | TLS floor | TLS 1.0 and 1.1 refused, TLS 1.2 accepted, on 465 and 993 |

### 16.3 Static evaluation and load

- `tests/s3-eval.sh [nixpkgs-path]` evaluates `mailserver.nix` the way the platform builds it, against stub baseline files, with 13 sample settings: defaults, placeholder with local accounts, loosened limits, local accounts with ClamAV, placeholder with LDAP, a real domain with another DNS provider, an environment instance, a postmaster target, the login cache, MTA-STS `testing` and `none`, and the webmail login on and off.
- `tests/load.py` is a benchmark: `smtp` delivers messages over parallel sessions on port 25, `imap` loops logins and fetches. Results are in `docs/trust-scores.md` and `docs/performance.md`.

### 16.4 Checked by hand

- Outside testers (internet.nl, mail-tester, Gmail, Outlook.com and others) check the published setup. What they said is in `docs/trust-scores.md`.
- The drills (restore, incident, satellite replacement, key rotation) are procedures in `docs/runbooks.md`. A run leaves a dated record there.

## 17. Sources

- TAPPaaS: module schemas, `install-module.sh`, `update-module.sh`, templates, network zones and rules, identity, `authentik-controller`, `identity-manager`, satellite, logging, backup, console, ADR-039, ADR-050, ADR-051.
- simple-nixos-mailserver, branch `nixos-26.05`.
- Dovecot 2.4 documentation: master users, quota, passwd-file.
- Authentik documentation: LDAP provider, password stage, outposts.
- Postfix `postconf(5)`.
- Nextcloud Mail app source.
- RFC 8461 (MTA-STS), RFC 8460 (TLS-RPT), RFC 7672 (DANE for SMTP), RFC 7489 (DMARC), RFC 6376 (DKIM), RFC 7208 (SPF).
- Sender requirements of Google, Yahoo and Microsoft.
