# mailserver

Mail for a domain of your own: Postfix, Dovecot 2.4, Rspamd and ClamAV through
[simple-nixos-mailserver](https://gitlab.com/simple-nixos-mailserver/nixos-mailserver).
Users log in with Authentik app passwords in any mail program. Where the site
has a Nextcloud, it is the webmail, with filters and vacation replies; the mail
server works without one. The public ports arrive through a satellite
(a rented public server that forwards the mail ports to the site), so the site
needs no open port 25, or on the site's own address where that can carry mail.
Installing the module opens nothing to the internet. Terms are explained at the
end of this file.

## Documentation

| File | What |
|---|---|
| [DESIGN.md](DESIGN.md) | Architecture and security: parts, paths, DNS, exposure, what the update changes outside the VM, controls, limits |
| [COMPLIANCE.md](COMPLIANCE.md) | Settings and considerations for ISO/IEC 27001, 27017, NIS2 and GDPR |
| [INSTALL.md](INSTALL.md) | Prerequisites, install, domain, certificate, DNS records, satellite, webmail, site notices, backups, updating, removal |
| [SPEC.md](SPEC.md) | The specification: what the module is and does, its fields, alerts and tests |
| [ROADMAP.md](ROADMAP.md) | What is planned, and what waits on the platform |
| [docs/runbooks.md](docs/runbooks.md) | Incident, user leaving, mailbox deletion, restore, satellite, rotation, blocklist, certificate |
| [docs/user-notice.md](docs/user-notice.md) | The notice to hand to mail users |
| [docs/security-review.md](docs/security-review.md) | Dated review: findings and risk register |
| [docs/performance.md](docs/performance.md) | Load figures and what each loosening costs |
| [docs/trust-scores.md](docs/trust-scores.md) | What outside testers say |

## Status

In development. Tested end to end on one site, with a satellite. Built: the
mail stack, logins through Authentik, the public path, DNS records with
DNSSEC, DANE and MTA-STS, webmail through the site's Nextcloud, alert rules,
and the module's own test suite. What outside testers say is in
[docs/trust-scores.md](docs/trust-scores.md).

Not ready for regulated mail yet. The open findings are in
[docs/security-review.md](docs/security-review.md): no encryption at rest,
one-factor mail login, the mail VM can read the whole Authentik directory, an
off-site backup only where the site's backup service has one, and the
webmail's login, which opens every mailbox (it can be switched off).

Operating procedures are in [docs/runbooks.md](docs/runbooks.md). Restore,
incident and breach, satellite replacement and the other runbooks have not
been exercised; [COMPLIANCE.md](COMPLIANCE.md) lists the drills done.
[docs/user-notice.md](docs/user-notice.md) is the notice to hand to mail users.

## Limits and plans

| Limit | Issue |
|---|---|
| Encryption at rest, directory exposure, certificate credential on the VM, bans from failed logins, pre-update snapshots | TAPPaaS issues #965, #968, #966, #967, #969 |
| The update sets up Nextcloud's Mail app over SSH | TAPPaaS issue #715 |
| Setup without a satellite built, not run end to end | |

All planned work is in [ROADMAP.md](ROADMAP.md); [DESIGN.md](DESIGN.md) has the limits table.

## Mail users

Members of the Authentik group `mail-users` have the mailbox
`<their Authentik username>@<mailDomain>` and log in with an Authentik app
password, never their account password:

```bash
identity-manager user modify jane --add-groups mail-users --email jane@<mailDomain>
authentik-controller app-password-issue jane --label mail-phone
```

The app password is for a mail program. Webmail in the site's Nextcloud needs
none: a member whose e-mail address is at the mail domain finds the account
there on opening Mail ([INSTALL.md](INSTALL.md), Webmail).

The address comes from this instance's `mailDomain`, not from the user's
Authentik e-mail. A mail server for another environment
(`mailserver-<environment>`) has its own domain and its own group,
`mail-users-<environment>`. A new member can log in within about five minutes:
the outpost keeps a cached view of the directory and refreshes it that often.
`./revoke-sessions.sh <address>` ends a removed user's open sessions.

## Operating it

| Script | What |
|---|---|
| `set-field.sh <field> <value>` | Set one of the module's fields in the installed config, then `module-manager update mailserver` |
| `revoke-sessions.sh <address>` | End a user's open sessions |
| `delete-mailbox.sh <address>` | Delete a mailbox for good, in two steps |
| `rotate-credentials.sh lookup-password\|outpost-token\|certificate-key\|webmail-login` | Rotate one credential |
| `audit-log.sh <user> [days]` | A user's logins, with client addresses |
| `site-relay.sh <node>...` | Send the site's own notices through the mail server; the update runs it for every node when `relaySiteNotices` is on |
| `lib/dns-records.sh print\|publish\|check` | The mail domain's DNS records |
| `lib/preflight.sh <domain> <address>` | Is a domain and address fit for mail |

The procedures are in [docs/runbooks.md](docs/runbooks.md).

## Test accounts (`authBackend: local`)

With `authBackend: local` the VM generates `test1@<mailDomain>` and
`test2@<mailDomain>` on first boot. The passwords stay on the VM:

```bash
ssh tappaas@mailserver.dmz.internal sudo cat /etc/secrets/mail-test1.pw
```

## Tests

`module-manager test mailserver` runs `./test.sh`. The update runs it before
and after each update. The ids in the output (F, N, D) are the ones the
documents cite.

| Command | What |
|---|---|
| `./test.sh` | F: services, ports, certificate, queue, disk, backup, outpost version, blocklists, hardening, DNS and the public path. N: ManageSieve and the webmail's login. D: login, relay, submission, delivery, DKIM, spam, attachment, quota and TLS checks |
| `tests/s3-eval.sh` | Evaluates `mailserver.nix` the way the site builds it, with sample settings |
| `tests/load.py` | Load benchmark ([docs/performance.md](docs/performance.md)) |
| `module-manager validate --blueprint .` | Module files |

A run of `test.sh` creates three temporary Authentik users with short-lived
app passwords, their mailboxes and test mail, and removes them at the end. The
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
