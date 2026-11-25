# Mailserver runbooks

For the site operator. Each runbook stands alone.

**Conventions**

- Run commands on the mothership (the management VM where `module-manager` runs and `~/secrets` lives). Commands that run on the mail VM are written `ssh tappaas@mailserver.dmz.internal '<command>'`. For another instance or zone, use `<vmname>.<zone>.internal`.
- The satellite is a rented public server running the TAPPaaS `satellite` module with the `mail-relay` role: it forwards the mail ports to the site through a tunnel, carries outbound port 25 and stores no mail. The outpost is Authentik's LDAP front end, a container on the mail VM.
- Module scripts live in `/home/tappaas/Community/src/AndreasJe/mail/mailserver/`. Commands written `lib/...`, `./revoke-sessions.sh`, `./set-field.sh` and so on run from there.
- `mailserver` is the default instance name. For `mailserver-<env>`, use that name and the group `mail-users-<env>`. The scripts take the instance name as their last argument: `./revoke-sessions.sh <address> [vmname]`, `./delete-mailbox.sh <address> [vmname]`, `./rotate-credentials.sh <what> [vmname]`, `./set-field.sh <field> <value> [vmname]`, `./audit-log.sh <user> [days] [vmname]` (give `days` to give a name), `lib/dns-records.sh <command> [vmname]`. `./site-relay.sh` takes it through `MAILSERVER_INSTANCE=<vmname>`. `lib/preflight.sh` has no instance.
- A mailbox address is `<user>@<mailDomain>`, where `<user>` is the Authentik username.
- Test ids (F4, N2, D5 and so on) are printed by `./test.sh` and `module-manager test mailserver`. "Finding" numbers are those of `security-review.md`.
- "Drilled" lines are dated records: someone ran the steps on the authors' test site on that date, with the version of that day. "Drilled: no" means nobody has run the steps end to end. Write down what you find.
- Steps done in a provider's or DNS host's own panel say so: no tool of the module can do them.
- Fields of the module are set with `./set-field.sh <field> <value>` (or `--unset`) and applied with `module-manager update mailserver`.
- There is no encryption at rest (`security-review.md`, finding 2): a stolen disk, or a pre-update snapshot on the node's storage, gives up every mailbox and key. Backups are encrypted by the platform's backup store (`RESTORE.md` section 0). An off-site copy of the backups exists only if the site's TAPPaaS backup service has an off-site peer; the module does not set one up.

## When an alert arrives

Nine alert rules exist. The four operational ones are mailed as ordinary alerts. The five security rules exist only where the site's security monitoring is on (on by default on medium and large sites). There, a warning is mailed on the first hit and held for 24 hours; a critical one is mailed at once and held until an operator acknowledges it with `health-manager ack` (see `health-manager ack --help`; give a note that says what you found).

| Alert | Class | Go to |
|---|---|---|
| MailLoginFailed | Security, warning | Runbook 1 step 6 (who logged in from where); a client with an expired app password is the usual cause |
| MailLoginBackendDown | Operational | Runbook 11 |
| MailWebmailLoginRefused | Security, critical | From the Nextcloud VM's own address: the two sides are out of step; run `module-manager update mailserver`, or runbook 6H. From any other address: an incident, runbook 1 step 12 |
| MailOutboundRefused | Operational | Runbook 7 (blocklist), then runbook 10 |
| MailQueueDeferred | Operational | Runbook 10; runbook 11 or 12 if the cause is the outpost or the satellite |
| MailSendLimitHit | Security, warning | A newsletter or a stolen app password: runbook 1 step 9 |
| MailVirusFound | Security, info | Recorded only; no action unless it repeats for one account (runbook 1 step 9) |
| MailRelayProbing | Security, info | Recorded only; the internet's background |
| MailCertificateRenewalFailed | Operational | Runbook 8 |

Alert mail reaches the operator through the mail server itself once `relaySiteNotices` is on (`INSTALL.md`), so alerts about the mail server do not arrive while it is down. Disk, backup age, certificate age, outpost version and blocklists have no alert rule: `module-manager test mailserver` checks them. Run it now and then.

## 1. Security incident and personal-data breach
- **Drilled:** no
- **When to use this:** an alert you cannot explain (login failures, refused mail, relay probing, virus found), a stolen app password, mail sent by someone who should not have, signs that a stranger reached the mail VM, the mothership, Authentik or the satellite, or a lost disk, backup or satellite.
- **What this does not cover:** cleanup of other modules, and legal advice. Involve your data-protection contact early.

### Contacts
Fill this in before you need it, and keep a copy off the mail server.

| Role | Name and way to reach them |
|---|---|
| Service owner (decides on containment) | |
| Who decides "significant incident" and "personal-data breach" | |
| Data-protection contact | |
| Supervisory authority for personal data: name, channel, reference | |
| NIS2 authority or CSIRT: name, channel, reference | |
| Are you controller or processor for this mail? (A processor tells the controller without undue delay, GDPR Article 33(2).) | |
| Suppliers to call: public-address provider, DNS host | |

### Deadlines
The clock starts when you become aware, not when the incident began.

| Duty | When | To whom |
|---|---|---|
| NIS2 early warning (significant incident) | Within 24 hours | National CSIRT or competent authority |
| NIS2 incident notification | Within 72 hours | Same |
| NIS2 final report | Within one month of the notification | Same |
| GDPR Article 33, personal-data breach | Within 72 hours, unless the breach is unlikely to result in a risk to people's rights and freedoms | Data-protection supervisory authority |
| GDPR Article 34, high risk to people | Without undue delay | The people affected |

