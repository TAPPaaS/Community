# Mailserver runbooks

For the site operator. Each runbook stands alone.

**Conventions**

- Run commands on the mothership (the management VM). Commands that run on the mail VM are written `ssh tappaas@mailserver.dmz.internal '<command>'`. For another instance or zone, use `<vmname>.<zone>.internal`.
- Module scripts live in `/home/tappaas/Community/src/AndreasJe/mail/mailserver/`. Commands written `lib/...`, `./revoke-sessions.sh` or `./delete-mailbox.sh` run from there.
- `mailserver` is the default instance name. For `mailserver-<env>`, use that name in every command and the group `mail-users-<env>`.
- A mailbox address is `<user>@<mailDomain>`, where `<user>` is the Authentik username.
- "Drilled: no" means nobody has run the steps end to end. Write down what you find.
- Steps done in a provider's or DNS host's own panel say so: no tool of the module can do them.
- There is no encryption at rest (`security-review.md`, finding 2): a stolen disk or backup gives up every mailbox and key. An off-site copy of the backups exists only if the site's TAPPaaS backup service has an off-site peer; the module does not set one up.

## 1. Security incident and personal-data breach
- **Drilled:** no
- **When to use this:** an alert you cannot explain (login failures, refused mail, relay probing, virus found), a stolen app password, mail sent by someone who should not have, signs that a stranger reached the mail VM, the mothership, Authentik or the satellite, or a lost disk, backup or satellite.
- **Alerts:** alert mail reaches the operator through the mail server itself once `relaySiteNotices` is on (`INSTALL.md`), so alerts about the mail server do not arrive while it is down. Watch the other channels meanwhile.
- **What this does not cover:** cleanup of other modules, and legal advice. Involve your data-protection contact early.

### Deadlines
The clock starts when you become aware, not when the incident began.

| Duty | When | To whom |
|---|---|---|
| NIS2 early warning (significant incident) | Within 24 hours | National CSIRT or competent authority |
| NIS2 incident notification | Within 72 hours | Same |
| NIS2 final report | Within one month of the notification | Same |
| GDPR Article 33, personal-data breach | Within 72 hours, unless unlikely to risk people's rights | Data-protection supervisory authority |
| GDPR Article 34, high risk to people | Without undue delay | The people affected |

Decide with your policy owner whether it is a significant incident or a personal-data breach, and record the decision either way. Mail is personal data: a stolen mailbox, disk or backup is a breach by default.

### First hour
1. Write down when you became aware, who found it and what you saw. Keep this note for the whole incident.
2. Tell the service owner and your data-protection contact. They decide on notification.
3. Take evidence (below) before containment.

### Evidence
4. Take a snapshot and a backup now. The last daily backup may be many hours old.
   ```bash
   module-manager snapshot-vm mailserver
   backup-manager backup mailserver
   ```
   Verify: `module-manager snapshot-vm mailserver --list` shows a new snapshot; `backup-manager restore list mailserver` shows a new restore point. Both hold every mailbox: handle them as personal data, and see runbook 3 for how long they live.
5. Save the journal to a file on the mothership. Logs are also shipped to the logging module, whose retention applies.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl --no-pager --since "-2 days"' > ~/incident-<date>-journal.txt
   ```
   Verify: the file is not empty. Add `-u postfix`, `-u dovecot`, `-u rspamd` or `-u podman-authentik-ldap` for one service.
6. Record the user's app passwords and ages, and who logged in from where.
   ```bash
   authentik-controller app-password-list <user> --json
   ./audit-log.sh <user> [days]
   ```
   Verify: JSON, then Authentik's events for the user (logins, failures, app passwords made and revoked) and the mail server's login lines with client addresses (used once on the pilot). 

### Containment
Start with the smallest step that stops the harm.

7. **One account is misused.** Do runbook 2 for that user. If the account password may be known too:
   ```bash
   identity-manager user reset-password <user> --link
   ```
   Verify: it prints a one-time link for the user.
8. **Outbound spam or a flood.** Find the sender.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u postfix --since "-1 hour" --no-pager'
   ```
   Verify: you can name the account or client address. Then do step 7.
9. **The mail VM may be compromised.** Stop it. Mail service ends; senders retry for days, so most incoming mail is delayed, not lost. `--no-update` is required: without it the nightly update starts the VM again to patch it.
   ```bash
   module-manager suspend mailserver --no-update
   ```
   Verify: nothing answers on the mail ports. `module-manager resume mailserver` brings it back. Do not delete the VM: its disk is evidence.
