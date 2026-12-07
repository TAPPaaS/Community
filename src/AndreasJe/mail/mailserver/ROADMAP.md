# Roadmap

This file holds everything planned for the `mailserver` module. Nothing in it is built. [SPEC.md](SPEC.md) describes the module as it is. Issue numbers are those of the TAPPaaS repository's tracker.

## 1. After platform changes (planned as version 1.1)

Each item waits for a change in the TAPPaaS platform. The table says what the platform must deliver and what then closes. The sections below it say what changes in the module.

| Item | Issue | The platform must deliver | Closes |
|---|---|---|---|
| Encryption at rest | #965, ADR-051 | Guest disks encrypted by the platform, unlocked without an operator at boot | Risk R14; review finding 2; the standing in `COMPLIANCE.md` |
| Certificates without a DNS credential on the VM | #966 | A service that issues a named certificate by DNS-01 off the VM and delivers certificate and key, renewed before expiry | Risk R6; review finding 4 |
| Bans from failed mail logins | #967 | A way for a module to supply its own log sources and CrowdSec collections, as it supplies alert rules | Risks R9 and R26 in part; the limit in `DESIGN.md` and `COMPLIANCE.md` |
| A directory endpoint limited to the mail group | #968 | The LDAP outpost run beside Authentik and offered to the module's zone over LDAPS, with a search scoped to one group | Risk R12; review finding 1 |
| Retention of pre-update snapshots | #969 | A per-module value and a maximum age for pre-update snapshots | Risk R15 (snapshots); review finding 15 |
| A `mailbox` service between modules | #715 | Service contracts between modules | The update no longer acts on Nextcloud over SSH |
| MX and TXT answers inside a site for a published bare domain | Follow-up to #964 | The site resolver answers MX and TXT for a name that has its own inside entry | The limit on the site domain as mail domain (SPEC.md, section 10.5) |

### Encryption at rest (#965)

- The module opts in through the `cluster:vm` setting the platform defines.
- `test.sh` gains a check that the disk is encrypted.
- Mail intake is measured again (`docs/performance.md`).
- `COMPLIANCE.md`, `docs/user-notice.md` and the restore runbook (where the key is in a restore) are updated.
- Verified by a node reboot and an HA move that bring mail back unattended.

### Certificates without a DNS credential on the VM (#966)

- `mailserver.nix` drops `security.acme`, the order unit condition and the credential file. `mailserver.x509` reads the delivered files, and `mail-tlsa` reads the delivered certificate.
- The fields `acmeDnsProvider` and `acmeChallengeAlias` go. `update.sh` stops installing the DNS credential. `rotate-credentials.sh certificate-key` calls the platform's service.
- The runbooks on certificates and the "Before you start" steps of `INSTALL.md` follow.
- DANE needs the key to stay across renewals, or a hook that runs before a key change so the new TLSA record is published first. CAA stays DNS-01 only.

### Bans from failed mail logins (#967)

- The module ships the Postfix and Dovecot collections and the Loki selectors for its log lines.
- A test shows that a burst of failed logins gets the address banned.
- Risks R9 and R26 in `SPEC.md` and the rows in `DESIGN.md` and `COMPLIANCE.md` change.

### A directory endpoint limited to the mail group (#968)

- `mailserver.nix` removes the outpost container and its placeholder unit. `ldap.uris` points at the platform's endpoint over LDAPS. A pinhole from the dmz to the endpoint goes into `mailserver.json`.
- `outpostImage`, the image pinning in `pre-update.sh`, test F12, the container lines of F18, the outpost part of `lib/authentik-ldap.sh` and `rotate-credentials.sh outpost-token` go.
- The resolver no longer needs Authentik's name.
- Verified: from the VM, the lookup account lists only members of the mail group, and no Authentik token is on the VM.

### Retention of pre-update snapshots (#969)

- The module sets its own value (one snapshot) and a maximum age.
- The runbook table on retention, review finding 15 and `COMPLIANCE.md` follow. Until then a site that wants fewer snapshots lowers `snapshotRetention` in `site.json`.

### A `mailbox` service between modules (#715)

- The mail module provides the service. The Nextcloud module consumes it and sets up the Mail app itself.
- `lib/webmail-login.sh` and `lib/webmail-nextcloud.sh` go, and with them the SSH, `occ`, `psql` and administrator-token path described in SPEC.md, section 6.5.
- Risk R28 and the first-visit behaviour stay the same for users.

### MX and TXT answers inside a site (follow-up to #964)

- On a site whose bare domain is a published name, the module could use the site resolver for the mail domain's own records and drop the exception in the VM's resolver.
- DANE keeps the local validating resolver in any case.

### Asks to the platform that block nothing

- A notification-relay setting for the nodes, in place of `site-relay.sh` editing the nodes' Postfix. It would be declarative and survive a node rebuild.
- Machine accounts for LDAP applications. `authentik-controller service-account-ensure` accepts only forward-auth gate applications, so `site-relay.sh` and the lookup account create their service accounts through the API.
- Baseline SSH for every VM: no forwarding, sources limited to the management zone.
- Alert-rule names checked for length at validation. `tappaas-alert-rules.py validate` accepts a rule whose uid `apply` then refuses as longer than 40 characters.
- Module fields settable through `module-manager modify --set`. Today it refuses a module's own fields, so `set-field.sh` exists.
- A way to declare the dependency on the identity service.

