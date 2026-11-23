# mailserver

Mail for a domain of your own: Postfix, Dovecot 2.4, Rspamd and ClamAV through
[simple-nixos-mailserver](https://gitlab.com/simple-nixos-mailserver/nixos-mailserver).
Users log in with Authentik app passwords. The public ports arrive on the site's
own address, or through a `mail-relay` satellite where the home line cannot
carry mail, so the site needs no open port 25 at home.

The design, risks, compliance mapping and test plan are in [SPEC.md](SPEC.md).

## Status

In development; a pilot runs on a registered domain through a `mail-relay`
satellite. Built and tested: the mail stack, logins through Authentik, the
public path, DNS records with DNSSEC, DANE and MTA-STS, alert rules, and the
module's own test suite. What outside testers say is in
[docs/trust-scores.md](docs/trust-scores.md).

Not ready for regulated mail yet: the open findings are in
[docs/security-review.md](docs/security-review.md) (no encryption at rest, no
off-site backup, one-factor mail login, the mail VM can read the whole
directory). Operating procedures are in [docs/runbooks.md](docs/runbooks.md);
some have been drilled once, restore and incident have not.
[docs/user-notice.md](docs/user-notice.md) is the notice
to hand to mail users.

## Mail users

Members of the Authentik group `mail-users` have the mailbox
`<their Authentik username>@<mailDomain>` and log in with an Authentik app
password, never their account password:

```bash
identity-manager user modify jane --add-groups mail-users
authentik-controller app-password-issue jane --label mail-phone
```

The address comes from this instance's `mailDomain`, not from the user's
Authentik e-mail. A mail server in another environment (`mailserver-<environment>`)
has its own domain and its own group, `mail-users-<environment>`. A new member
can log in within about five minutes (the outpost's search cache).
`./revoke-sessions.sh <address>` ends a removed user's open sessions.

## Operating it

| Script | What |
|---|---|
| `revoke-sessions.sh <address>` | End a user's open sessions |
| `delete-mailbox.sh <address>` | Delete a mailbox for good, in two steps |
| `rotate-credentials.sh lookup-password\|outpost-token\|certificate-key` | Rotate one credential |
| `audit-log.sh <user> [days]` | A user's logins, with client addresses |
| `site-relay.sh <node>...` | Send the site's own notices through the mail server |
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

| Command | What |
|---|---|
| `./test.sh` | Services, ports, certificate, queue, disk; relay, submission, delivery, DKIM, spam, attachment and quota checks with the test accounts |
| `tests/s3-eval.sh` | Evaluates `mailserver.nix` the way the site builds it, with sample fields |
| `module-manager validate --blueprint .` | Module files |