10. **The outpost token or lookup password may be known.** Rotate them (runbook 6, sections C and D). After a full compromise of the VM, rotate everything in runbook 6.
11. **Nextcloud may be compromised, or the alert `MailWebmailLoginRefused` fired from an address that is not Nextcloud's.** Its login opens every mailbox of the mail group. Take it away first, then look:
    ```bash
    jq '.webmailLogin = false' /home/tappaas/config/mailserver.json > /tmp/m.json && mv /tmp/m.json /home/tappaas/config/mailserver.json
    module-manager update mailserver
    ```
    Verify: the update's tests pass with "N2 no master login on the mail server". Which mailboxes the login opened, and when: `ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u dovecot --since "-7 days" --no-pager | grep "auth=<webmail-"'`. Every mailbox on that list counts as read. Bring the login back with `webmailLogin` removed from the config and another update, once Nextcloud is clean; that issues a new one.
12. **The satellite may be compromised.** Rebuild it (runbook 5). **Authentik or the mothership may be compromised:** a site-wide incident; treat every credential in runbook 6 as known.

### Who must be told
12. Within 24 hours, if it may be a significant incident: NIS2 early warning. Say whether you suspect malicious action and whether it may have cross-border effect.
13. Within 72 hours: NIS2 incident notification (severity, impact, indicators, first assessment). In the same 72 hours, if personal data is involved and risk to people is not unlikely: GDPR Article 33 notification.
14. If the risk to people is high (mailboxes read by a stranger, a stolen unencrypted disk): tell those affected without undue delay (Article 34), in plain words: what happened, what data, what you did, what they should do, whom to contact.
15. Within one month of the notification: NIS2 final report (description, root cause, mitigation, cross-border impact).
16. Tell suppliers (VPS provider, DNS host) if they must act. Keep a breach record even when you do not notify: facts, effects, actions, and why you did not notify.

Forms and contact points differ by country. Find your authority's channel before you need it and write it into your copy of this runbook.

**After:** rotate credentials (runbook 6); if the VM was compromised, restore from a backup taken before it (runbook 4); run `module-manager test mailserver`; write the lessons learned and update `security-review.md` if a finding changed.

## 2. A user leaves, or a device is lost
- **Drilled:** no. Only the session step (`revoke-sessions.sh`) is covered by the module's tests.
- **When to use this:** a person's access ends, or one phone or laptop is lost.
- **What this does not cover:** deleting the mailbox data (runbook 3); a suspected full compromise (runbook 1).

### A device is lost (the person stays)
1. Find the app password of the lost device (the label shows it).
   ```bash
   authentik-controller app-password-list <user>
   ```
   Verify: a list with a label and an age per password.
2. Revoke that one.
   ```bash
   authentik-controller app-password-revoke <identifier>
   ```
   Verify: it is gone from the list.
3. End the user's open sessions. Other devices reconnect on their own.
   ```bash
   ./revoke-sessions.sh <user>@<mailDomain>
   ```
   Verify: "sessions of <address> ended, cached login cleared". The cache flush matters when `loginCacheSeconds` is above 0: without it a revoked password keeps working until the cache runs out.
4. Issue a new app password for the replacement.
   ```bash
   authentik-controller app-password-issue <user> --label mail-<device>
   ```
   Verify: it prints the password once. Hand it over safely.

### A user leaves
1. Revoke every app password: `app-password-list <user>`, then `app-password-revoke <identifier>` for each (as above). Verify: the list is empty.
2. Remove the user from the mail group. Login stops at once; delivery stops within about five minutes (the outpost's search cache).
   ```bash
   identity-manager user modify <user> --remove-groups mail-users
   ```
   Verify: login on port 993 fails. If the person leaves the organisation, also suspend the account:
   ```bash
   identity-manager user modify <user> --state suspended
   ```
   Verify: `identity-manager user show <user>` shows the state.
3. End open sessions: `./revoke-sessions.sh <user>@<mailDomain>`. Verify as above.
4. Decide what happens to the mailbox and record the date.
   - Nothing deletes it automatically. Removed from the group, the address stops existing, but the data stays in `/var/vmail` and in every backup.
   - How long a leaver's mailbox is kept is the operator's decision. The module sets no period (SPEC decision D9 is open). Choose one, write it in the user notice, and run runbook 3 when it ends.

## 3. Deleting a mailbox and its backups
- **Drilled:** once (2026-11-23), with a temporary user
- **When to use this:** a user asks for erasure, or a leaver's retention period has ended.
- **What this does not cover:** the Authentik account (`identity-manager user delete <user>`), logs in the logging module, copies on the user's own devices.

### What cannot be deleted early
Tell the person who asked.

| Where the data is | One mailbox removable? | Gone when |
|---|---|---|
| Mail VM disk | Yes (steps below) | Immediately |
| Daily backups | No: a backup holds the whole VM | They age out: five weeks (7 daily, 4 weekly) |
| Snapshots (before updates, on request) | No | You remove the snapshot; several may exist (finding 15) |
| Logs | Not per mailbox | The logging module's retention |
| Other people's mailboxes | Not yours to delete | They keep their copies |

A restore brings the deleted mailbox back. Delete it again afterwards. `backup-manager purge` erases a whole removed guest, never one mailbox; do not use it for this. You can shorten the snapshot window: `module-manager snapshot-vm mailserver --list`, then `--cleanup N` keeps the N newest.

### Steps
1. Confirm the requester is entitled. Write down date and request.
2. Print the mailbox directory. This changes nothing, and works only while the user is still in the group.
   ```bash
   ./delete-mailbox.sh <user>@<mailDomain>
   ```
   Verify: it prints the directory (under `/var/vmail/ldap/`) and its size. Note the path.
3. Stop access and take the address out of service.
   ```bash
   ./revoke-sessions.sh <user>@<mailDomain>
   identity-manager user modify <user> --remove-groups mail-users
   ```
   Verify: login fails. Also revoke the user's app passwords (runbook 2).
4. Delete the directory. The script refuses while the user is still in the group, and for up to five minutes after removal, until the outpost's cache has forgotten the user; run it again. It refuses any path that is not a mailbox directory.
   ```bash
   ./delete-mailbox.sh <user>@<mailDomain> mailserver --delete <directory>
   ```
   Verify: "<directory> removed".
5. Record the deletion date, the date the last backup holding the mailbox ages out (today plus five weeks), and any snapshots you removed.
6. Tell the person: the mailbox is deleted now; copies remain in backups until that date and are used only to restore the whole server.

## 4. Restore the mail VM from backup
- **Drilled:** no. The platform's restore is in `/home/tappaas/TAPPaaS/src/foundation/backup/RESTORE.md`; it has not been run for this module.
- **When to use this:** the VM is lost, corrupted or compromised, or an update broke it and the pre-update snapshot cannot help.
- **What this does not cover:** the satellite (runbook 5); losing a node, the mothership or the PBS (`RESTORE.md`). Whether an off-site copy exists depends on the site's backup setup.

**Before you start**

- Backups are encrypted with a storage key escrowed on the mothership: read `RESTORE.md` section 0.
- A restore returns the VM to the backup time. Mail accepted since (up to about a day) is lost: senders do not resend it. Mail that arrived while the VM was down is retried by senders for days.
- Mailboxes deleted since the backup come back: delete them again (runbook 3).
- After a compromise, use a backup from before it, and rotate every credential (runbook 6).

### Steps
1. List restore points and choose one.
   ```bash
   backup-manager restore list mailserver
   ```
   Verify: a list with dates.
2. Restore over the module's own VM (it asks first). Restoring beside it first, with `--target-vmid <spare-vmid>`, leaves a stopped copy to inspect; never start it beside a running original. Afterwards `module-manager drift mailserver --service cluster:ha` shows whether HA came back.
   ```bash
   backup-manager restore restore mailserver --backup-id <id>
   ```
   Verify: the VM exists and starts.
3. Re-apply the declaration, which did not roll back. This also writes the current outpost token, lookup password and DNS credential to the VM, restarts the mail services, and republishes a stale DANE record.
   ```bash
   module-manager update mailserver
   ```
   Verify: it ends with "mailserver converged".
4. Compare DNS with the server.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: every line shows a check mark. If the TLSA line fails, see runbook 6B.
5. Run the tests, then send a test mail in and out and log in with a real client.
   ```bash
   module-manager test mailserver
   ```
   Verify: all checks pass.
6. If mail since the backup was lost, tell users and ask senders of important mail to resend.

## 5. Rebuild or replace the satellite, or change the public address
- **Drilled:** no
- **When to use this:** the satellite VPS is compromised, lost or retired; you change provider; the provider gives you a new address; or the site gets a public address of its own.
- **What this does not cover:** installing a first satellite (the satellite's `INSTALL.md`, "Mail through the satellite").

The satellite holds no mail. Rebuilding loses no mail data; mail is down until the new address has reverse DNS and records. Senders retry for days.

### Steps
1. Check the new address before pointing anything at it. A new address may carry an earlier tenant's reputation.
   ```bash
   lib/preflight.sh <mailDomain> <new-public-address> --via root@<new-public-address>
   ```
   Verify: "ready", or "fixable" with the fix. If it says pick another address, ask the provider. `--via` also tests outbound port 25.
2. Set the reverse DNS (PTR) of the new address to `mail.<mailDomain>` (in the provider's panel). Verify later with step 7.
3. Take the old satellite down on the site's side (OPNsense peer, tunnel, forwards, outbound rule). The mail module is then held, with no ports on the WAN. The old machine is not touched. Use your satellite's instance name if it is not `satellite`.
   ```bash
   module-manager delete satellite --decommission
   ```
   Verify: no error.
4. Add the new satellite naming the mail module. Log in with your agent forwarded (`ssh -A`), and use the roles your site needs.
   ```bash
   module-manager add satellite --address <new-public-address> \
       --roles '["reverse-proxy","admin-vpn","mail-relay"]' \
       --mailRelay '{"modules":["mailserver"]}'
   ```
   Verify: `module-manager test satellite` passes.
5. Apply the mail module so its forwards land on the new tunnel.
   ```bash
   module-manager update mailserver
   ```
   Verify: "mailserver converged"; blocklist lines for the domain and address are printed.
6. Publish the DNS records. A, MX and SPF follow the new address; the TLSA record does not change, because the certificate key does not.
   ```bash
   lib/dns-records.sh publish mailserver
   ```
   Verify: each record "set", "created" or "in place". `publish` refuses a blocklisted domain or address: see runbook 7.
7. Compare with public DNS.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: every line shows a check mark, reverse DNS included (resolvers can lag up to a day; the check says so).
8. Run `module-manager test mailserver`, then send mail in and out. A new address has no reputation: mail to Microsoft mailboxes may be junked for the first weeks.
9. Destroy the old server (in the provider's console).

### The site gets its own public address
Do step 3 only, then:
```bash
module-manager modify mailserver --set natVia=wan
```
Verify: `module-manager test mailserver` passes the forwarding checks. Then do steps 5 to 8, giving `publish` the address: `MAILSERVER_PUBLIC_IP=<public-address> lib/dns-records.sh publish mailserver`.

## 6. Rotate keys and credentials
- **Drilled:** once (2026-11-23) for sections A to D (each says so) and once (2026-11-25) for H; not drilled for E and F. Republishing the DANE record was also done once on 2026-11-22.
- **When to use this:** a scheduled rotation, a suspected leak, an administrator leaving, or after a compromise (runbook 1).
- **What this does not cover:** Authentik's admin credentials, the mothership's keys, the backup storage key (`RESTORE.md`), registrar and DNS-host account passwords.

| Credential | Where | Rotate by |
|---|---|---|
| DKIM key (selector from `dkimSelector`, default `mail`) | Mail VM `/var/dkim/`; public part in DNS | A |
| Certificate key | Mail VM `/var/lib/acme/mail.<mailDomain>/`; digest in the TLSA record | B |
| LDAP outpost token | Mail VM `/etc/secrets/mailserver-ldap.env` | C |
| Lookup account password | Mail VM `/etc/secrets/mailserver-ldap-bind.pw` | D |
| Certificate DNS credential | Mothership `~/secrets/mailserver-acme-dns.env`; copy at `/etc/secrets/acme-dns-credentials.env` on the VM | E |
| DNS publishing token | Mothership `~/secrets/mailserver-dns.env` only | E |
| `site-notify` account (service account in the mail group) | App password held by the Proxmox nodes in `/etc/postfix/sasl_passwd` | G |
| A user's app password | Authentik; the user's client | F |
| The webmail's login | Password in Nextcloud's database; a hash on the mail VM in `/var/lib/mail-webmail/master` | H |

Files on the VM are readable by root only; the webmail's hashes by root and Dovecot.

### A. DKIM key
- **Drilled:** once (2026-11-23)

The record is `<selector>._domainkey.<mailDomain>`, 2048 bit, TTL 300 seconds. Rotation means a new selector name.
1. Set the field `dkimSelector` to a name not used before (for example the year and month).
   ```bash
   jq '.dkimSelector = "<new-selector>"' /home/tappaas/config/mailserver.json > /tmp/m.json \
     && mv /tmp/m.json /home/tappaas/config/mailserver.json
   ```
   Verify: `jq .dkimSelector /home/tappaas/config/mailserver.json` shows the new name.
2. Apply. The server makes a key under the new selector and signs with it. `update.sh` publishes the new record by itself, provided the domain's records were published before.
   ```bash
   module-manager update mailserver
   ```
   Verify: it ends with "mailserver converged".
3. Check.
   ```bash
   lib/dns-records.sh check mailserver
   module-manager test mailserver
   ```
   Verify: the `<selector>._domainkey TXT` line shows a check mark, and the DKIM-signed round trip passes.
4. The old selector's record stays in DNS so mail already on its way still verifies; `publish` names it. Remove it at the DNS host about a week later.

### B. Certificate key and DANE (TLSA) record
- **Drilled:** once (2026-11-23)

The certificate key is kept across renewals (`--reuse-key`) and changes only when the certificate is issued anew. A TLSA record that does not match the key makes DANE-verifying senders (Microsoft 365 among them) hold their mail back. Test F9 fails on a mismatch, and `update.sh` republishes a stale record by itself.
1. Order the certificate anew. The server keeps serving the old one until the new one is in place, then `update.sh` publishes the new DANE record.
   ```bash
   ./rotate-credentials.sh certificate-key
   ```
   Verify: it ends with "certificate-key rotated"; the output says the DANE record was published again.
2. Check.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: the `_25._tcp.mail TLSA` line shows a check mark. Without DNSSEC on the zone there is no TLSA record. For a DNS host `publish` does not know, set the record from `lib/dns-records.sh print mailserver` by hand. For up to 300 seconds, DANE senders may hold mail and retry, and public resolvers may show the old record for that long.

### C. LDAP outpost token
- **Drilled:** once (2026-11-23)

1. Set a new key on the outpost's token in Authentik. The script then runs `update.sh`, which installs it and restarts the outpost, Dovecot and Postfix.
   ```bash
   ./rotate-credentials.sh outpost-token
   ```
   Verify: "restarting the LDAP outpost, Dovecot and Postfix", "outpost answers", "outpost-token rotated". Logins pause only for the restart.

### D. Lookup account password
- **Drilled:** once (2026-11-23)

The service account is `<instance>-bind`; its app password does not expire.
1. Rotate it. The script removes the VM's copy and runs `update.sh`. `update.sh` sees that the VM has no password and calls `ak_ldap_reissue_bind`, which sets a new random key on the account's token `service-account-<instance>-bind-password` (so the old password stops working), writes it to the VM, restarts the outpost, Dovecot and Postfix, and waits for the outpost.
   ```bash
   ./rotate-credentials.sh lookup-password
   ```
   Verify: "issuing a new one", "outpost answers", "lookup-password rotated". Log in with a real client and run `module-manager test mailserver`. Logins fail between the removal and the end of the update; the script does both together.

### E. DNS credentials
1. At the DNS host, create a new token and delete the old one (at the DNS host).
2. Replace the file on the mothership, mode 0600: `~/secrets/mailserver-acme-dns.env` (lego's variables for `acmeDnsProvider`) for the certificate challenge, `~/secrets/mailserver-dns.env` (`CF_DNS_API_TOKEN=...`) for publishing.
3. Copy the certificate credential to the VM; `update.sh` does it when the file differs.
   ```bash
   module-manager update mailserver
   ```
   Verify: "DNS credential installed". Prove it by forcing an order (runbook 8, step 3). Prove the publishing token with `lib/dns-records.sh publish mailserver`.

With `acmeChallengeAlias` set, the credential on the VM belongs to the challenge zone: rotate it at that zone's DNS host.

### F. A user's app password
1. Issue a new one, put it in the client, then revoke the old one and end sessions: `authentik-controller app-password-issue <user> --label mail-<device>`, then `app-password-list <user>`, `app-password-revoke <identifier>` and `./revoke-sessions.sh <user>@<mailDomain>` as in runbook 2.
   Verify: the old password is gone from the list.

The site revokes app passwords older than the maximum age (180 days by default). See what would go: `authentik-controller app-password-prune --dry-run`.

### G. The `site-notify` account
The Proxmox nodes relay the site's alert mail through the mail server as this account. Set a new app password and hand it to every node in one go; the old one stops working at once, so name all nodes.
```bash
./site-relay.sh --new-password <node>...
```
Verify: one line per node, "relays through ... as site-notify@<mailDomain>". Then send a test notice (INSTALL.md) and see "sent to ... through <node>".

### H. The webmail's login
Nextcloud's own login on the mail server (`webmailLogin`). The command removes it from the mail server; the update that follows makes a new password, hands it to both sides and sets it on the mail accounts Nextcloud has created. Webmail is interrupted for the seconds in between.
```bash
./rotate-credentials.sh webmail-login
```
Verify: the update prints "webmail: nextcloud has its own login, accepted from <address> only", and `./test.sh` passes its N2 checks. An update does the same by itself when the two sides no longer match, for example after either VM was restored from a backup, or when the Nextcloud VM's address has changed.

## 7. The address or domain lands on a blocklist
- **Drilled:** no. Removing an address from the Spamhaus policy blocklist (PBL) through Spamhaus' own form was done once (2026-11-22).
- **When to use this:** the alert "Receivers refuse our mail" fires, users report bounces or junked mail, `update.sh` prints "blocklist:" lines, or `publish` refuses.
- **What this does not cover:** a blocklist's own delisting rules; each operator decides.

### Steps
1. Look up what is listed.
   ```bash
   lib/preflight.sh <mailDomain> <public-address>
   ```
   Verify: each list is named, with what it means and who can remove the listing.
2. Rule out your own fault. A stolen account may have sent spam.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u postfix --since "-1 day" --no-pager'
   ```
   Verify: you can say whether one sender sent a lot. If so, do runbook 1 step 7 for it before asking for removal; new spam relists you.
