# TAPPaaS mail module: specification

Describes module version 1.3.6 as built. Planned work is in [ROADMAP.md](ROADMAP.md).

## 1. Summary

The module runs a mail server for one domain, or for several on the same server name (section 9.1), on one NixOS VM in the `dmz` zone of a TAPPaaS site.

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
| Send and receive for one mail domain per instance, and for further domains on the same server name (`extraDomains`) | A server name, certificate or reverse DNS of its own per domain; a mailbox in one domain only |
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

- The certificate for a real domain is `mailserver.x509.useACMEHost`, or with `certificateSource: platform` the files ca-manager delivers to `/var/lib/mail-cert` (`mail.pem`, `mail.key`, key 0640 root:keys; a self-signed stand-in until then). For the placeholder domain it is a self-signed certificate in `/var/lib/mail-tls`.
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
| Mailbox address and login name | `<Authentik username>@<mailDomain>` of that instance. The address is never taken from the user's Authentik e-mail, so one user has a mailbox in every environment whose group they belong to. Dovecot rewrites every login name to `<local part>@<mailDomain>`: the bare username works, another domain does not exist. The mailbox directory follows Authentik's stable `uid`, so a rename keeps it. With `extraDomains`, `<Authentik username>@<extra domain>` is the same mailbox: mail to it lands there, and its owner may send as it (section 9.1) |
| Service account | `<instance>-bind`, used by Postfix and Dovecot for lookups. Its secret is a non-expiring app password |
| Role addresses | `postmaster@<mailDomain>` and `abuse@<mailDomain>`, and the same two in each extra domain, exist when `postmasterTarget` is set and forward to it. Set it: DMARC and TLS-RPT reports and the certificate authority's notices go to `postmaster@<mailDomain>` |
| Shared addresses | With `mailAliases`, an Authentik group `mail-alias-<name>` is the address `<name>@<every domain>`: its members receive the mail and may send as it (section 6.6) |
| Throwaway addresses | `<username>+<anything>@<domain>` reaches the user's mailbox, filed in a folder `<anything>`; no admin step (section 6.6) |
| Bring-up only | `authBackend: local` gives two generated test accounts, `test1@` and `test2@`. It is never the default, and publishing the DNS records refuses it |

### 6.2 Provisioning

`lib/authentik-ldap.sh` runs on the mothership. It creates, idempotently and named after the instance, so each environment's mail server has its own set: the group, the bind flow and its stages, the LDAP provider and application, the group binding, a role that may search the directory, the outpost and the service account. It uses the Authentik API with the credential file `~/.authentik-credentials.txt`. It never deletes. It writes the outpost token and the bind secret to a temporary directory, and `update.sh` installs them in `/etc/secrets/` on the VM.

### 6.3 Lifecycle