## 2. Ideas for the module, not scheduled

| Idea | Notes |
|---|---|
| Webmail sign-in with each user's own Authentik token | Removes the webmail's login (SPEC.md, section 6.5) and risk R28. Needs a Mail app and a Dovecot that both support it |
| Device certificates for mail programs | See below |
| An alias for one domain only | `mail-alias-<name>` is the address at every domain of the server. A group naming its domain (for example an attribute on the group) would let `info@` of two domains go to different people |
| A small webmail module for sites without Nextcloud | A separate module (a classic webmail) named in `clientModules`: it gets the same pinhole, ManageSieve included. Users sign in with their own app password, so it needs no login that opens every mailbox |
| Filters and vacation replies for mail programs | An option that opens ManageSieve to the client zones, for mail programs that can edit Sieve scripts. Today only a module of the site reaches it |
| Certificate-transparency watch | Keep a ledger of the serials the module's own ACME account was issued, and compare them with the public log for `mail.<mailDomain>`. Raises an alert on a certificate that is not in the ledger |
| CAA bound to the ACME account | Add the account URI to the CAA record, so that only the module's account can obtain a certificate (SPEC.md, section 9) |
| An optional outbound relay | Send through a relay account at a provider where the site cannot send directly |
| A second MX or second edge | A backup MX at a second public address |
| Mail over IPv6 | The module is IPv4 only: no AAAA record is published and Postfix speaks IPv4. IPv6 needs an AAAA record, reverse DNS for the IPv6 address, and SPF and DANE that cover it |
| The setup without a satellite run end to end | Needs a site with its own mail-capable address |
| `delete.sh` | Removes the Authentik objects, Nextcloud's Mail app settings and accounts, the nodes' relay and the MTA-STS route, and prints the DNS records to remove |
| An undo for the nodes' relay | `site-relay.sh --remove`, restoring `main.cf.before-site-relay`; `relaySiteNotices: false` then undoes what it did |
| A fast and a deep split of `test.sh` | A read-only fast run that is safe at any time, and a deep run that creates temporary users and mail |
| A delivery test for alert mail | A test notice sent through the notifier that must reach an outside mailbox |
| A scripted static scan of the repository for secrets | Closes the "partly" in risk R25 |
| A components file with decisions on vulnerability findings | `<module>-components.json`, which the platform's nightly scan reads |
| Sizes that follow the site size | Memory and disk chosen from the site's size instead of fixed |
| Secrets files per instance under the platform's convention | In place of the fixed `~/secrets/mailserver-*.env` names |
| An icon | For the console and the catalogue |

### Device certificates for mail programs

An option, off by default, that lowers risk R8. Mail programs must present a device certificate as well as the app password, so a stolen password alone is useless.

Design points:

- A small certificate authority on the mail VM, its key readable by root only.
- A field, with the values `off` and `required`. With `required`, Dovecot and Postfix submission ask for a certificate from that authority. Port 25 is unchanged.
- A self-service page, published through `network:proxy` with Authentik's sign-in in front. It issues a certificate for the signed-in user and a named device, and hands out a ready-made profile (Apple) or a certificate file (Thunderbird, Android).
- The certificate's name carries the mailbox address, and the login must match it.
- A tool that revokes one device, and a list of issued certificates. The leaver procedure revokes them with the app passwords.
- Tests: a login without a certificate is refused, a login with another user's certificate is refused, and a revoked certificate is refused.

To find out first: which mail programs handle a required client certificate well (Apple Mail, Thunderbird, Outlook, common Android clients), and how the page learns the signed-in user from the proxy.

## 3. Open points

| Point | What is unverified |
|---|---|
| MTA-STS for every mail domain | Automatic since 1.3.0 (pre-update.sh publishes the names through ca-manager; check fails on any gap), tested against stubs. Not yet run on a live server |
| The mail A record through a satellite | Built against `record converge --address`, which ca-manager does not have yet (capability `converge-address`); until it does, that record is set by hand |
| Aliases (`mailAliases`) and throwaway addresses | Built and evaluated (tests/s3-eval.sh, tests/alias-stub.sh); delivery and sending as an alias or a `+` address not yet run on a live server (tests D16, D17) |
| The drills | The restore drill, the incident exercise and the satellite replacement are procedures in `docs/runbooks.md` that have not been run yet |
| The setup without a satellite | Built, not run end to end |
| DNS and certificate through ca-manager | Built against the interface agreed for ca-manager (`capabilities --json`, `record put`, `record converge --ipv4-only`, `acme-cert issue`), tested against stubs (tests/platform-stub.sh). Not yet run with a released ca-manager; the capability names may still change |
| More than one domain (`extraDomains`) | Built and evaluated (tests/s3-eval.sh); delivery, sending and the extra domain's MTA-STS route not yet run on a live server (test D15, F21) |
| The `MailSendLimitHit` log text | The text Rspamd writes when a user hits the limit is to be confirmed on a live hit |