Decide with your policy owner whether it is a significant incident or a personal-data breach, and record the decision either way. Mail is personal data: access to a mailbox, disk or backup by someone not entitled is a personal-data breach. Whether you must notify depends on the risk to people.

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
   Verify: `module-manager snapshot-vm mailserver --list` shows a new snapshot; `backup-manager restore list mailserver` shows a new restore point. Both hold every mailbox: handle them as personal data, and see runbook 3 for how long they live. While the incident is open, do not run `snapshot-vm --cleanup`, and do not restore over this VM (runbook 4): both destroy evidence. The site also keeps only the newest few snapshots per guest, so take what you need now.
5. Save the journal to a file on the mothership. Logs are also shipped to the site's logging module, whose retention applies (30 days by default; the security streams longer).
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl --no-pager --since "-30 days"' > ~/incident-<date>-journal.txt
   ```
   Verify: the file is not empty. Add `-u postfix`, `-u dovecot`, `-u rspamd` or `-u podman-authentik-ldap` for one service. The file holds addresses: handle it as personal data.
6. Record the user's app passwords and ages, and who logged in from where. This needs the platform's Authentik credential file `~/.authentik-credentials.txt`.
   ```bash
   authentik-controller app-password-list <user> --json
   ./audit-log.sh <user> [days]
   ```
   Verify: JSON, then Authentik's events for the user (logins, failures, app passwords made and revoked) and the mail server's login lines with client addresses. A line with `auth=<webmail-...>` is a login by the site's webmail, not by the user.

### Containment
Start with the smallest step that stops the harm.

7. **One account is misused.** Do runbook 2 for that user. If the account password may be known too:
   ```bash
   identity-manager user reset-password <user> --link
   ```
   Verify: it prints a one-time link for the user. This does not end the user's web sessions in Authentik or Nextcloud: end them in Authentik's admin interface.
8. **Outbound spam or a flood.** Find the sender.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u postfix --since "-1 hour" --no-pager'
   ```
   Verify: you can name the account or client address. Then do step 7.
9. **Alerts MailSendLimitHit, MailVirusFound.** Run `./audit-log.sh <user> 7` for the account named in the journal; one account with repeated hits is step 7.
10. **The mail VM may be compromised.** Stop it. Mail service ends; senders retry for days, so most incoming mail is delayed, not lost. `--no-update` is required: without it the nightly update starts the VM again to patch it. The site's alert relay through the mail server stops too.
    ```bash
    module-manager suspend mailserver --no-update
    ```
    Verify: `nc -z -w 5 <public-address> 25` fails (and the VM shows stopped in `module-manager list`). `module-manager resume mailserver` brings it back. Do not delete the VM: its disk is evidence. Restore beside it, never over it (runbook 4).