| Event | What happens |
|---|---|
| Join | `authentik-controller user-add-to-groups <username> --group mail-users` (the group is `mail-users-<environment>` for an environment's instance). The mailbox appears at first delivery. The user creates an app password in Authentik for a mail program. Webmail needs none (section 6.5) |
| Lost device | The user or an admin revokes that one app password |
| Suspend or leave | `identity-manager` changes the user's state or group. Login and delivery stop within the search refresh. `revoke-sessions.sh <mail-address>` ends open IMAP sessions and clears the cached login |
| Shared address | `./mail-alias.sh add <name> <username>...`, or a group `mail-alias-<name>` made in Authentik's admin interface (section 6.6) |
| Deletion | After the user has left the group, `delete-mailbox.sh <mail-address>` prints the mailbox directory, and `delete-mailbox.sh <mail-address> --delete <directory>` removes it. Backups and snapshots hold the mailbox until they expire. How long a leaver's mailbox is kept is the operator's rule |

### 6.4 Limits

- An app password is a single factor. No ordinary mail client can do Authentik's multi-factor login. The password is random, per device, revocable alone and useless outside mail.
- The outpost token and the lookup account on the VM can read the whole Authentik directory: every account and group of the site, with addresses, membership and the superuser flag, not only the members of the mail group. A compromised mail VM exposes that. Passwords are not readable (TAPPaaS issue #968, [ROADMAP.md](ROADMAP.md)).
- Authentik limits the lifetime of every token by its `default_token_duration` setting, 30 minutes unless the site changes it. App passwords that last months need that setting raised for the whole site. The module's own service accounts use non-expiring tokens.

### 6.5 The webmail's own login

Nextcloud signs its users in through Authentik and never sees a password, so its Mail app creates a user's mail account by itself only with a login that opens any mailbox. The module gives a Nextcloud of the site such a login only where the operator asks for it: `webmailLogin: true`, and the Nextcloud has the webmail opening (`clientModules`). Without it, users add their mail account in Nextcloud by hand, with an app password, and set the Sieve server themselves.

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

### 6.6 Shared and throwaway addresses

**Shared addresses (aliases).** `mailAliases: true` turns them on. An alias is an Authentik group, so it is made and edited where the users already are, and no module update is needed for a change: the outpost shows it to Postfix within its search refresh (about five minutes).

| Topic | Specification |
|---|---|
| Name | The group `mail-alias-<name>` is the address `<name>@`; for the instance `mailserver-<environment>` the group is `mail-<environment>-alias-<name>`. `<name>` in lower case |
| Domains | Every domain of the server: `mail-alias-security` is `security@<mailDomain>` and `security@` each of `extraDomains`. An alias for one domain only is not offered (ROADMAP.md) |
| Who receives | The group's members who are also in the mail group, each in their own mailbox. A member outside the mail group receives nothing |
| Sending as it | Its members may send with it as sender (`reject_sender_login_mismatch` takes the alias's members as its owners), signed with the domain's DKIM key. Others may not (test D17) |
| No member with a mailbox | The address does not exist: mail to it is refused during SMTP, as for any unknown address |
| Precedence | `postmaster@` and `abuse@` go to `postmasterTarget` whatever group exists. A group named like a user takes that user's mail; `mail-alias.sh` refuses to make one |
| Where it is edited | Authentik's admin interface (Directory, Groups) or `./mail-alias.sh`, which uses Authentik's API. Both make a group `identity-manager` does not manage, so its `reconcile` never changes the members. A group made with `identity-manager group add` works too, but its members are then the model's: one added in Authentik is taken out again at the next reconcile. Keep each alias in one place |
| How | A Postfix LDAP map (`/run/postfix/ldap-mail-aliases.cf`) finds the users that are members of `mail-alias-<local part>` and of the mail group; it is a virtual alias map and, on the submission ports, a sender-login map. Its bind password is added at start, as for simple-nixos-mailserver's own maps |

Unset or `false`, the system is built exactly as before (tests/s3-eval.sh compares it), and groups of that name do nothing.

**Redirects.** `mailRedirects: true` lets another module's service receive an account's mail on its own host by SMTP instead of in a mailbox (`./redirect.sh set <account> <host> <port> [--alias <name>]...`). The account is an Authentik service account in the mail group with an app password; as a member of an alias it receives the alias's mail there and may send as it on the submission port. Two lookup tables on the VM, `/var/lib/mail-redirects/redirect` (`<account>@<mailDomain>` → `<account>@<host>`) and `transport` (`<host>` → `redirect:[<host>]:<port>`), say where; they start empty, and a change takes effect with a Postfix reload, without a module update. The `redirect` transport is Postfix's SMTP client with TLS when offered and without the internet's DANE / MTA-STS policy (the host is inside the site). Postfix queues and retries as for any delivery. `./redirect.sh remove <account>` takes the redirect, the memberships and the account away. A forge's security intake (TAPPaaS `forgejo:mail-intake`) is the first user.

**Throwaway addresses.** `<username>+<anything>@<any domain of the server>` reaches the user's mailbox without an admin step, and is filed in a folder `<anything>` that appears by itself (simple-nixos-mailserver's recipient delimiter and Dovecot's detail mailbox). The user may also send as it. To burn one, the user deletes or filters that folder, or sets a filter that rejects it. `recipientDelimiter: "+-"` also takes `<username>-<anything>`, for forms that refuse a `+`; it is off by default because then every `<username>-…` address reaches the user. A self-service list of disposable aliases per user is not built: plus-addressing does the job with nothing to manage (test D16).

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
| `version`, `status` | 1.3.6, Development |
| `vmname`, `vmid` | `mailserver`, 330 |
| `zone0` | `dmz` |
| `dependsOn` | `backup:vm`, `cluster:ha`, `cluster:vm`, `network:nat`, `network:proxy`, `network:rules`, `templates:nixos` |
| `integratesWith` | `logging:logs` |
| `provides` | none |
| `config."cluster:vm"` | 2 cores, 4096 MB memory, 32 G disk, `cputype: x86-64-v3`. With `virusScanning: false` 2048 MB is enough. Disk: users × quota, plus 30 %, plus 10 GB for the system |
| `config."logging:logs"` | `securityPaths`: `/var/lib/mail-webmail` and `/var/dkim`. Changes under them are recorded where the site has security monitoring |
| `config."network:nat"` | `natVia: satellite`; `natRules`: TCP 25, 465, 587, 993 to the VM. `pre-update.sh` adds `natDomain: mail.<mailDomain>` where the platform knows the field |
| `config."network:proxy"` | `proxyPort: 8080`. `pre-update.sh` sets the route `mta-sts.<mailDomain>` for the zone `internet`, and closes it (`proxyAllowedZones: ["none"]`) while there is no mail domain or `mtaStsMode` is `none`. For each extra domain it adds a `proxyRoutes` entry `mta-sts-<domain>` for `mta-sts.<domain>` on port 8080, open to `internet`, and removes it when the domain goes; other routes stay |
| `config."network:rules"` | `ingress`, written by `pre-update.sh`: ports 465, 587, 993 for each zone in `clientZones`, and ports 465, 587, 993 and 4190 for each module in `clientModules`. The update replaces the whole list each time |
| `ports` | 25, 465, 587, 993, 8080. `pre-update.sh` adds 4190 while a module has the ManageSieve opening, because an update waits for every declared port to answer |
| `egress` | TCP 25 to the internet |

The dmz zone reaches the internet by default, which covers ACME, DNS and the outpost image. Backup: `backup:vm` runs a daily PBS job. The installer does not write a retention into the module JSON. `update.sh` sets five weeks with `backup-manager modify <vmname> --retention 5w` where the module has none yet. The operator changes it with the same command.

### 8.2 Module fields

Fields are in `fields.json`, module tier. Defaults are the strict choice. Each loosening is a field, and `docs/performance.md` says what it costs. Set a field with `./set-field.sh <field> <value>`, then `module-manager update <vmname>`. `mailserver.nix` reads the fields from `mailserver.json`.

| Field | Default | Meaning |
|---|---|---|
| `mailDomain` | none | The mail domain. The server is `mail.<mailDomain>`. May be the site's own domain. Unset, the server runs as `mail.invalid.example` with a self-signed certificate. It never falls back to the site domain |
| `extraDomains` | none | More mail domains on the same server, e.g. `["example.net"]`. Each gets its own DKIM key and records, and every member of the mail group has the same mailbox under it. `mailDomain` stays the server's name: MX, certificate, HELO and reverse DNS are `mail.<mailDomain>` (section 9.1). Unset or `[]` changes nothing. Ignored without `mailDomain` |
| `authBackend` | `ldap` | `ldap`, or `local` for a bring-up with two test accounts (`test1@`, `test2@`). Publishing the DNS records is refused in `local` mode |
| `postmasterTarget` | none | Mailbox that receives `postmaster@` and `abuse@`. Without it those addresses do not exist (with `authBackend: local` it defaults to `test1@`) |
| `mailQuota` | `5G` | Per-mailbox quota |
| `virusScanning` | `true` | ClamAV through Rspamd. `false` saves about 1 GB of memory and leaves attachment-type blocking and Rspamd's own checks |
| `acmeDnsProvider` | `desec` | With `certificateSource: vm`: the lego DNS provider of the DNS host that takes the certificate challenge. Set your own. Its credential goes in `/etc/secrets/acme-dns-credentials.env` on the VM, limited to the zone that takes the challenge. Leave it unset where the site's ca-manager can issue the certificate (section 9.2) |
| `certificateSource` | `vm`, or `platform` where the update finds it possible | `vm`: lego on the mail VM. `platform`: ca-manager issues the certificate on the mothership through the site's DNS provider and delivers it; the VM holds no DNS credential (section 9.2). Unset, `pre-update.sh` sets `platform` once where ca-manager can and neither `acmeDnsProvider` nor `~/secrets/mailserver-acme-dns.env` is set |
| `clientZones` | the site's active client zones that the mail server's zone takes openings from | Zones whose mail programs reach ports 465, 587 and 993 directly, by the mail name. A list limits it to those zones, each of which must be in the mail zone's `pinhole-allowed-from`. `[]` closes it |
| `clientModules` | the site's `nextcloud`, where installed | Modules that reach ports 465, 587, 993 and 4190 directly, each from its own address. ManageSieve runs only while a module has such an opening. Each module's zone must be in the mail zone's `pinhole-allowed-from`; where it is not, the update names the command that allows it and opens nothing. `[]` closes it |
| `webmailLogin` | `false` | `true`: where a Nextcloud of the site has the webmail opening, it gets a login of its own that opens any mailbox, accepted from its address only (section 6.5), and creates its users' mail accounts itself. `false`: users add their account in Nextcloud by hand |
| `relaySiteNotices` | `false` | Every update sets each Proxmox node's Postfix to relay the site's own alerts through the mail server (section 12). Off by default because it changes the nodes' mail setup |
| `dkimSelector` | `mail` | Selector of the DKIM key. Changing it rotates the key. The update publishes the new record, and the old one stays in DNS until you remove it |
| `mtaStsMode` | `enforce` | MTA-STS policy for mail sent to the domain: `enforce`, `testing` (senders report failures only) or `none` (no policy published) |
| `acmeChallengeAlias` | none | A name in another zone that takes the certificate challenge. `_acme-challenge.mail` is published as a CNAME to it, `acmeDnsProvider`'s credential belongs to that zone, and the VM holds no credential for the mail domain's own DNS |
| `outpostImage` | `ghcr.io/goauthentik/ldap:2026.8.5` | The outpost image. `pre-update.sh` sets it to Authentik's version, pinned by digest (test F12) |
| `dnsHost` | none | Where the mail domain's DNS is hosted, for `lib/dns-records.sh publish` with the module's own token. `cloudflare` is the only value `publish` writes to. Its token stays on the mothership. Not needed where `publish` goes through the site's ca-manager (section 9.2). With another DNS host, set by hand what `lib/dns-records.sh print` shows |
| `mailRedirects` | `false` | `true`: an account's mail can go on by SMTP to another host instead of a mailbox (`./redirect.sh`, section 6.6, Redirects) |
| `mailAliases` | `false` | `true`: Authentik groups `mail-alias-<name>` are shared addresses `<name>@<every domain>` (section 6.6). Needs `authBackend: ldap` |
| `recipientDelimiter` | `+` | What separates a throwaway suffix: `+` (`jane+shop@`), or `+-` to take `jane-shop@` as well (section 6.6) |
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
| `rotate-credentials.sh`, `revoke-sessions.sh`, `delete-mailbox.sh`, `audit-log.sh`, `site-relay.sh`, `mail-alias.sh` | Operating tools (section 12) |
| `lib/authentik-ldap.sh` | The Authentik objects (section 6.2) |
| `lib/dns-records.sh` | The DNS records (section 9) |
| `lib/blocklists.sh`, `lib/preflight.sh` | Blocklist lookups; the check of a domain and address before installing |
| `lib/platform.sh` | The calls to the mothership's ca-manager: whether it can, DNS records, the certificate (section 9.2) |
| `lib/webmail-login.sh`, `lib/webmail-nextcloud.sh` | Section 6.5: the mothership's part, and the part it runs on the Nextcloud VM |
| `tests/s3-eval.sh`, `tests/platform-stub.sh`, `tests/alias-stub.sh`, `tests/test-sh-stub.sh`, `tests/load.py` | Evaluation of the Nix file with sample settings; the use of ca-manager against stubs; `mail-alias.sh` against a stub Authentik; `test.sh` against stubs; a load benchmark |
| `README.md`, `INSTALL.md`, `DESIGN.md`, `COMPLIANCE.md`, `ROADMAP.md`, `AUTHORS.md`, `LICENSE` | Overview, install steps, design for reviewers, compliance settings, planned work, authors, licence |
| `docs/` | `runbooks.md`, `user-notice.md`, `security-review.md`, `trust-scores.md`, `performance.md` |

### 8.4 Secrets

| Where | File | Content | Written by |
|---|---|---|---|
| Mail VM | `/etc/secrets/mailserver-ldap.env` | Outpost host and token | `update.sh` |
| Mail VM | `/etc/secrets/mailserver-ldap-bind.pw` | Service account app password | `update.sh` |
| Mail VM | `/etc/secrets/acme-dns-credentials.env` | DNS token for the certificate challenge, limited to the zone that takes it. Not with `certificateSource: platform`, where `update.sh` removes it | `update.sh`, from the mothership |
| Mail VM | `/etc/secrets/mail-test1.pw`, `mail-test2.pw` and `.hash` | Test account passwords and hashes (`authBackend: local` only; removed otherwise) | The VM |
| Mail VM | `/var/lib/mail-webmail/master` | Hashes of the webmail logins, each with the one address it is accepted from. No password | `update.sh` |
| Mail VM | `/var/lib/mail-tls/key.pem` | Key of the self-signed certificate (placeholder domain only) | The VM |
| Mail VM | `/var/dkim/`, `/var/lib/acme/` or `/var/lib/mail-cert/` | The DKIM keys, one per domain (`<domain>.<dkimSelector>.key`), and the certificate with its key | Rspamd setup, ACME on the VM or ca-manager |
| Mothership | ca-manager's key dir | With `certificateSource: platform`: the certificate's key, and the site's DNS provider credentials the module uses through ca-manager | The platform |
| Mothership | `~/secrets/mailserver-dns.env` | The DNS host's API token for `lib/dns-records.sh publish` (Cloudflare: Zone:Read and DNS:Edit on the zone, and on each extra domain's zone) | The operator |
| Mothership | `~/secrets/mailserver-acme-dns.env` | The certificate challenge credential in lego's format | The operator |
| Mothership | `~/.authentik-credentials.txt` | The platform's own Authentik API credential | The platform |
| Proxmox nodes | `/etc/postfix/sasl_passwd` | App password of the service account `site-notify` (`relaySiteNotices` only) | `site-relay.sh` |
| Nextcloud's database | The Mail app's settings row | The webmail login's password, in clear | `update.sh`, through the Mail app |

The site's own DNS credential is never copied to the mail VM.

## 9. DNS and deliverability

`lib/dns-records.sh print` lists the records, `publish` writes them to the DNS host named by `dnsHost`, or through the site's ca-manager (section 9.2), and `check` compares them with public DNS. A domain has one MX, one SPF and one DMARC record: `publish` lists other ones it finds, removes them only with `--replace`, and refuses a blocklisted domain or address unless `--force` is given.

| Record | Value |
|---|---|
| A `mail` | The public address: the satellite's IPv4, or the site's WAN address. No AAAA: `check` fails on one. Through ca-manager with `natVia` `wan`, `ca-manager record converge --owner <instance>-mx mail.<mailDomain> --ipv4-only` sets it (an A, no AAAA); an owner of its own, because `network:proxy` converges the owner `<instance>` without that flag. Through a satellite, `--address <satellite address>` sets it at that address where ca-manager offers `converge-address`; with an older ca-manager it is set by hand. Never proxied |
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

The MTA-STS policy file is served from the site through Caddy, never from the satellite. The mail VM serves the one file on port 8080, and `network:proxy` publishes it as `mta-sts.<mailDomain>` with the site's certificate. `pre-update.sh` sets that name from `mailDomain`. Every update makes `mta-sts.<domain>` work for each domain of the server, inside the environment's domain or outside it, with no hand step: `pre-update.sh` sets the proxy routes and has ca-manager publish the names' public A and AAAA records at the site's address (`record converge --owner <instance>`, the owner and names `network:proxy` uses, so the two never undo each other; not `--ipv4-only`, since the proxy serves IPv6 as well). That happens before `network:proxy` runs, so under any `dnsMode` the proxy finds the names published and Caddy gets their certificates (the environment's wildcard where it covers the name, HTTP-01 otherwise). `update.sh` then waits up to three minutes for each policy to be served and publishes its `_mta-sts` record. `check` (test F9) fails for a domain whose name is not public, whose policy is not served over HTTPS with a valid certificate as the server holds it, or whose `_mta-sts` id differs. What it needs from the site: a ca-manager provider for each domain, an environment with a domain, and a `network:proxy` that routes a name of its own (TAPPaaS commit 894f2600f, 2 Dec 2026, or later); without one of them the update says which, and `check` fails.

The operator sets, at the provider of the public address, the reverse DNS. In a satellite setup the satellite's provider may also block outbound port 25 by a default firewall rule; the operator removes it.

### 9.1 More than one domain

`extraDomains` adds domains to the same server. One IPv4 address has one reverse DNS name, so every domain shares the server name `mail.<mailDomain>`: its MX points there, mail programs use that name, and the one certificate covers it. No extra certificate name is needed.

| Topic | For each extra domain |
|---|---|
| Mailboxes | Every member of the mail group has `<username>@<extra domain>`, delivered to the same mailbox as `<username>@<mailDomain>`, and may send as it. Logins are unchanged. This is the simplest model that works: one mailbox per user, no second group, no extra lookups, and a member's addresses never drift apart. A user who should have no address in a domain needs a server without that domain |
| Role addresses | `postmaster@` and `abuse@` forward to `postmasterTarget`, like the primary's |
| DKIM | A key of its own, `/var/dkim/<domain>.<dkimSelector>.key`, made by Rspamd's setup; mail from that domain is signed with it |
| Records | `@` MX `10 mail.<mailDomain>`; SPF `v=spf1 mx -all`; `<dkimSelector>._domainkey`; `_dmarc` with reports to `postmaster@<extra domain>`; `_smtp._tls` likewise; the three SRV records pointing at `mail.<mailDomain>`; `_mta-sts` once its policy is served |
| Not in its zone | The A record, the HELO SPF, CAA, the challenge alias and the TLSA record: all belong to the name `mail.<mailDomain>`, which lives in the primary's zone. Reverse DNS names `mail.<mailDomain>` |
| DANE | Looked up at the MX host's name, so the primary's TLSA record serves every domain. A sender uses it for an extra domain only when that domain's own zone is signed too |
| MTA-STS | The same policy (`mx: mail.<mailDomain>`) under `https://mta-sts.<extra domain>/`. `pre-update.sh` gives the site's proxy a route for that name (a `proxyRoutes` entry with its own `domain`). Its public record comes from ca-manager as for the primary's name, and its certificate through the proxy (section 9) |
| DNS host | `publish` finds each domain's zone with the same token, so the token needs both zones |

`lib/dns-records.sh print|publish|check` works through every domain, the primary first; `--domain <domain>` limits it to one. `update.sh` publishes and corrects each domain on its own, so a domain added later goes public at the next update, as the first one did. `lib/preflight.sh <extra domain> <address> --server mail.<mailDomain>` checks one before it is added.

Mail is IPv4 only, in and out (`inet_protocols = ipv4`, test F23): no AAAA is published, so a delivery over IPv6 would fail SPF and reverse DNS. Nothing is to be set for it.

### 9.2 The site's DNS provider and certificates (ca-manager)

On a site whose mothership's ca-manager has a DNS provider for the mail domains, the module needs no DNS or certificate credential of its own. `lib/platform.sh` asks ca-manager whether it can (`ca-manager capabilities` lists `record-put` and `acme-cert`) and whether a provider covers a domain (`ca-manager provider for`).

| Part | Through ca-manager | When |
|---|---|---|
| DNS records | `lib/dns-records.sh publish` builds one file with the records of every domain of the server (MX, TXT, SRV, CAA, TLSA; no address record) and calls `ca-manager record put --owner <instance> --file <file>`. With `natVia` `wan` it then sets the mail A record with `ca-manager record converge --owner <instance>-mx mail.<mailDomain> --ipv4-only`; exit 3 there (no provider, or no public IPv4 known) fails. Through a satellite it adds `--address <satellite address>` where ca-manager offers the capability `converge-address`; an older ca-manager cannot, and the record is then set by hand. ca-manager writes each name into the zone of the provider that holds it and keeps the owner's records exactly that set, so `--domain` still hands over every domain. Before a domain's first publication, an MX, SPF or DMARC record that contradicts ours stops it: ca-manager changes only records it made | No `~/secrets/mailserver-dns.env`, ca-manager offers `record-put`, a provider covers every domain |
| Certificate | `certificateSource: platform`. `update.sh` asks `ca-manager acme-cert issue <instance> --dns mail.<mailDomain> --reuse-key` once (the certificate's name in ca-manager is the instance), before the first publication of the records, then `ca-manager cert deliver` to `/var/lib/mail-cert` on the VM with Postfix and Dovecot reloaded. The mothership's own update runs `ca-manager cert renew`, which renews with the same key, redelivers and reloads | Set by `pre-update.sh` once, where ca-manager offers `acme-cert`, a provider covers `mail.<mailDomain>`, and neither `acmeDnsProvider` nor `~/secrets/mailserver-acme-dns.env` is set |
| DANE | The key is kept across renewals, so the TLSA record stays true. `mail-tlsa` reports nothing while the self-signed stand-in is in place, so it never reaches DNS. After `rotate-credentials.sh certificate-key` (`ca-manager cert remove`, then a new order) the update publishes the new record | |
| MTA-STS names | `network:proxy` puts the public A records of `mta-sts.<domain>` itself where the environment publishes its names (`dnsMode: per-service`) | |

With the module's own token file, or a ca-manager without these verbs, everything works as before.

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
| `login-failed` | `MailLoginFailed` | Security, warning | More than 10 failed mail logins in 10 minutes. The client address is a label of the alert. The test's own temporary users (`mailtest<n>a`, `b`, `c`) do not count |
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
- **The certificate's DNS credential sits on the VM** with `certificateSource: vm`, limited to one zone, and with `acmeChallengeAlias` to a zone kept for the challenge (issue #966). With `platform` it stays on the mothership.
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
3. With `certificateSource: platform`: the certificate from ca-manager, ordered when it holds none, delivered to the VM (section 9.2); a DNS credential left on the VM is removed.
4. First publication of the DNS records, only with `dnsHost: cloudflare` and the token file `~/secrets/mailserver-dns.env` present, or through ca-manager (section 9.2), and no MX at the domain yet. Each extra domain is looked at on its own.
5. With `certificateSource: vm`: install the certificate's DNS credential (`~/secrets/mailserver-acme-dns.env`) on the VM and order the certificate when there is none.
6. Publish again the records the server determines (DKIM key, DANE record, MTA-STS id) when they differ from DNS, per domain.
7. Report a blocklisting of a domain or the public address.
8. Set the backup retention to five weeks unless the operator set one.
9. The webmail's login (section 6.5).
10. With `relaySiteNotices: true`, set every node to relay the site's notices through the mail server (`site-relay.sh`).

### 11.2 What the update changes outside the mail VM

The update acts on Authentik, on the site's Nextcloud, on the Proxmox nodes (with
`relaySiteNotices`), on the module's installed config and at the DNS host. Each action is
listed in [DESIGN.md](DESIGN.md), "What the update changes outside the mail VM".

## 12. Operating tools

All run on the mothership.

| Tool | Job |
|---|---|
| `./set-field.sh <field> <value>\|--unset [vmname]` | Sets one of the module's own fields in the installed config. Values: `true`, `false`, a number, plain text or JSON such as `'["home"]'`. Apply with `module-manager update <vmname>` |
| `./rotate-credentials.sh lookup-password\|outpost-token\|certificate-key\|webmail-login [vmname]` | Sets a new secret and lets `update.sh` install it. Logins pause while the outpost restarts. `certificate-key` orders a new certificate with a new key (with `certificateSource: platform` through `ca-manager cert remove` and a new order); the update publishes the new DANE record |
| `./revoke-sessions.sh <mail-address> [vmname]` | Ends a user's open IMAP sessions and clears the cached login |
| `./delete-mailbox.sh <mail-address> [vmname] [--delete <directory>]` | Prints a mailbox's directory; with `--delete` removes it once the address has left the mail group |
| `./audit-log.sh <username> [days] [vmname]` | Prints Authentik's events for the user and the mail server's login lines, with client addresses. `auth=<webmail-...>` marks a login by the webmail |
| `./site-relay.sh [--new-password] <node>...` | Makes the named Proxmox nodes relay the site's own alerts through the mail server: submission with login over TLS, every sender rewritten to `site-notify@<mailDomain>`. It creates the Authentik service account `site-notify` in the mail group with a non-expiring app password. Without the inside mail name the nodes relay to `<vmname>.<zone>.internal`, encrypted but without certificate verification. Setting `relaySiteNotices` back to `false` undoes nothing on the nodes |
| `./mail-alias.sh list\|add <name> <username>...\|remove <name> <username>...\|delete <name> [--instance <vmname>]` | Shared addresses as Authentik groups (section 6.6). Warns about a member without a mailbox; refuses a name that is a user, `postmaster` or `abuse` |
| `lib/preflight.sh <mail-domain> <public-ipv4> [--via <ssh-host>] [--server <name>]` | Before installing: blocklists, shared suffix, reverse DNS, outbound port 25. `--server mail.<mailDomain>` for an extra domain. Changes nothing |
| `lib/dns-records.sh print\|publish\|check [vmname] [--domain <domain>]` | Section 9 |

`docs/runbooks.md` has the procedures that use them.

## 13. Security

The risks the module is built against (R1 to R28), with the control as built, what
remains and the state of each, are in [docs/security-review.md](docs/security-review.md),
together with the findings of the review. How the module is protected is in
[DESIGN.md](DESIGN.md).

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

`./test.sh [--deep] [vmname]` runs the scripted checks from the mothership. `module-manager test <module>` runs the same script, and the update runs it before and after. Without `--deep` (or `TAPPAAS_TEST_DEEP=1`, which `module-manager test --deep` and the deep sweep set) it is quick: the F and N checks and D3, D6, D7, D9 and D13, which need no test account; it creates nothing and waits for nothing. With it, all D checks run. Exit 0: all passed. Exit 1: a check failed. Exit 2: the VM cannot be reached or a tool is missing. The ids below are the ones `test.sh` prints. A check that cannot run (no real domain, no public address, no module with the webmail opening) is skipped or not run.

A run changes the site and calls outside:

- Deep, with `authBackend: ldap`, it creates three temporary Authentik users, two in the mail group and one outside it, each with a short-lived app password, and with `mailAliases` an alias group. It sends test mail and creates their mailboxes. It removes the users, the group and the mailboxes at the end, also after a failure, Ctrl-C or a TERM. It waits once, up to six minutes, for the outpost's cached search to see the users and the group; each test recipient's first message goes out as soon as the server knows the recipient, so the greylist time is waited out once for all inbound deliveries.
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
| F5 | Public ports | With a real domain and a known public address: 465, 587, 993 and 25 answer on the public address. Where outbound port 25 is blocked from the site, port 25 cannot be probed from there: the check then passes on a connection from outside in the mail server's log of the last day, and is skipped when there is none |
| F6 | Client address | The mail VM logs the real address this machine connects from (no source NAT) |
| F7 | Visible address | Outbound mail leaves with the public address (the address a large provider's MX reports) |
| F8 | Forwarding | 110, 143, 995, 4190, 80 and 443 are closed on the public address |
| F9 | DNS | Address, MX, SPF, DKIM and reverse DNS match public DNS, and each extra domain's MX, SPF and DKIM. The mail name has no AAAA record. Unless `mtaStsMode` is `none`, for each domain: `mta-sts.<domain>` is public, the policy is read there over HTTPS with a valid certificate and is the server's, and `_mta-sts` names its id. A DMARC, TLS-RPT, SRV or CAA record that is published but different fails; one that is missing is reported |
| F10 | Queue | No deferred message older than four hours |
| F11 | Disk | The mail volume is below 80 % |
| F12 | Outpost | `ldap` only: the outpost's version equals Authentik's |
| F13 | Backup | The last backup is younger than 26 hours |
| F14 | Blocklists | Each domain and the public address are on no blocklist. A listing is reported, never failed |
| F18 | Hardening | No packet forwarding; SSH forwards no connections, takes keys only and allows no root login; every file in `/etc/secrets` is readable by root only; no bring-up passwords left (`ldap`); the outpost container runs unprivileged, read-only, without capabilities and pinned by digest (`ldap`); per-client limits are on (`smtpLimits`); the per-user sending limit is on (`sendLimitPerHour` not 0) |
| F19 | Resolver | The VM resolves the site's internal names and sees each mail domain's own SPF record |
| F20 | DANE | In a signed zone: the server finds the domain's DANE record through its own resolver, which shows the resolver validates DNSSEC |
| F21 | MTA-STS | The policy is served under each domain's name with a certificate that verifies, in the configured mode, naming `mail.<mailDomain>`. Its name and DNS record are part of F9 |
| F22 | Inside name | With `natDomain` set, `mail.<mailDomain>` leads to the mail VM from inside the site |
| F23 | IPv4 only | Postfix speaks IPv4 only, and no IPv6 address is published for `mail.<mailDomain>` |
| F24 | Limits | Message size 20 MB, queue lifetime two days, delay warning after four hours |
| F25 | Certificate key | A renewal keeps the certificate's key, so the published DANE record stays true. With `certificateSource: platform`: ca-manager holds the certificate and delivers it to the VM, so its renewals (with the key kept) reach it |
| F26 | Publishing gate | `lib/dns-records.sh publish` refuses a server that runs with test accounts (run against a copy of the config, with no DNS credential in reach) |
| F27 | No DNS credential on the VM | With `certificateSource: platform`: `/etc/secrets/acme-dns-credentials.env` does not exist |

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
| D14 | End sessions | `revoke-sessions.sh` ends a user's open IMAP session |
| D15 | Extra domains | For each of `extraDomains`: mail to `<test user>@<domain>` lands in that user's mailbox; an unknown recipient and a user outside the mail group are refused; `postmaster@` takes mail (where set); a logged-in user may send as the own name at that domain, DKIM-signed for it, and not as another user's |

| D16 | Throwaway addresses | Mail to `<test user>+<suffix>@<mailDomain>` (and `-<suffix>` with `recipientDelimiter: "+-"`) lands in that user's mailbox; the user may send as it |
| D17 | Aliases (`mailAliases`) | A temporary group `mail-alias-<tag>` with one test user in the mail group and one outside it: mail to `<tag>@` each domain is accepted and reaches the member; the member may send as it, a user outside the group may not; a name without a group is refused |

### 16.3 Static evaluation and load

- `tests/s3-eval.sh [nixpkgs-path]` evaluates `mailserver.nix` the way the platform builds it, against stub baseline files, with 13 sample settings: defaults, placeholder with local accounts, loosened limits, local accounts with ClamAV, placeholder with LDAP, a real domain with another DNS provider, an environment instance, a postmaster target, the login cache, MTA-STS `testing` and `none`, and the webmail login on and off. For `extraDomains` it builds two domains with LDAP and with local accounts, checks that unset and `[]` build the same system and that the field is ignored without `mailDomain`, compares the domains, role addresses, the LDAP lookup, the local accounts' aliases, the MTA-STS name and IPv4-only sending with what they should be, and checks that a malformed domain is refused.
- `tests/s3-eval.sh` also builds `certificateSource: platform` (the delivered files, no ACME client on the VM, the stand-in before Postfix and Dovecot) and checks that `vm` is the default and that the field is ignored without `mailDomain`.
- `tests/s3-eval.sh` builds `mailRedirects` and checks that unset and `false` build the same system, that the redirect table comes after the alias map, the transport table, and the `redirect` transport's TLS settings.
- `tests/s3-eval.sh` builds `mailAliases` and checks that unset, `false` and `authBackend: local` build the same system as without it; it compares the alias map's lookup (group name, mail group, every domain, an environment's instance), the virtual alias maps and the sender-login maps on 587 and 465. It checks the recipient delimiter `+` in Postfix and Dovecot, that `+` set explicitly builds the same system, `+-`, and that another value is refused.
- `tests/alias-stub.sh` runs `mail-alias.sh` against a stub Authentik: the group names, one group per alias, members with and without a mailbox, list, remove, delete, and the names it refuses.
- `tests/platform-stub.sh` runs `lib/dns-records.sh`, `pre-update.sh` and `lib/platform.sh` against a stub ca-manager, offline: `record put` with one file for every domain and no address record, the mail A record by `record converge --owner <instance>-mx --ipv4-only` with `natVia` `wan`, through a satellite with `--address` where ca-manager offers `converge-address` and by hand where it does not; the policy names converged in `pre-update.sh` with the proxy's owner and names, and not where a provider is missing, `mtaStsMode` is `none`, the environment has no domain or `network:proxy` cannot route a name of its own; `check` failing and passing on MTA-STS; the old path with the module's token file, with an older ca-manager and without a provider for every domain; `certificateSource` chosen only where it is safe; the certificate issued once with its key kept and delivered with the reloads.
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
