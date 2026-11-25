# Installing mailserver

## Before you start

Mail only works from a domain and an address that other mail servers accept.
Check both before you buy or rent anything you cannot change:

```bash
lib/preflight.sh <mail-domain> <public-ipv4> [--via root@<satellite-address>]
```

It changes nothing and ends with one of three answers: ready, fixable (it says
how), or pick another domain or address. What it looks for:

- **A domain you registered yourself.** A name under a suffix shared with
  other customers shares their reputation; when the suffix is blocklisted, so
  is your name.
  The mail domain may be the site's own domain. Clients on the site's own
  network can use `mail.<domain>` once the site runs the release with
  TAPPaaS issue #964: the module then sets `natDomain`, and mail programs in
  the site's client zones reach the server directly, with the same settings
  as outside. `clientZones` limits that to the zones you name, or closes it.
- **An address that is not blocklisted.** A new server's address may carry an
  earlier tenant's reputation. Check it the day you get it: most providers give
  a new one while the server is new.
- **Reverse DNS you can set**, to `mail.<mail-domain>`, at the address's provider.
- **Outbound port 25.** Many providers block it on new accounts and open it on
  request; a home connection usually blocks it for good, and mail then leaves
  through a `mail-relay` satellite.

Installing does not need any of this: the server can be built and tested at
home first. Publishing its DNS records is the step that makes it public: it
happens once the DNS host's token is on the mothership, and it refuses a
blocklisted domain or address.

## Install

```bash
module-manager add mailserver
```

`--node` and `--memory` place and size the VM. 2048 MB is enough without
ClamAV; with it, use 4096.

## Public ports: direct or through a satellite

The module declares its mail ports (25, 465, 587, 993) and outbound SMTP. Where
they are opened is the site's choice:

- **Direct**, on a site whose own address can do mail: nothing to do, the ports
  are forwarded on the WAN.
