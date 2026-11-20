# mailserver

Mail for a separate mail domain: Postfix, Dovecot 2.4 and Rspamd through
[simple-nixos-mailserver](https://gitlab.com/simple-nixos-mailserver/nixos-mailserver),
ClamAV optional. Users log in with Authentik app passwords. The public ports
reach the VM through a small edge VPS and a WireGuard tunnel, so the site needs
no open port 25 at home.

The design, risks, compliance mapping and test plan are in [SPEC.md](SPEC.md).

## Status

Build-out phase **B1**: the mail stack runs at home with two generated local
test accounts and the placeholder domain `mail.invalid.example`. Not reachable
from the internet. Phases B2 (Authentik login) to B6 (pilot users) follow
SPEC section 16.

## Module

| | |
|---|---|
| Zone | `dmz` |
| Depends on | `cluster:vm`, `cluster:ha`, `templates:nixos`, `backup:vm`, `network:rules` |
| Integrates with | `logging:logs` |
| Ports | 25, 465, 587, 993 (no 110, 143, 995, 4190) |
| Backups | Daily, kept five weeks |

Module fields are described in [fields.json](fields.json). Unset, `mailDomain`
leaves the server on the placeholder domain; it never falls back to the site
domain.

## Test accounts (B1)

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