11. **The outpost token or lookup password may be known.** Rotate them (runbook 6, sections C and D). After a full compromise of the VM, rotate everything in runbook 6.
12. **Nextcloud may be compromised, or the alert `MailWebmailLoginRefused` fired from an address that is not Nextcloud's.** Nextcloud's login opens every mailbox of the mail group. Take it away first, then look:
    ```bash
    ./set-field.sh webmailLogin false
    ./set-field.sh clientModules '[]'
    module-manager update mailserver
    ```
    `webmailLogin false` removes the login from the mail server, even if the Nextcloud VM cannot be reached. `clientModules []` closes the firewall opening from Nextcloud to the mail ports as well. Nextcloud's own mail settings are left as they are; the accounts made from them stop working.
    Verify: `module-manager test mailserver` shows "N2 no master login on the mail server", and `ssh tappaas@mailserver.dmz.internal 'sudo wc -c /var/lib/mail-webmail/master'` prints 0.
    Which mailboxes the login opened, and when: `ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u dovecot --since "-30 days" --no-pager | grep "auth=<webmail-"'`. Every mailbox on that list counts as read.
    Users who added their mail account in Nextcloud by hand gave Nextcloud their own app password. Find them (ask, or look in Nextcloud's Mail settings) and revoke those passwords (runbook 2, "A device is lost").
    The way back, once Nextcloud is clean:
    ```bash
    ./set-field.sh webmailLogin true
    ./set-field.sh clientModules --unset
    module-manager update mailserver
    ```
    That issues a new login and reopens the path.
13. **The satellite may be compromised.** Rebuild it (runbook 5). **Authentik or the mothership may be compromised:** a site-wide incident. Treat every credential in runbook 6 as known, and revoke every user's app password: `authentik-controller app-password-list --json` lists everyone's, then `authentik-controller app-password-revoke <identifier>` for each. Authentik's admin credentials and the mothership's keys are outside this module (see runbook 6).

### Who must be told
14. Within 24 hours, if it may be a significant incident: NIS2 early warning. Say whether you suspect malicious action and whether it may have cross-border effect.
15. Within 72 hours: NIS2 incident notification (severity, impact, indicators, first assessment). In the same 72 hours, if personal data is involved and a risk to people is not unlikely: GDPR Article 33 notification.
16. If the risk to people is high (mailboxes read by a stranger, a stolen unencrypted disk): tell those affected without undue delay (Article 34), in plain words: what happened, what data, what you did, what they should do, whom to contact.
17. Within one month of the notification: NIS2 final report (description, root cause, mitigation, cross-border impact).
18. Tell suppliers (public-address provider, DNS host) if they must act.
19. Keep a breach record even when you do not notify. Write down: when you became aware; what happened and how you found out; which mailboxes, systems and data were affected and how many people; the likely effects; what you did and when; whom you told and when; the decision on notification and why.

Forms and contact points differ by country. Fill in the contact table above before you need it.

**After:** rotate credentials (runbook 6); if the VM was compromised, restore beside it from a backup taken before the compromise (runbook 4); run `module-manager test mailserver`; write the lessons learned and update `security-review.md` if a finding changed.

## 2. A user leaves, or a device is lost
- **Drilled:** no. The test D5 (login stops after the user leaves the mail group) runs with every `module-manager test mailserver`, and so does D14 (`revoke-sessions.sh` ends an open session).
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
1. Record the mailbox directory now. After step 3 the module cannot look it up any more, and runbook 3 needs it.
   ```bash
   ./delete-mailbox.sh <user>@<mailDomain>
   ```
   Verify: it prints the directory under `/var/vmail/ldap/` and its size. Write the path down.
2. Check what the user receives for others. If `postmasterTarget` is this user's address, postmaster and abuse mail (and the DMARC and TLS reports) bounce once the user leaves: set another with `./set-field.sh postmasterTarget <address>` and `module-manager update mailserver`. Check the user's address is not the target of anything else you rely on.
3. Revoke every app password: `app-password-list <user>`, then `app-password-revoke <identifier>` for each (as above). Verify: the list is empty. If the user used Nextcloud's Mail app with an account added by hand, that app password was one of them.
4. Remove the user from the mail group. Login stops at once; delivery stops within about five minutes (the outpost's search cache).
   ```bash
   identity-manager user modify <user> --remove-groups mail-users
   ```
   Verify: login on port 993 fails. If the person leaves the organisation, also suspend the account:
   ```bash
   identity-manager user modify <user> --state suspended
   ```
   Verify: `identity-manager user show <user>` shows the state. A suspended account cannot sign in to Nextcloud through Authentik either.
5. End open sessions: `./revoke-sessions.sh <user>@<mailDomain>`. Verify as above.
6. Decide what happens to the mailbox and record the date.
   - Nothing deletes it automatically. Removed from the group, the address stops existing, but the data stays in `/var/vmail`, in the Nextcloud Mail app's cache, and in every backup.
   - How long a leaver's mailbox is kept is the operator's decision; the module sets no period. Choose one, write it in the user notice, and run runbook 3 when it ends. Runbook 3 needs the directory from step 1.

## 3. Deleting a mailbox and its backups
- **Drilled:** on the authors' test site, 2026-11-23, with a temporary user and the scripts of that day (`delete-mailbox.sh` has not changed since).
- **When to use this:** a user asks for erasure, or a leaver's retention period has ended.
- **What this does not cover:** the Authentik account (`identity-manager user delete <user>`), logs in the logging module, copies on the user's own devices.

### What cannot be deleted early
Tell the person who asked.

| Where the data is | One mailbox removable? | Gone when |
|---|---|---|
| Mail VM disk | Yes (steps below) | Immediately |
| Nextcloud's Mail app (cached message headers and bodies, the account settings) | Yes, in Nextcloud: delete the user's mail account in the Mail app, or the Nextcloud user | When you delete it there; also in Nextcloud's own backups |
| Daily backups | No: a backup holds the whole VM | They age out: five weeks (7 daily, 4 weekly) |
| Snapshots (before updates, on request) | No | You remove the snapshot; several may exist (finding 15) |
| Logs | Not per mailbox | The logging module's retention (30 days by default; security streams longer) |
| Other people's mailboxes | Not yours to delete | They keep their copies |

A restore brings the deleted mailbox back. Delete it again afterwards. `backup-manager purge` erases a whole removed guest, never one mailbox; do not use it for this. You can shorten the snapshot window: `module-manager snapshot-vm mailserver --list`, then `--cleanup N` keeps the N newest (use N of at least 1, and never while a runbook 1 incident is open).

### Steps
1. Confirm the requester is entitled. Write down date and request.
2. Print the mailbox directory. This changes nothing, and works only while the user is still in the group. If the user is already out of the group (runbook 2), use the path you recorded there, or add the user back to the group first (`identity-manager user modify <user> --add-groups mail-users`), print it, and go on.
   ```bash
   ./delete-mailbox.sh <user>@<mailDomain>
   ```
   Verify: it prints the directory (under `/var/vmail/ldap/`) and its size. Note the path.
3. Take the address out of service. Revoke the user's app passwords (runbook 2), remove the user from the group, then end open sessions.
   ```bash
   identity-manager user modify <user> --remove-groups mail-users
   ./revoke-sessions.sh <user>@<mailDomain>
   ```
   Verify: login fails.
4. Delete the directory. The script refuses while the user is still in the group, and for up to five minutes after removal, until the outpost's cache has forgotten the user; run it again. It refuses any path that is not a mailbox directory.
   ```bash
   ./delete-mailbox.sh <user>@<mailDomain> mailserver --delete <directory>
   ```
   Verify: "<directory> removed".
5. Delete the user's mail data in Nextcloud (table above).
6. Record the deletion date, the date the last backup holding the mailbox ages out (today plus five weeks), and any snapshots you removed.
7. Tell the person: the mailbox is deleted now; copies remain in backups until that date and are used only to restore the whole server.

## 4. Restore the mail VM from backup
- **Drilled:** no. The platform's restore is in `/home/tappaas/TAPPaaS/src/foundation/backup/RESTORE.md`; it has not been run for this module.
- **When to use this:** the VM is lost, corrupted or compromised, or an update broke it and the pre-update snapshot cannot help.
- **What this does not cover:** the satellite (runbook 5); losing a node, the mothership or the PBS (`RESTORE.md`). Whether an off-site copy exists depends on the site's backup setup.

**Before you start**

- Backups are encrypted with a storage key escrowed on the mothership: read `RESTORE.md` section 0.
- A restore returns the VM to the backup time. Mail accepted since (up to about a day) is lost: senders do not resend it. Mail that arrived while the VM was down is retried by senders for days.
- Mailboxes deleted since the backup come back: delete them again (runbook 3).
- **A VM that is evidence (compromise): never restore over it.** Restoring over the module's own VM destroys its disk and snapshots. Restore beside it (step 2) and keep the old VM stopped.
- After a compromise, use a backup from before it, and rotate every credential (runbook 6).

### Steps
1. List restore points and choose one.
   ```bash
   backup-manager restore list mailserver
   ```
   Verify: a list with dates.
2. Restore. Beside the module's VM, as a stopped copy that leaves the original untouched (always so for a compromised VM):
   ```bash
   backup-manager restore restore mailserver --backup-id <id> --target-vmid <spare-vmid>
   ```
   Never start the copy beside a running original; stop the original, then follow `RESTORE.md` to bring the copy up under the module's identity. For a VM that is lost or merely broken, restore over the module's own VM (it asks first):
   ```bash
   backup-manager restore restore mailserver --backup-id <id>
   ```
   Verify: the VM exists and starts. Afterwards `module-manager drift mailserver --service cluster:ha` shows whether HA came back.
3. Re-apply the declaration, which did not roll back.
   ```bash
   module-manager update mailserver
   ```
   Verify: it ends with "mailserver converged". What this does and does not bring back:
   - It writes the outpost token again, always. It copies the DNS credential when the file on the VM differs.
   - It republishes a DKIM, DANE or MTA-STS record that no longer matches, but only when the domain's mail records are in DNS already and the DNS host's token is on the mothership. Otherwise it warns: publish by hand (step 4).
   - It does **not** replace the lookup account's password when the VM has one. A backup older than a rotation of the lookup password (runbook 6D) holds a dead password: the update says "outpost answers" and every login fails. If a rotation happened after the backup, run step 3b.
   - It issues a new webmail login if the restored mail VM and Nextcloud no longer agree (address, settings or password). Look for "webmail: nextcloud has its own login".
   - Certificate and DKIM keys come back from the backup. A key rotated after the backup (runbook 6A, 6B) is made anew by the update.
   3b. Only if the lookup password was rotated after the backup (or you do not know):
   ```bash
   ./rotate-credentials.sh lookup-password
   ```
   Verify: "issuing a new one", "outpost answers", "lookup-password rotated".
4. Compare DNS with the server.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: every line shows a check mark. If the TLSA line fails, see runbook 6B; if a record is missing, `lib/dns-records.sh publish mailserver`.
5. Run the tests, then send a test mail in and out and log in with a real client.
   ```bash
   module-manager test mailserver
   ```
   Verify: all checks pass, among them the N2 checks of the webmail login.
6. If mail since the backup was lost, tell users and ask senders of important mail to resend.

### Restore the Nextcloud VM
A restored Nextcloud holds the mail login password and the Mail app settings of the backup day, while the mail server holds today's hash.
1. Restore it as `RESTORE.md` describes for any module (`backup-manager restore restore nextcloud ...`, then `module-manager update nextcloud`).
2. Bring the two sides in step:
   ```bash
   module-manager update mailserver
   ```
   Verify: it prints "webmail: nextcloud has its own login, accepted from <address> only". If it says it cannot reach the Nextcloud VM, fix that and update again.
3. `module-manager test mailserver`. Verify: the N2 checks pass. If N2 reports "out of step", run `./rotate-credentials.sh webmail-login` (runbook 6H).

## 5. Rebuild or replace the satellite, or change the public address
- **Drilled:** no
- **When to use this:** the satellite is compromised, lost or retired; you change provider; the provider gives you a new address; or the site gets a public address of its own.
- **What this does not cover:** installing a first satellite (the satellite's `INSTALL.md`, "Mail through the satellite"); a satellite that is only down (runbook 12).

The satellite holds no mail. Rebuilding loses no mail data; mail is down until the new address has reverse DNS and records. Senders retry for days.

### Steps
1. Write down what the old satellite does before you remove it. Decommissioning takes down all of it, not only the mail.
   ```bash
   module-manager show satellite
   ```
   Note its `roles`, the modules in `mailRelay.modules`, `sshPort`/`sshAllow`, and whether it holds the site's backup store. Every other thing that points at its address (the site's DNS records, VPN clients, ssh config) needs the new address too. Use your satellite's instance name if it is not `satellite`.
2. Check the new address before pointing anything at it. A new address may carry an earlier tenant's reputation.
   ```bash
   lib/preflight.sh <mailDomain> <new-public-address> --via root@<new-public-address>
   ```
   Verify: "Ready", or "Fixable" with the fix. If it says "Not suitable", ask the provider for another address. `--via` also tests outbound port 25.
3. Set the reverse DNS (PTR) of the new address to `mail.<mailDomain>` (in the provider's panel). Verify later with step 8.
4. Take the old satellite down on the site's side (firewall peer, tunnel, forwards, outbound rule). The mail module is then held, with no ports on the WAN. The old machine is not touched.
   ```bash
   module-manager delete satellite --decommission
   ```
   Verify: no error.
5. Add the new satellite naming the mail module and every other module and role you noted in step 1. Log in with your agent forwarded (`ssh -A`).
   ```bash
   module-manager add satellite --address <new-public-address> \
       --roles '["reverse-proxy","admin-vpn","mail-relay"]' \
       --mailRelay '{"modules":["mailserver"]}'
   ```
   Verify: `module-manager test satellite` passes.
6. Apply the mail module so its forwards land on the new tunnel.
   ```bash
   module-manager update mailserver
   ```
   Verify: "mailserver converged". A `blocklist:` line means the domain or address is listed; no such line means not listed.
7. Publish the DNS records. Only the `mail` A record changes: the MX and SPF records name no address and come back "in place". The TLSA record does not change, because the certificate key does not.
   ```bash
   lib/dns-records.sh publish mailserver
   ```
   Verify: each record "set", "created" or "in place". `publish` refuses a blocklisted domain or address: see runbook 7.
8. Compare with public DNS.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: every line shows a check mark, reverse DNS included (resolvers can lag up to a day; the check says so).
9. Run `module-manager test mailserver`, then send mail in and out. A new address has no reputation: mail to Microsoft mailboxes may be junked for the first weeks.
10. Destroy the old server (in the provider's console). If it was compromised, first keep what you need from it (logs, an image): destroying it ends the evidence.

### The site gets its own public address
Do steps 1 to 4 (preflight and reverse DNS included; with `--via` left out, since the site sends directly), then:
```bash
module-manager modify mailserver --set natVia=wan
```
Verify: `module-manager test mailserver` passes the forwarding checks. Then do steps 6 to 9. Without a satellite the module does not store the public address: every step that needs it reads `MAILSERVER_PUBLIC_IP=<public-address>` from the environment, so put it in front of each command: `module-manager update`, `lib/dns-records.sh publish`, `lib/dns-records.sh check` and the tests (for example `MAILSERVER_PUBLIC_IP=<public-address> module-manager test mailserver`). Without it the update's first publication and blocklist notice, `check` and the public-path tests (F5 to F9) do not run. This setup is built but has not been run end to end.

## 6. Rotate keys and credentials
- **Drilled:** on the authors' test site. Sections A to D on 2026-11-23, with the scripts of that day; `rotate-credentials.sh` changed afterwards (the `webmail-login` verb was added), so those sections ran before it. Section H on 2026-11-25. Sections E, F and G: not drilled. Republishing the DANE record was done on 2026-11-22.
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
| A user's app password | Authentik; the user's client | F |
| `site-notify` account (service account in the mail group) | App password held by the Proxmox nodes in `/etc/postfix/sasl_passwd` | G |
| The webmail's login | Password in Nextcloud's database; a hash on the mail VM in `/var/lib/mail-webmail/master` | H |

Files on the VM are readable by root only; the webmail's hashes by root and Dovecot.

### A. DKIM key
The record is `<selector>._domainkey.<mailDomain>`, 2048 bit, TTL 300 seconds. Rotation means a new selector name.
1. Set the field `dkimSelector` to a name not used before (for example the year and month).
   ```bash
   ./set-field.sh dkimSelector <new-selector>
   ```
   Verify: it prints the new value.
2. Apply. The server makes a key under the new selector and signs with it. The update publishes the new record by itself, provided the domain's mail records were published before and the DNS host's token is on the mothership; otherwise it only warns, and mail goes out signed with a selector that has no record: publish it (step 3).
   ```bash
   module-manager update mailserver
   ```
   Verify: it ends with "mailserver converged".
3. Check (and `lib/dns-records.sh publish mailserver` first if a line is missing).
   ```bash
   lib/dns-records.sh check mailserver
   module-manager test mailserver
   ```
   Verify: the `<selector>._domainkey TXT` line shows a check mark, and the DKIM-signed round trip (D10) passes.
4. The old selector's record stays in DNS so mail already on its way still verifies; `publish` names it. After a routine rotation remove it at the DNS host about a week later. **After a leak of the key, remove it at once**: while it stands, anyone holding the old key can sign mail that passes. The old private key also stays in `/var/dkim` on the VM (finding 15).

### B. Certificate key and DANE (TLSA) record
The certificate key is kept across renewals (`--reuse-key`) and changes only when the certificate is issued anew. A TLSA record that does not match the key makes DANE-verifying senders (Microsoft 365 among them) hold their mail back. Test F9 fails on a mismatch, and the update republishes a stale record by itself (when the domain's mail records are in DNS and the token is present).
1. Order the certificate anew. The server keeps serving the old one until the new one is in place, then the update publishes the new DANE record.
   ```bash
   ./rotate-credentials.sh certificate-key
   ```
   Verify: it ends with "certificate-key rotated"; the output says the records differ from DNS and are published again.
2. Check.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: the `_25._tcp.mail TLSA` line shows a check mark. Without DNSSEC on the zone there is no TLSA record. For a DNS host `publish` does not know, set the record from `lib/dns-records.sh print mailserver` by hand. For up to 300 seconds, DANE senders may hold mail and retry, and public resolvers may show the old record for that long.

### C. LDAP outpost token
1. Set a new key on the outpost's token in Authentik. The script then runs the update, which installs it and restarts the outpost, Dovecot and Postfix.
   ```bash
   ./rotate-credentials.sh outpost-token
   ```
   Verify: "restarting the LDAP outpost, Dovecot and Postfix", "outpost answers", "outpost-token rotated". Logins pause only for the restart.

### D. Lookup account password
The service account is `<instance>-bind`; its app password does not expire.
1. Rotate it. The script removes the VM's copy and runs the update. The update sees that the VM has no password and sets a new random key on the account's token `service-account-<instance>-bind-password` (so the old password stops working), writes it to the VM, restarts the outpost, Dovecot and Postfix, and waits for the outpost.
   ```bash
   ./rotate-credentials.sh lookup-password
   ```
   Verify: "issuing a new one", "outpost answers", "lookup-password rotated". Log in with a real client and run `module-manager test mailserver`. Logins fail between the removal and the end of the update; the script does both together.

### E. DNS credentials
1. At the DNS host, **delete the old token first** when you suspect a leak, then create a new one. For a routine rotation create the new one, switch, then delete the old.
2. Replace the file on the mothership, mode 0600: `~/secrets/mailserver-acme-dns.env` (lego's variables for `acmeDnsProvider`) for the certificate challenge, `~/secrets/mailserver-dns.env` (`CF_DNS_API_TOKEN=...`, with Zone:Read and DNS:Edit on the zone) for publishing.
3. Copy the certificate credential to the VM; the update does it when the file differs.
   ```bash
   module-manager update mailserver
   ```
   Verify: "DNS credential installed". Prove it by forcing an order (runbook 8, step 3). Prove the publishing token with `lib/dns-records.sh publish mailserver`.
4. After a leak, check what the token could change:
   - `lib/dns-records.sh check mailserver` for the module's records, and the DNS host's own list of the zone's records and its audit log for changes you did not make (MX, SPF, DMARC, TLSA, CAA, `_acme-challenge`, other names).
   - Certificate-transparency logs for certificates issued for `mail.<mailDomain>` (and the domain) since the token could have leaked; a certificate you did not order means a stranger can impersonate the server.

With `acmeChallengeAlias` set, the credential on the VM belongs to the challenge zone: rotate it at that zone's DNS host.

### F. A user's app password
1. Issue a new one, put it in the client, then revoke the old one and end sessions: `authentik-controller app-password-issue <user> --label mail-<device>`, then `app-password-list <user>`, `app-password-revoke <identifier>` and `./revoke-sessions.sh <user>@<mailDomain>` as in runbook 2.
   Verify: the old password is gone from the list.

The site revokes app passwords older than the maximum age (180 days by default). See what would go: `authentik-controller app-password-prune --dry-run`.

### G. The `site-notify` account
The Proxmox nodes relay the site's alert mail through the mail server as this account (`relaySiteNotices`). Set a new app password and hand it to every node in one go; the old one stops working at once, so name all nodes. For another instance, prefix `MAILSERVER_INSTANCE=<vmname>`.
```bash
./site-relay.sh --new-password <node>...
```
Verify: one line per node, "relays through ... as site-notify@<mailDomain>". Then send a test notice (INSTALL.md) and see "sent to ... through <node>". A node that shows "could not set up the relay" has no working relay now: run the script again for that node alone, without `--new-password` (it reads the current password).

### H. The webmail's login
Nextcloud's own login on the mail server (`webmailLogin`). The command removes it from the mail server; the update that follows makes a new password, hands it to both sides and sets it on the mail accounts Nextcloud has created. Webmail is interrupted for the seconds in between.
```bash
./rotate-credentials.sh webmail-login
```
Verify: the update prints "webmail: nextcloud has its own login, accepted from <address> only", and `module-manager test mailserver` passes its N2 checks. **Stop if the update says "cannot reach"** the Nextcloud VM: the mail server then has no login until you fix the path and run `module-manager update mailserver` again, although the script prints "webmail-login rotated". An update does the same by itself when the two sides no longer match, for example after either VM was restored from a backup, or when the Nextcloud VM's address has changed.

## 7. The address or domain lands on a blocklist
- **Drilled:** no
- **When to use this:** the alert "Receivers refuse our mail" fires, users report bounces or junked mail, the update prints `blocklist:` lines, or `publish` refuses.
- **What this does not cover:** a blocklist's own delisting rules; each operator decides.

### Steps
1. Look up what is listed. Where a satellite carries the mail, add `--via root@<satellite-address>`, or the check reports outbound port 25 from the site instead of from the satellite.
   ```bash
   lib/preflight.sh <mailDomain> <public-address> [--via root@<satellite-address>]
   ```
   Verify: each list is named, with what it means and who can remove the listing.
2. Rule out your own fault. A stolen account may have sent spam.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u postfix --since "-1 day" --no-pager'
   ```
   Verify: you can say whether one sender sent a lot. If so, do runbook 1 steps 8 and 7 for it before asking for removal; new spam relists you.
3. Act on the kind of listing.

   | Listing | Meaning | Action |
   |---|---|---|
   | Spamhaus PBL | Range not meant to send mail directly; not a spam listing. Gmail and Microsoft refuse it | The address's owner removes it with Spamhaus' form. If the range cannot be removed, use another address |
   | Spamhaus SBL | Listed as a spam source | Only the provider can remove it: ask for another address |
   | Spamhaus XBL | Seen sending from an infected or abused machine | Ask the provider for another address |
   | Spamhaus DBL | The domain is listed; a listed parent covers every name under it | Fix the cause, then ask Spamhaus. Under a listed shared parent, use a domain of your own |
   | Barracuda | Poor reputation, usually an earlier tenant | Removal needs a Barracuda customer; a new address is quicker |
   | SpamCop | Reported for spam in the last day | Expires by itself |
4. To change address, do runbook 5. Use `publish --force` only for a test. After removal, tell users that mail to some recipients may be delayed or junked.
5. After removal, check again. Lists cache for hours.
   ```bash
   lib/preflight.sh <mailDomain> <public-address> [--via root@<satellite-address>]
   lib/dns-records.sh check mailserver
   ```
   Verify: every list line says "not listed". Send a test mail to two large providers.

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
3. Install the credential and order. The update copies `~/secrets/mailserver-acme-dns.env` to the VM and orders only when no certificate exists yet. Then start the renewal yourself.
   ```bash
   module-manager update mailserver
   ssh tappaas@mailserver.dmz.internal 'sudo systemctl start "acme-order-renew-mail.<mailDomain>.service"'
   ```
   Verify: no warning about the placeholder certificate or a failed order, the unit ends without error, and the journal (step 1) shows success. This renews when the certificate is due; it does not force an order for a certificate that is still valid. To force a new certificate (and a new key, with a new TLSA record) use `./rotate-credentials.sh certificate-key` (runbook 6B).
4. Confirm the new certificate is served.
   ```bash
   module-manager test mailserver
   ```
   Verify: F4 passes with more than 14 days left. A renewal keeps the key, so the TLSA record stays correct; if the certificate was issued anew, see runbook 6B.

## 9. A user joins
- **Drilled:** no
- **When to use this:** a person gets a mailbox.
- **What this does not cover:** a person with an address at another domain who wants mail here (they have no mailbox address at `<mailDomain>`); aliases.

1. Put the user in the mail group, with an e-mail address at the mail domain. The mailbox appears at the first delivery.
   ```bash
   identity-manager user modify <user> --add-groups mail-users --email <user>@<mailDomain>
   ```
   Verify: `identity-manager user show <user>` lists the group and the address. Without `--email`, the next update fills an empty address with `<user>@<mailDomain>`; an address at another domain is left alone and named by the update.
2. Issue an app password for each mail program. The password is shown once.
   ```bash
   authentik-controller app-password-issue <user> --label mail-<device>
   ```
   Verify: it prints the password. Give it, with `user-notice.md` (filled in), to the user by a safe channel.
3. Webmail needs no app password. The Mail app of the site's Nextcloud creates the user's mail account by itself when `webmailLogin` is on and a Nextcloud has the opening. A user added after the last update gets it at the first sign-in after the next update. To have it at once, run the update now:
   ```bash
   module-manager update mailserver
   ```
   Verify: if the user had no address, it prints "webmail: <user> had no e-mail address in Authentik; it is now <address>". Test with a login to Nextcloud and Mail.
4. Send a test mail to the new address and read it with the app password: `./audit-log.sh <user> 1` shows the login.

## 10. Mail does not flow: queue stuck, mail refused, disk full
- **Drilled:** no
- **When to use this:** the alert "Mail is stuck in the queue" or "Receivers refuse our mail" fires, users report that mail does not arrive or bounces, or `module-manager test mailserver` reports test F10 (old deferred mail) or F11 (volume above 80 %).
- **What this does not cover:** blocklists (runbook 7), the outpost (runbook 11), the satellite (runbook 12), certificates (runbook 8).

1. Run the tests. They name the failing part.
   ```bash
   module-manager test mailserver
   ```
   Verify: the failing checks (F5 to F9 public path, F10 queue, F11 disk, D mail flow).
2. Look at the queue and the reasons.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'sudo postqueue -p | tail -30'
   ssh tappaas@mailserver.dmz.internal 'sudo journalctl -u postfix --since "-2 hours" --no-pager | grep -E "status=(deferred|bounced)" | tail -30'
   ```
   Verify: you can say why mail waits (receiver unreachable, receiver refuses, outpost unavailable, disk). Postfix gives up on outgoing mail after two days and sends a bounce.
3. Act on the reason.
   - Receivers refuse (5xx): runbook 7.
   - Outpost or login lookups fail: runbook 11.
   - Connections to the world fail: with a satellite, runbook 12; directly, check outbound port 25 with `lib/preflight.sh <mailDomain> <public-address>`.
   - Spam from one account: runbook 1 steps 8 and 7, then delete the junk: `ssh tappaas@mailserver.dmz.internal 'sudo postsuper -d ALL deferred'` (this deletes every deferred message, also legitimate ones: do it only after step 2 shows that all of it is junk).
4. Disk full (F11): see what is large and whose.
   ```bash
   ssh tappaas@mailserver.dmz.internal 'df -h /var/vmail; sudo du -sh /var/vmail/ldap/* | sort -h | tail -5'
   ```
   Verify: you can name the mailbox directories that grow. `./delete-mailbox.sh <address>` maps an address to its directory. Then either raise the disk (`module-manager modify mailserver --set diskSize=<larger>`; it can only grow) or the quota (`./set-field.sh mailQuota <size>`, then `module-manager update mailserver`; the default is 5G per mailbox), or ask the user to delete mail. Never delete inside `/var/vmail` by hand.
5. Run `module-manager test mailserver` again. Verify: the failing checks pass.

## 11. Logins fail: Authentik or the outpost is down
- **Drilled:** no
- **When to use this:** the alert "Mail logins cannot be checked" fires, or all users fail to log in at once. Incoming mail is deferred while logins cannot be checked (finding 14).
- **What this does not cover:** one user's wrong or expired app password (runbook 2 step 4 or 9 step 2); Authentik's own recovery (the identity module).

1. Is it Authentik or the outpost? Check Authentik first (the identity module's tests, `authentik-controller test`), then the outpost on the mail VM.
   ```bash
   authentik-controller test
   ssh tappaas@mailserver.dmz.internal 'systemctl is-active podman-authentik-ldap; sudo journalctl -u podman-authentik-ldap --since "-1 hour" --no-pager | tail -20'
   ```
   Verify: you know which of the two is down.
2. Authentik is down: restore it (the identity module). Nothing to do on the mail VM; senders retry for days. When Authentik is back, check step 3.
3. The outpost is down or its token or password is wrong: the update restarts it and puts the current secrets on the VM.
   ```bash
   module-manager update mailserver
   ```
   Verify: "outpost answers". If it still fails after an Authentik upgrade, test F12 shows the outpost image and Authentik at different versions: the update sets `outpostImage` to Authentik's version, pinned by digest, from ghcr.io. If the log says the token is refused, `./rotate-credentials.sh outpost-token`; if the lookup bind fails, `./rotate-credentials.sh lookup-password` (runbook 6C, 6D).
4. `module-manager test mailserver`. Verify: the D tests (login) pass, F12 passes.

## 12. The satellite is down
- **Drilled:** no
- **When to use this:** mail does not arrive or leave, the public-path tests (F5 to F9) fail, and the mail VM itself is healthy.
- **What this does not cover:** a lost, retired or compromised satellite (runbook 5).

Incoming mail is delayed, not lost: senders retry for days. Outgoing mail waits in the queue (two days at most).
1. Is the mail VM itself fine? From the mothership, `module-manager test mailserver`: the local checks (F1 to F4, D) pass and the public path fails means the way in is broken.
2. Test the satellite and its tunnel.
   ```bash
   module-manager test satellite
   ```
   Verify: it names the failing part (the server, the tunnel, the forwards, the outbound rule).
3. If the server answers, apply the declaration again:
   ```bash
   module-manager update satellite
   ```
   Verify: the satellite test passes. If the server does not answer, look at the provider's console (the server stopped, an unpaid invoice, the address changed) before anything else.
4. When the server is lost for good, or compromised, or its address changed, go to runbook 5.
5. After it is back: `lib/dns-records.sh check mailserver` and `module-manager test mailserver`. Verify: all pass; the queue empties by itself within the hour (`postqueue -p`).

## 13. The mail name does not work from inside the site
- **Drilled:** no
- **When to use this:** mail programs inside the site cannot reach `mail.<mailDomain>`, test F22 fails, or the nodes' alert relay reports a certificate it cannot verify.
- **What this does not cover:** a mail name that fails from outside (runbook 5 and 12).

Inside the site, `mail.<mailDomain>` must lead to the mail VM, not to the public address. The module sets `natDomain` for this on each update (TAPPaaS issue #964); it needs a platform release that knows the field. Mail programs reach the VM through an opening for each client zone.
1. Find the failing part.
   ```bash
   module-manager test mailserver
   module-manager fields mailserver | grep natDomain
   ```
   Verify: F22 says the name does not lead to the mail server; the second command shows whether this platform release knows the field.
2. Apply the declaration again. It sets `natDomain` and the openings.
   ```bash
   module-manager update mailserver
   ```
   Verify: "inside name of the mail server: mail.<mailDomain>" and "inside openings to the mail server: ...". If it says that a zone gets no opening, it prints the command that allows it: `network-manager modify <mail-zone> --set pinhole-allowed-from=<current list>,<zone>`. Run it, then update again.
3. Until it works, mail programs in a zone without an opening use the public address; the nodes' alert relay uses the internal name `<vmname>.<zone>.internal` with TLS but without certificate verification. Nothing is lost.

## 14. DMARC and TLS reports show failures
- **Drilled:** no
- **When to use this:** aggregate DMARC reports or TLS reports (TLS-RPT) arrive at `postmaster@<mailDomain>` and show mail failing SPF, DKIM or TLS, or receivers report that they could not deliver over a verified connection.
- **What this does not cover:** reading a single bounce (runbook 10); blocklists (runbook 7).

Reports go to `postmaster@<mailDomain>`. That address exists only when `postmasterTarget` is set: set it first (`./set-field.sh postmasterTarget <address>`, then update), or you never see them.
1. Compare DNS and server.
   ```bash
   lib/dns-records.sh check mailserver
   ```
   Verify: every line shows a check mark. A failed line is the cause: runbook 6A (DKIM), 6B (TLSA), 5 (address and reverse DNS).
2. For a DMARC failure, find the source address in the report. If it is your server, the DKIM or SPF record is wrong (step 1). If it is another sender of your domain (a newsletter service, a web server), it is not allowed to send for the domain: add it to your SPF record at the DNS host, or have it stop. If it is a stranger, the policy `quarantine` (or `reject`) does its job.
3. For a TLS failure, run `module-manager test mailserver`: F4 (certificate), F9 (records, TLSA) and the MTA-STS policy at `https://mta-sts.<mailDomain>/.well-known/mta-sts.txt`. A certificate near expiry: runbook 8.
4. Tighten `dmarcPolicy` or `mtaStsMode` only after a week of clean reports (`./set-field.sh dmarcPolicy reject`, then `lib/dns-records.sh publish mailserver`).

## 15. Taking the module out of service
- **Drilled:** no
- **When to use this:** the site stops running this mail server.
- **What this does not cover:** moving the mail to another server (copy the mailboxes first, for example with `imapsync`; the module has no export).

`module-manager delete mailserver` removes the VM and its config only. Everything else stays and is cleaned by hand. Do the steps in this order.

1. Tell users, and let them copy what they need. Write down the date.
2. Take away the webmail's login and Nextcloud's mail settings **before** the delete: afterwards no update can reach them.
   ```bash
   ./set-field.sh webmailLogin false
   module-manager update mailserver
   ```
   Verify: "webmail: nextcloud no longer has its own login". Mail stays on the server; the accounts the Mail app made are deleted.
3. If `relaySiteNotices` was on, give each Proxmox node its own mail setup back **before** the mail server goes: after the delete, their alert mail goes to a server that is gone. On each node (as root, over ssh) the original is kept:
   ```bash
   ssh root@<node>.mgmt.internal 'cp -p /etc/postfix/main.cf.before-site-relay /etc/postfix/main.cf && rm -f /etc/postfix/sasl_passwd /etc/postfix/sasl_passwd.db /etc/postfix/sender_canonical && systemctl reload postfix'
   ```
   Verify: send a test notice (`INSTALL.md`); it is sent from the node. (Not run by the authors: check `postconf relayhost` on a node first.) Setting `relaySiteNotices` to false alone does not undo this.
4. Delete the module.
   ```bash
   module-manager delete mailserver
   ```
   Verify: the VM is gone from `module-manager list`.
5. Clean up what stays behind.

   | What | How |
   |---|---|
   | DNS records of the mail domain | `lib/dns-records.sh print mailserver` lists them (run it **before** the delete, as it reads the VM); remove them at the DNS host, the old DKIM selectors too |
   | Authentik objects: group `mail-users`, bind flow and stages, LDAP provider and application, role, outpost, service accounts `<instance>-bind` and `site-notify` with their tokens | Remove in Authentik's admin interface; nothing is removed for you |
   | The MTA-STS proxy route | Gone with the config; check the site's proxy for `mta-sts.<mailDomain>` |
   | `~/secrets/mailserver-dns.env`, `~/secrets/mailserver-acme-dns.env` | Delete the files on the mothership, and the tokens at the DNS host |
   | Reverse DNS and the satellite's mail role | In the provider's panel; take `mail-relay` out of the satellite's roles or `mailserver` out of `mailRelay.modules` |
   | Backups | They age out (five weeks). `backup-manager purge mailserver` erases them now |
   | Nextcloud's own copies | Mail cache of the users who used the Mail app (runbook 3) |

6. Record what you removed and when.
