# Installing mailserver

Terms (mothership, satellite, zone, pinhole, outpost, environment) are explained in the [README](README.md#terms).

## Before you start

What you need, and what you do by hand:

| Need | Notes |
|---|---|
| Authentik, the platform's identity module | Installed on the site. Its API credential `~/.authentik-credentials.txt` on the mothership is the platform's own; the update uses it |
| A domain you control, and its DNS host | Check the domain and address first (next section) |
| A public address that may carry mail | The site's own, or a satellite with the `mail-relay` role. Reverse DNS of the address is set at the address's provider, to `mail.<mailDomain>` |
| `~/secrets/mailserver-dns.env` | Optional. `CF_DNS_API_TOKEN=...` for publishing the records at Cloudflare, the only DNS host `lib/dns-records.sh publish` supports |
| `~/secrets/mailserver-acme-dns.env` | The credential for the certificate challenge, in [lego](https://go-acme.github.io/lego/dns/)'s format for your DNS host |
| DNSSEC at the DNS host, and the DS record at the registrar | Only if you want DANE. The module publishes the DANE record in a signed zone |
| Zone permission | The mail server's zone must take pinholes from the client zones and from Nextcloud's zone. The update says which command allows one, and opens nothing until it is allowed |
| Users | Members of the Authentik group `mail-users`. Their e-mail address in Authentik is at the mail domain; the update fills in an empty one |
| Nextcloud, optional | For the webmail: the Mail app installed, and user ids that are the Authentik user names |

Mail only works from a domain and an address that other mail servers accept.
Check both before you buy or rent anything you cannot change:

```bash
lib/preflight.sh <mail-domain> <public-ipv4> [--via root@<satellite-address>]
```

It changes nothing and ends with one of three answers: ready, fixable (it says
how), or pick another domain or address. `--via` tests outbound port 25 from
the satellite instead of from this site. What it looks for:

- **A domain you registered yourself.** A name under a suffix shared with
  other customers shares their reputation; when the suffix is blocklisted, so
  is your name. The mail domain may be the site's own domain.
- **An address that is not blocklisted.** A new server's address may carry an
  earlier tenant's reputation. Check it the day you get it.
- **Reverse DNS you can set**, to `mail.<mail-domain>`, at the address's provider.
- **Outbound port 25.** Many providers block it on new accounts and open it on
  request; a home connection usually blocks it for good, and mail then leaves
  through a satellite.

Installing does not need any of this: the server can be built and tested
inside the site first. Publishing its DNS records is the step that makes it
public. It happens once the DNS host's token is on the mothership, and it
refuses a blocklisted domain or address.

## Setting the module's fields

The module's own fields (`fields.json`) are not set with `module-manager modify`.
Set one with `set-field.sh` in the module's directory, which writes it into the
installed config and keeps the file's owner and mode, then apply it:

```bash
./set-field.sh <field> <value>        # true, false, a number, text, or JSON such as '["home"]'
./set-field.sh <field> --unset        # back to the default
module-manager update mailserver
```

The other examples below use this.

## Install

```bash
module-manager add mailserver
```

`--node` and `--memory` place and size the VM. 2048 MB is enough without
ClamAV; with it, use 4096.

## Public ports: through a satellite or direct

The module declares its mail ports (25, 465, 587, 993) and outbound SMTP, and
ships with `natVia` set to `satellite`: installing it opens nothing to the
internet. It is installed and testable inside the site until you choose how it
is reached.

- **Through a satellite**, where the site's connection cannot carry mail: add
  the TAPPaaS `satellite` module with the role `mail-relay`, naming this module
  (TAPPaaS satellite INSTALL.md, "Mail through the satellite"). Its tunnel then
  carries the ports and outbound port 25. The order does not matter: without a
  satellite that names it, the module has no public ports.
- **Direct**, on a site whose own address can carry mail: open the ports there.

  ```bash
  module-manager modify mailserver --set natVia=wan
  ```

  This setup is built but has not been run end to end. The public address is
  not stored anywhere, so set it in the environment of `module-manager update`,
  `lib/dns-records.sh` and `./test.sh`: `MAILSERVER_PUBLIC_IP=<public-address>`.

## The mail domain: certificate and DNS records

**On a site whose mothership manages DNS (ca-manager).** Where `ca-manager
provider list` shows a DNS provider for the mail domain (and for each of
`extraDomains`), and that ca-manager offers `record-put` and `acme-cert`
(`ca-manager capabilities --json`), nothing more is needed than the domain:

```bash
./set-field.sh mailDomain example.org
./set-field.sh postmasterTarget admin@example.org
module-manager update mailserver
```

The update then gets the certificate from ca-manager (`certificateSource`
becomes `platform`; the mail VM holds no DNS credential), hands the records
of every domain to ca-manager, and keeps the DKIM, DANE and MTA-STS records
in step. The mail A record (an A, never an AAAA) comes from ca-manager when
the module is reached through the site's WAN (`natVia` `wan`); through a
satellite set `mail A <satellite address>` yourself. Leave `acmeDnsProvider`,
`dnsHost` and the two files below unset: any of them keeps the module's own
way. Reverse DNS (step 4) stays yours.

Otherwise:

1. Set the fields:

   | Field | Value |
   |---|---|
   | `mailDomain` | The domain, e.g. `example.org`; the server is `mail.example.org` |
   | `postmasterTarget` | The mailbox that receives `postmaster@` and `abuse@`, DMARC and TLS-RPT reports and the certificate authority's notices. Set it: without it those addresses do not exist |
   | `acmeDnsProvider` | The lego name of the DNS host that takes the certificate challenge; default `desec`, so set it to your own |
   | `dnsHost` | `cloudflare`, the only host `lib/dns-records.sh publish` supports. With another DNS host, set by hand what `lib/dns-records.sh print` shows |
   | `acmeChallengeAlias` | Optional, see below |

   ```bash
   ./set-field.sh mailDomain example.org
   ./set-field.sh postmasterTarget admin@example.org
   ./set-field.sh acmeDnsProvider cloudflare
   ./set-field.sh dnsHost cloudflare
   ```

2. Put the credentials on the mothership, mode 0600:

   - `~/secrets/mailserver-acme-dns.env`: lego's variables for `acmeDnsProvider`.
     This one is copied to the mail VM.
   - `~/secrets/mailserver-dns.env`: `CF_DNS_API_TOKEN=...` for `dnsHost`
     `cloudflare`: a token for that zone with Zone:Read and DNS:Edit. It stays
     on the mothership.

3. Apply:

   ```bash
   module-manager update mailserver
   ```

   The server takes the domain and makes its DKIM key. With `dnsHost`
   `cloudflare` and its token in place, the same update publishes the records
   of a domain that has no MX yet (A, MX, SPF, DKIM, DMARC, TLS-RPT, SRV, CAA),
   orders the certificate and adds the records that depend on it. Leave the
   token out to build and test the server before it goes public; publish
   later with `lib/dns-records.sh publish mailserver`, or by another update.

   In a DNSSEC-signed zone `publish` also writes the DANE record (TLSA) of the
   server's key, so other mail servers can verify they reach yours. Signing
   the zone and the DS record at the registrar are your steps. The key is kept
   across certificate renewals. A record that no longer matches the key makes
   servers that verify DANE hold their mail back, so after a rebuild of the VM
   `module-manager update` publishes the new one; with a DNS host `publish`
   does not know, set it by hand from `lib/dns-records.sh print`. Check F9 of
   `test.sh` fails when the two differ.

   Publishing refuses a blocklisted domain or address, and stops at records
   that contradict its own (another MX, a second SPF or DMARC): an update
   never removes those. Run `lib/dns-records.sh publish mailserver --replace`
   yourself to remove them, when the domain's mail is to move here. The checks
   for certificate and DNS records fail until the last step.

4. Set the reverse DNS of the public address to `mail.<mailDomain>` at the
   address's provider, then compare with public DNS:

   ```bash
   lib/dns-records.sh check mailserver
   ```

**MTA-STS.** With a mail domain set, the module publishes its policy through
the site's proxy as `https://mta-sts.<mailDomain>/.well-known/mta-sts.txt`, and
`publish` adds the `_mta-sts` record once the file can be read there. Mail
servers that honour it deliver only over verified TLS. Under the site's own
domain or outside it, nothing more is needed: the update has ca-manager publish
`mta-sts.<domain>` for every mail domain and the proxy route it, and
`lib/dns-records.sh check` fails until the policy is readable over HTTPS with a
valid certificate and the `_mta-sts` id matches. It needs a ca-manager provider
for each domain. `mtaStsMode` set to `testing` makes senders report instead of refuse;
`none` publishes nothing.

**More than one domain.** `extraDomains` adds domains to the same server. Every
member of the mail group then has `<username>@<each domain>`, all one mailbox,
and may send as each. The server keeps one name, `mail.<mailDomain>`: the extra
domains' MX points there, mail programs use it, and the reverse DNS and the
certificate stay as they are.

```bash
lib/preflight.sh example.net <public-ipv4> --server mail.<mailDomain>
./set-field.sh extraDomains '["example.net"]'
module-manager update mailserver
```

The update makes a DKIM key for each domain and, with `dnsHost` `cloudflare`,
publishes its records in its own zone; the token in
`~/secrets/mailserver-dns.env` must reach that zone too. MTA-STS works for each
domain as for the primary: the update publishes `mta-sts.<domain>` through
ca-manager and gives the proxy the route. `lib/dns-records.sh print
mailserver` lists every domain's records, `--domain <domain>` one of them.
Removing a domain from the list stops mail to it; its records stay at the DNS
host until you remove them.

**Keeping the DNS credential off the mail VM.** Most DNS hosts only issue
credentials that can change the whole zone. With `acmeChallengeAlias` set to a
name in another zone kept for this purpose (e.g.
`_acme-challenge.mail.challenge.example.net`), the challenge is delegated to
that name by CNAME: `acmeDnsProvider` and its credential are that other zone's,
and the mail VM holds nothing that can change the mail domain's records.

**Inside the site.** The update sets `natDomain`, so `mail.<mailDomain>` leads
to the mail VM from inside the site. Mail programs in the site's client zones
use the same settings inside and outside. `clientZones` limits that to the
zones you name, or closes it with `[]`. A client zone the mail server's zone
takes no openings from goes through the public address; the update names such
zones and prints the command that allows one:

```bash
network-manager modify <mail-zone> --set pinhole-allowed-from=<current list>,<zone>
module-manager update mailserver
```

## Shared and throwaway addresses

**Shared addresses (aliases)** such as `security@` or `info@` are Authentik
groups. Turn them on once:

```bash
./set-field.sh mailAliases true
module-manager update mailserver
```

Then each alias is one command, or a group made in Authentik's admin interface
(Directory, Groups) named `mail-alias-<name>`:

```bash
./mail-alias.sh add security lars erik      # security@ every domain of the server, to lars and erik
./mail-alias.sh list
./mail-alias.sh remove security erik
./mail-alias.sh delete security             # the address stops existing
```

- The alias exists at every domain of the server (`security@tappaas.org` and
  `security@tappaas.biz`).
- Members receive the mail in their own mailbox and may send as the alias: add
  it as an identity in the mail program. A member must also be in `mail-users`.
- A change reaches the mail server within about five minutes (the outpost's
  refresh). No update is needed.
- Keep an alias in one place: Authentik or `mail-alias.sh`. Not
  `identity-manager group add`: its reconcile would take out members added in
  Authentik.
- `postmaster@` and `abuse@` are not aliases: they go to `postmasterTarget`.

**Throwaway addresses** need nothing: `jane+shop@<mailDomain>` reaches jane,
filed in a folder `shop`, and she may send as it. For sites whose forms refuse a
`+`, `./set-field.sh recipientDelimiter '+-'` makes `jane-shop@` work too (then
every `jane-…@` address reaches jane).

## Webmail: Nextcloud

Where the site has a `nextcloud` module, the update opens a pinhole from that
VM alone to the mail server: IMAP (993), sending (465, 587) and ManageSieve
(4190) for filters and vacation replies. ManageSieve runs only then and never
faces the internet. `clientModules` names other modules, or closes it with `[]`.

The mail server's zone must accept pinholes from Nextcloud's zone. Where it
does not, the update opens nothing and prints the command shown above.

With the opening alone, each user adds the mail account in Nextcloud's Mail app
by hand: the address, an app password, `mail.<mailDomain>` for IMAP (993,
SSL/TLS) and SMTP (465, SSL/TLS), and under the account's settings the Sieve
server: `mail.<mailDomain>`, port 4190, STARTTLS, the same login.

### Accounts without a password: the webmail's login

To have every member's mail account ready in Nextcloud, with filters and the
autoresponder working and no password to enter, turn the webmail's login on:

```bash
./set-field.sh webmailLogin true
module-manager update mailserver
```

It needs the Mail app installed in Nextcloud, and Nextcloud's user ids must be
the Authentik user names, which is how the Nextcloud module sets up a new site.
Where they are not, the update says so and leaves the accounts to the users.

It is off by default, because of what it is. Nextcloud signs its users in
through Authentik and holds no password of theirs, so it can open their
mailboxes only with a login of its own that opens any mailbox of the mail
group. The mail server accepts that login from the Nextcloud VM's address only
and keeps a hash of its password; Nextcloud's database keeps the password (the
Mail app stores it there in clear); the mothership keeps nothing. Whoever
controls the Nextcloud VM can then read and send as every mailbox
([COMPLIANCE.md](COMPLIANCE.md)).

What the update does on Nextcloud. It connects from the mothership over SSH as
`tappaas` and uses `sudo`, `nextcloud-occ` and a database read for the Mail
app's settings and stored password. It creates a temporary administrator token
named `tappaas-mailserver` for the call to the Mail app's own interface on
127.0.0.1 and removes it at the end. It then sets the Mail app's provisioning
for the mail domain, and gives each mail account the login. When it rotates
the password it sets the new one on existing accounts with
`occ mail:account:update`, so the password is briefly in a command line on the
Nextcloud VM.

Nextcloud recognises a member of the mail group by an e-mail address at the
mail domain:

- No e-mail address in Authentik: the update sets `<username>@<mailDomain>`,
  there and in a Nextcloud that knows the user.
- An address somewhere else: the member gets no account by itself. The update
  names these members; change the address in Authentik, or let them add the
  account by hand.
- A member added after the last update: give the address when adding the user,
  and the account is there at the first sign-in:
  `identity-manager user modify <name> --add-groups mail-users --email <name>@<mailDomain>`.
  Otherwise the next update fills it in.

Turning the login off again (`./set-field.sh webmailLogin false`, then the
update) removes it from both sides and deletes the accounts the Mail app made;
the mail stays on the server. If Nextcloud cannot be reached then, the update
removes the login from the mail server and warns that Nextcloud's own mail
settings stay.

## The site's own notices through the mail server

The Proxmox nodes mail the site's alerts and failure notices themselves. Where
the provider blocks outbound port 25 those never leave the node (the health
check `mail-queue` warns about it). Once the mail server sends and receives,
make the nodes relay through it:

```bash
./set-field.sh relaySiteNotices true
module-manager update mailserver
```

Every update then runs `site-relay.sh` for all nodes of the site (the script
also takes node names by hand). It creates the service account `site-notify`
in the mail group with a non-expiring app password. On each node it installs
the package `libsasl2-modules` where missing (Postfix needs it to log in), and
sets Postfix to send through the mail server with that login, over TLS, as
`site-notify@<mailDomain>`: `relayhost`, `/etc/postfix/sasl_passwd` (root only)
and `sender_canonical`. The original `main.cf` is kept as
`/etc/postfix/main.cf.before-site-relay`. Where the mail name works from inside
the site (`natDomain`), the nodes relay to that name and verify its
certificate; otherwise they relay to `<vmname>.<zone>.internal` with TLS but
without certificate verification. Test it:

```bash
echo test | /home/tappaas/TAPPaaS/src/foundation/tappaas-cicd/scripts/site-notify.sh --subject "Test notice" --what "test notice"
```

It must answer "sent to ... through <node>". Notices about the mail server
itself cannot arrive this way while it is down.

Setting `relaySiteNotices` back to `false` undoes nothing. To undo: on each
node restore `/etc/postfix/main.cf.before-site-relay`, remove
`/etc/postfix/sasl_passwd*` and `sender_canonical`, reload Postfix, and delete
the service account `site-notify` in Authentik.

## Backup retention

Daily backups kept five weeks. The update sets this where the module has no
retention yet; change it with
`backup-manager modify mailserver --retention <spec>`, and the module keeps
your value.

## Check

```bash
module-manager test mailserver
```

This runs `./test.sh`: checks F (function, hardening, public path), N
(ManageSieve and the webmail's login) and D (login and mail flow). The ids are
printed with each result. It creates and removes temporary Authentik users and
mailboxes (see the [README](README.md#tests)).

## What an update changes outside the mail VM

An update changes the Authentik objects for mail login, Nextcloud's Mail app
settings, the nodes' mail relay when `relaySiteNotices` is on, and the
module's own installed config (your own `ingress` entries for it are replaced).
The full list is in [DESIGN.md](DESIGN.md), "What the update changes outside the mail VM".

## Updating from an earlier version

A site that ran an earlier version gets on its next update, with no further
step:

- Openings from the site's client zones (465, 587, 993) and from its Nextcloud
  (465, 587, 993, 4190), where the mail server's zone takes pinholes from them.
- The first publication of DNS records, if the domain has no MX yet and the
  Cloudflare token file exists.

1.1.0 adds `extraDomains`. Left unset, the server builds exactly as before.

1.2.0 uses the site's ca-manager for DNS records and the certificate where it
can. A site with `~/secrets/mailserver-dns.env`, `acmeDnsProvider` or
`~/secrets/mailserver-acme-dns.env` keeps working as before; so does any site
whose ca-manager does not offer these verbs.

1.3.0 adds shared addresses (`mailAliases`) and `recipientDelimiter`. Both
off or at their default, the server builds exactly as before. Two things change
for every site: where ca-manager has a provider for a mail domain, the update
publishes `mta-sts.<domain>` through it (a record made by hand is left alone);
and `lib/dns-records.sh check` (test F9) now fails while a domain's MTA-STS
policy is not readable over HTTPS or its `_mta-sts` id differs.

To stay as before, set `clientZones` and `clientModules` to `[]` first.

## Before you delete the module

```bash
module-manager delete mailserver
```

removes the VM and its config only. Left behind, to be removed by hand:

- The Authentik objects: group, bind flow and stages, LDAP provider,
  application, role, outpost, the service accounts `<instance>-bind` and
  `site-notify` with their tokens.
- The DNS records at the DNS host.
- Nextcloud's Mail app settings and the accounts made from them.
- The nodes' Postfix relay, if `relaySiteNotices` was on: the site's alert
  mail then goes to a server that is gone. Undo it first (see above).
- The MTA-STS proxy route, and the `mta-sts-<domain>` routes of the extra
  domains.
- `~/secrets/mailserver-*.env` on the mothership.
- With ca-manager: the records owned by the instance (`ca-manager record put
  --owner <instance>` with an empty list), the mail A record (owner
  `<instance>-mx`) and the certificate (`ca-manager cert remove <instance>`).

Export or delete the mail first: backups keep it for their retention
([docs/runbooks.md](docs/runbooks.md), mailbox deletion).