- **Through a `mail-relay` satellite**, on a home connection: mark the module
  *before* it is installed or updated, so its ports never open on the home line,

  ```bash
  module-manager modify mailserver --set natVia=satellite
  ```

  then add the satellite naming it (TAPPaaS satellite INSTALL.md, "Mail through
  the satellite"). Until a satellite carries it the module is held: installed
  and testable at home, with no public ports.

## The mail domain: certificate and DNS records

1. Set the fields in `/home/tappaas/config/mailserver.json`:

   | Field | Value |
   |---|---|
   | `mailDomain` | The domain, e.g. `example.org`; the server is `mail.example.org` |
   | `acmeDnsProvider` | The [lego](https://go-acme.github.io/lego/dns/) name of the DNS host that takes the certificate challenge |
   | `dnsHost` | `cloudflare`, for publishing the records. With any other DNS host, set by hand what `lib/dns-records.sh print` shows |
   | `acmeChallengeAlias` | Optional, see below |

2. Put the credentials on the mothership, mode 0600:

   - `~/secrets/mailserver-acme-dns.env`: lego's variables for `acmeDnsProvider`.
     This one is copied to the mail VM.
   - `~/secrets/mailserver-dns.env`: `CF_DNS_API_TOKEN=...` for `dnsHost`
     `cloudflare` (a token for that zone, DNS edit). It stays on the mothership.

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
   server's key, so other mail servers can verify they reach yours. The key is
   kept across certificate renewals. A record that no longer matches the key
   makes servers that verify DANE (Microsoft 365 among them) hold their mail
   back, so after a rebuild of the VM `module-manager update` publishes the
   new one; with a DNS host `publish` does not know, set it by hand from
   `lib/dns-records.sh print`. Test F9 fails when the two differ.

   Publishing refuses a blocklisted domain or address, and stops at records
   that contradict its own (another MX, a second SPF or DMARC): an update
   never removes those. Run `lib/dns-records.sh publish mailserver --replace`
   yourself to remove them, when the domain's mail is to move here. The checks for certificate and DNS records fail until the last step.

4. Set the reverse DNS of the public address to `mail.<mailDomain>` at the
   address's provider, then compare with public DNS:

   ```bash
   lib/dns-records.sh check mailserver
   ```

**MTA-STS.** With a mail domain set, the module publishes its policy through
the site's proxy as `https://mta-sts.<mailDomain>/.well-known/mta-sts.txt`, and
`publish` adds the `_mta-sts` record once the file can be read there. Mail
servers that honour it (Gmail, Microsoft 365) then deliver only over verified
TLS. Under the site's own domain nothing more is needed. A mail domain outside
the site's domain needs a public record for `mta-sts.<mailDomain>` pointing at
the site, and a certificate for it (`proxyTls`, see network:proxy); this case
has not been verified. `mtaStsMode` set to `testing` makes senders report
instead of refuse; `none` publishes nothing.

**Keeping the DNS credential off the mail VM.** Most DNS hosts only issue
credentials that can change the whole zone. With `acmeChallengeAlias` set to a
name in another zone kept for this purpose (e.g.
`_acme-challenge.mail.challenge.example.net`), the challenge is delegated to
that name by CNAME: `acmeDnsProvider` and its credential are that other zone's,
and the mail VM holds nothing that can change the mail domain's records.

## Webmail: Nextcloud

Where the site has a `nextcloud` module, the update opens a pinhole from that
VM alone to the mail server: IMAP (993), sending (465, 587) and ManageSieve
(4190) for filters and vacation replies. ManageSieve runs only then and never
faces the internet. `clientModules` names other modules, or closes it with an
empty list.

The mail server's zone must accept pinholes from Nextcloud's zone. Where it
does not, the update opens nothing and prints the command that allows it:

```bash
network-manager modify <mail-zone> --set pinhole-allowed-from=<current list>,<nextcloud-zone>
module-manager update mailserver
```

The same update sets up Nextcloud's Mail app. A member of the mail group finds
the mail account ready on opening Mail, with filters and the autoresponder
working and no password to enter.

Nextcloud recognises a member by an e-mail address at the mail domain:

- A member with no e-mail address in Authentik gets the mailbox's own,
  `<username>@<mailDomain>`, from the update.
- A member whose address in Authentik is somewhere else gets no account by
  itself. The update names these members; change the address in Authentik, or
  let them add the account by hand.
- A member added after the last update gets the account at the first sign-in
  after the next one. To have it at once, give the address when adding the
  user: `identity-manager user modify <name> --add-groups mail-users --email <name>@<mailDomain>`.

Nextcloud's user ids must be the Authentik user names, which is how the
Nextcloud module sets up a new site. Where they are not, the update says so
and leaves the accounts to the users.

For this, Nextcloud gets a login of its own on the mail server that opens any
mailbox of the mail group. The mail server accepts it from the Nextcloud VM's
address only and keeps a hash of its password; Nextcloud keeps the password;
the mothership keeps nothing. Whoever controls the Nextcloud VM can therefore
read and send as every mailbox ([COMPLIANCE.md](COMPLIANCE.md)). To run
without that login:

```bash
jq '.webmailLogin = false' /home/tappaas/config/mailserver.json > /tmp/m.json \
  && mv /tmp/m.json /home/tappaas/config/mailserver.json
module-manager update mailserver
```

Each user then adds the account in the Mail app by hand: the address, an app
password, `mail.<mailDomain>` for IMAP (993, SSL/TLS) and SMTP (465, SSL/TLS),
and under the account's settings the Sieve server: `mail.<mailDomain>`, port
4190, STARTTLS, the same login.

## The site's own notices through the mail server

The Proxmox nodes mail the site's alerts and failure notices themselves. Where
the provider blocks outbound port 25 those never leave the node (the health
check `mail-queue` warns about it). Once the mail server sends and receives,
make the nodes relay through it:

```bash
jq '.relaySiteNotices = true' /home/tappaas/config/mailserver.json > /tmp/m.json \
  && mv /tmp/m.json /home/tappaas/config/mailserver.json
module-manager update mailserver
```

Every update then runs `site-relay.sh` for all nodes of the site (the script
also takes node names by hand). It creates the service account `site-notify` in the mail group and sets each
node's Postfix to send through the mail server with that login, over TLS, as
`site-notify@<mailDomain>`. Where the mail name works from inside the site
(`natDomain`), the nodes relay to that name and verify its certificate. Test it:

```bash
echo test | /home/tappaas/TAPPaaS/src/foundation/tappaas-cicd/scripts/site-notify.sh --subject "Test notice" --what "test notice"
```

It must answer "sent to ... through <node>". Notices about the mail server
itself cannot arrive this way while it is down.

## Backup retention

Daily backups kept five weeks (7 daily, 4 weekly). The install sets this
where the module has no retention yet; change it with
`backup-manager modify mailserver --retention <spec>`, and the module keeps
your value.

## Module fields

Module fields are not accepted as `--<field>` options. Set them in
`/home/tappaas/config/mailserver.json` after the install, then apply:

```bash
jq '.virusScanning = true' /home/tappaas/config/mailserver.json > /tmp/m.json \
  && mv /tmp/m.json /home/tappaas/config/mailserver.json
module-manager update mailserver
```

## Check

```bash
module-manager test mailserver
```

## Remove

```bash
module-manager delete mailserver
```