3. Act on the kind of listing.

   | Listing | Meaning | Action |
   |---|---|---|
   | Spamhaus PBL | Range not meant to send mail directly; not a spam listing. Gmail and Microsoft refuse it | The address's owner removes it with Spamhaus' form (done once, 2026-11-22). If the range cannot be removed, use another address |
   | Spamhaus SBL | Listed as a spam source | Only the provider can remove it: ask for another address |
   | Spamhaus XBL | Seen sending from an infected or abused machine | Ask the provider for another address |
   | Spamhaus DBL | The domain is listed; a listed parent covers every name under it | Fix the cause, then ask Spamhaus. Under a listed shared parent, use a domain of your own |
   | Barracuda | Poor reputation, usually an earlier tenant | Removal needs a Barracuda customer; a new address is quicker |
   | SpamCop | Reported for spam in the last day | Expires by itself |
4. To change address, do runbook 5. Use `publish --force` only for a test. After removal, tell users that mail to some recipients may be delayed or junked.
5. After removal, check again. Lists cache for hours.
   ```bash
   lib/preflight.sh <mailDomain> <public-address>
   lib/dns-records.sh check mailserver
   ```
   Verify: "not listed" on every line. Send a test mail to two large providers.

## 8. Certificate renewal failed
- **Drilled:** no
- **When to use this:** the alert "The mail certificate could not be renewed" fires, test F4 reports fewer than 14 days left or a wrong certificate, or clients show certificate errors.
- **What this does not cover:** other names, and certificate key rotation (runbook 6B).

