# mailserver

Mail for a domain of your own, or several, with DNS records and certificate
from the site's own DNS provider where the platform has one: Postfix, Dovecot 2.4, Rspamd and ClamAV through
[simple-nixos-mailserver](https://gitlab.com/simple-nixos-mailserver/nixos-mailserver).
Users log in with Authentik app passwords in any mail program. Where the site
has a Nextcloud, it is the webmail, with filters and vacation replies; the mail
server works without one. The public ports arrive through a satellite
(a rented public server that forwards the mail ports to the site), so the site
needs no open port 25, or on the site's own address where that can carry mail.
Installing the module opens nothing to the internet. Terms are explained at the
end of this file.

## Where to find what

| Group | File | Question it answers |
|---|---|---|
| Install and run | [INSTALL.md](INSTALL.md) | How do I install, configure, update and remove it? |
| | [docs/runbooks.md](docs/runbooks.md) | What do I do when something happens (incident, leaver, restore, rotation)? |
| | [docs/user-notice.md](docs/user-notice.md) | What do I tell the mail users? |
| Security and compliance | [DESIGN.md](DESIGN.md) | How is it built and protected, and what does an update change outside the VM? |
| | [docs/security-review.md](docs/security-review.md) | What is open, accepted or fixed, and what are the risks? |
| | [COMPLIANCE.md](COMPLIANCE.md) | What do the settings enforce, how does it map to ISO/IEC 27001, 27017, NIS2 and GDPR, and what must the operator do? |
| Reference and plans | [SPEC.md](SPEC.md) | What are its fields, files, alerts and tests? |
| | [ROADMAP.md](ROADMAP.md) | What is planned, and what waits on the platform? |
| | [docs/performance.md](docs/performance.md) | How fast is it, and what does each loosening cost? |
| | [docs/trust-scores.md](docs/trust-scores.md) | What do outside testers say? |

## Status

In development. Tested end to end on one site, with a satellite. Built: the
mail stack, logins through Authentik, the public path, DNS records with
DNSSEC, DANE and MTA-STS, webmail through the site's Nextcloud, alert rules,
and the module's own test suite. What outside testers say is in
[docs/trust-scores.md](docs/trust-scores.md).

Not ready for regulated mail yet: no encryption at rest, one-factor mail
login, the mail VM can read the whole Authentik directory, and an off-site
backup only where the site's backup service has one. A site that turns the
webmail's login on (off by default) also accepts that Nextcloud can open every
mailbox. All findings are in
[docs/security-review.md](docs/security-review.md).

Operating procedures are in [docs/runbooks.md](docs/runbooks.md). Restore,
incident and breach, satellite replacement and the other runbooks have not
been exercised; [COMPLIANCE.md](COMPLIANCE.md) lists the drills done.
[docs/user-notice.md](docs/user-notice.md) is the notice to hand to mail users.

## Mail users

Members of the Authentik group `mail-users` have the mailbox
`<their Authentik username>@<mailDomain>` and log in with an Authentik app
password, never their account password:

```bash
authentik-controller user-add-to-groups jane --group mail-users
authentik-controller app-password-issue jane --label mail-phone
```

The app password is for a mail program, and for adding the account in the
site's Nextcloud by hand. Where the site has turned the webmail's login on, a
member finds the account in Nextcloud on opening Mail, with no password
([INSTALL.md](INSTALL.md), Webmail).

The address comes from this instance's `mailDomain`, not from the user's
Authentik e-mail. With `extraDomains`, the same mailbox also has
`<username>@<each extra domain>`, and the server keeps its one name
`mail.<mailDomain>` ([INSTALL.md](INSTALL.md), More than one domain). A mail server for another environment
(`mailserver-<environment>`) has its own domain and its own group,
`mail-users-<environment>`. A new member can log in within about five minutes:
the outpost keeps a cached view of the directory and refreshes it that often.
`./revoke-sessions.sh <address>` ends a removed user's open sessions.

**Shared addresses.** With `mailAliases: true`, an Authentik group
`mail-alias-<name>` is the address `<name>@` every domain of the server. Its
members receive the mail and may send as it. Make one in Authentik's admin
interface (Directory, Groups) or with:

```bash
./mail-alias.sh add security lars erik
```

**Throwaway addresses.** `jane+shop@<mailDomain>` reaches jane and lands in a
folder `shop`, with nothing to set up. To burn it, she deletes or filters that
folder.

## Operating it

| Script | What |
|---|---|
| `set-field.sh <field> <value>` | Set one of the module's fields in the installed config, then `module-manager update mailserver` |
| `revoke-sessions.sh <address>` | End a user's open sessions |
| `delete-mailbox.sh <address>` | Delete a mailbox for good, in two steps |
| `rotate-credentials.sh lookup-password\|outpost-token\|certificate-key\|webmail-login` | Rotate one credential |
| `audit-log.sh <user> [days]` | A user's logins, with client addresses |
| `mail-alias.sh list\|add\|remove\|delete` | Shared addresses (aliases) as Authentik groups |
| `site-relay.sh <node>...` | Send the site's own notices through the mail server; the update runs it for every node when `relaySiteNotices` is on |
| `lib/dns-records.sh print\|publish\|check [--domain <domain>]` | The mail domains' DNS records |
| `lib/preflight.sh <domain> <address> [--server <name>]` | Is a domain and address fit for mail |

The procedures are in [docs/runbooks.md](docs/runbooks.md).

## Test accounts (`authBackend: local`)

With `authBackend: local` the VM generates `test1@<mailDomain>` and
`test2@<mailDomain>` on first boot. The passwords stay on the VM:

```bash
ssh tappaas@mailserver.dmz.internal sudo cat /etc/secrets/mail-test1.pw
```

## Tests

`module-manager test mailserver` runs `./test.sh`. The update runs it before
and after each update, quick: about a minute, and it creates nothing.
`module-manager test --deep mailserver` (or `./test.sh --deep`) adds the mail
flow and logins end to end with temporary Authentik users, about ten minutes.
The ids in the output (F, N, D) are the ones the documents cite.

| Command | What |
|---|---|
| `./test.sh` | Quick. F: services, ports, certificate, queue, disk, backup, outpost version, blocklists, hardening, DNS and the public path. N: ManageSieve and the webmail's login. D without test accounts: a wrong login is a 535, relay, submission without login and an unknown recipient are refused, TLS floor |
| `./test.sh --deep` | Also D with test accounts: login, relay, submission, delivery, DKIM, spam, attachment, quota, sessions, extra domains, throwaway addresses and aliases |
| `tests/s3-eval.sh` | Evaluates `mailserver.nix` the way the site builds it, with sample settings |
| `tests/platform-stub.sh` | The use of the site's ca-manager (DNS records, certificate), against stubs, offline |
| `tests/test-sh-stub.sh` | `test.sh` itself against stubs, offline: what quick and deep run, how long they wait, that a deep run leaves nothing behind, also when stopped |
| `tests/load.py` | Load benchmark ([docs/performance.md](docs/performance.md)) |
| `module-manager validate --blueprint .` | Module files |

A deep run creates three temporary Authentik users with short-lived app
passwords, an alias group, their mailboxes and test mail, and removes them at
the end, also when it fails or is stopped. The
tests and the module's tools also call outside services: `api.ipify.org`, a
large mail provider's server on port 25, the public resolvers 1.1.1.1 and
8.8.8.8, `publicsuffix.org`, blocklist lookups, the DNS host's API and
`ghcr.io`. The public-path checks run when the public address is known (a
satellite carries the module, or `MAILSERVER_PUBLIC_IP` is set).

## Terms

| Term | Meaning |
|---|---|
| Mothership | The management VM where `module-manager` runs and `~/secrets` lives |
| Satellite | A rented public server running the TAPPaaS `satellite` module with the `mail-relay` role: it forwards the mail ports to the site through a tunnel, carries outbound port 25 and stores no mail |
| Zone | A firewalled network segment of the site |
| Pinhole | A firewall rule that lets one named VM or zone reach one service across zones |
| Client zone | A zone for people's own devices (type Client) |
| Outpost | Authentik's LDAP front end, a container on the mail VM |
| Environment | One stack on a site. Its mail server is `mailserver-<environment>`, with its own domain and its own group `mail-users-<environment>` |