Renewal starts with 30 days left, so you normally have weeks. Do not wait: once the certificate has expired, senders that honour the MTA-STS policy or the DANE record (Gmail, Microsoft 365) hold their mail back until it is valid again.

### Steps
1. Read why it failed.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u "acme-*mail.<mailDomain>*" --no-pager --since "-2 days"'
   ```
   Verify: you see the error. Usual causes: the DNS credential expired or was revoked, the DNS host refuses or is down, the challenge CNAME is missing, the credential file is missing.
2. Check the DNS records.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: all check marks. If `_acme-challenge.mail CNAME` is missing (with `acmeChallengeAlias`), run `lib/dns-records.sh publish mailserver`. If the credential is the problem, replace it (runbook 6E).
3. Install the credential and order. `update.sh` copies `~/secrets/mailserver-acme-dns.env` and orders when no certificate exists; then start the renewal yourself.
   ```bash
   module-manager update mailserver
   ssh tappaas@mailserver.dmz.internal 'sudo systemctl start "acme-order-renew-mail.<mailDomain>.service"'
   ```
   Verify: no warning about the placeholder certificate or a failed order, the unit ends without error, and the journal (step 1) shows success.
4. Confirm the new certificate is served.
   ```bash
   module-manager test mailserver
   ```
   Verify: F4 passes with more than 14 days left. A renewal keeps the key, so the TLSA record stays correct; if the certificate was issued anew, see runbook 6B.
