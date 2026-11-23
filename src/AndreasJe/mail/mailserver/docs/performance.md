# Performance, and what it costs

The module's defaults are the secure choice. Every setting here that makes it faster
or lighter takes something away, and this page says what. The numbers were measured on
22 November 2026 on a barebones setup ("Test setup" at the end), so they are a floor:
`tests/load.py` repeats them on yours.

## The baseline

| | Measured |
|---|---|
| Mail intake | 30 messages per second (10 parallel senders, 10 KB each), every one scanned by Rspamd and ClamAV |
| One login | 1.3 s |
| Logins under load | 1.4 per second in total, 5.5 s each, with 8 clients logging in continuously |
| Memory | ClamAV holds about 1 GB; the rest of the mail stack stays under 1 GB |

Intake has headroom. Logins are the narrow place, because every login is checked with
Authentik and nothing is remembered.

## What each resource affects

| Resource | What it decides | When it is short |
|---|---|---|
| Memory of the mail VM | Whether ClamAV fits: it keeps its signatures in memory, about 1 GB. Postfix, Dovecot, Rspamd, Redis and the outpost together need under 1 GB | ClamAV is killed or the VM swaps. 4 GB with scanning, 2 GB without |
| Cores of the mail VM | Mail intake: spam and virus scanning, and TLS. 30 messages per second used less than one core | The queue grows while mail arrives |
| Disk of the mail VM | Mailboxes: users × quota, plus 30 %, plus 10 GB for the system | Test F11 fails above 80 % |
| Cores and memory of the identity VM | The login rate. Every login is checked with Authentik, so logins per second are Authentik's, not the mail server's | A login takes seconds under load while the mail VM idles |
| The satellite | Nothing measurable: it forwards packets and holds no mail. The smallest server class is enough | |
| The site's upload speed | How fast large mail leaves and how fast clients fetch it | |

## Settings that trade security for speed or memory

| Field | Default | Loosened | You gain | You give up |
|---|---|---|---|---|
| `loginCacheSeconds` | `0` | `120` | Logins 40 times faster, almost no load on Authentik | A revoked app password, or a user removed from the mail group, keeps working for up to that long |
| `virusScanning` | `true` | `false` | 1 GB of memory | Malware scanning; attachment-type blocking stays |
| `smtpLimits` | `true` | `false` | Bulk mail from one address is not slowed | The brake on password guessing and floods |
| `sendLimitPerHour` | `200` | higher, or `0` | Newsletters and bulk sending by one user | The cap on what a stolen app password can send |
| `dmarcPolicy` | `quarantine` | `none` | Nothing in speed: mail from other, unsigned senders of your domain is no longer junked | Protection against forged mail in your name |
| `authBackend` | `ldap` | `local` | No Authentik needed, for a bring-up | Real accounts: two generated test accounts instead, and publishing is refused |

Set a field in `/home/tappaas/config/<instance>.json` and run
`module-manager update <instance>`.

### Login cache (`loginCacheSeconds`)

Dovecot can remember a login that succeeded and not ask Authentik again for a while.

| | No cache (default) | 120 seconds |
|---|---|---|
| One login | 1.3 s | 0.03 s |
| 8 clients logging in continuously | 1.4 logins per second | 54 logins per second |
| Revoked app password | Stops at once | Works up to 2 more minutes |
| User removed from the mail group | Login stops at once | Login works up to 2 more minutes |
| Wrong password | Always checked | Always checked: failures are never cached |

Who needs it: many users, or mail apps that open a new connection for every sync. Who does
not: a few users with clients that keep their connection open (IMAP IDLE), which log in
rarely.

If you turn it on:

- Keep it short. The value is the longest a revoked credential survives.
- For a lost device or a leaver, run `./revoke-sessions.sh <address>`: it ends the open
  sessions and clears that user's cached login at once.
- The module's test D5 then waits the cache out and checks that access stops after it.

### Virus scanning (`virusScanning`)

ClamAV keeps its signatures in memory, about 1 GB, which is why the module's default is
4 GB. Without it 2 GB is enough (`--memory 2048`). What stays: attachment types that have
no business in mail (`.exe`, `.js`, `.scr` and the like) are refused outright, and Rspamd's
own checks run. What goes: detection of known malware inside allowed file types, such as
a document with a malicious macro.

### Connection and login limits (`smtpLimits`)

Per client address and minute: 60 connections, 120 messages, 20 login attempts. A normal
sender never meets them. A system that delivers bulk mail from one address does: a
newsletter service, a migration tool, a monitoring system. It is told to try again later
and loses nothing, but it is slowed to 2 messages per second. The intake figure above
was measured before these limits existed; from one address they now cap it.

Lifting them removes what slows password guessing on 465, 587 and 993 and a flood on 25.
A site that needs bulk intake from one known address is better served by raising the
limits in `mailserver.nix` for that purpose than by switching them off.

### Sending limit (`sendLimitPerHour`)

One logged-in user may send 200 messages an hour; the rest is deferred, not lost. It
exists for the day an app password is stolen: the thief sends one burst, not a campaign,
and the address does not end up on blocklists. Raise it for a user who really sends more.
`0` removes it.

## Settings that cost nothing in security

| What | Effect |
|---|---|
| More memory and cores for the identity VM | The login rate is Authentik's, not the mail server's: under continuous logins the identity VM runs at full load while the mail VM idles. This is the first thing to raise. How far it scales was not measured |
| Mail clients that keep their connection | A client using IMAP IDLE logs in once and stays; it never feels the login time |
| More cores for the mail VM | Intake at 30 messages per second used less than one core |
| `mailQuota` | Disk only: users × quota, plus 30 %, plus 10 GB for the system |

## What is fixed, and why

| Limit | Value | Why it is not a field |
|---|---|---|
| TLS versions | 1.2 and 1.3 only | A client that needs TLS 1.0 or 1.1 cannot connect. There is no option to allow it: those versions are broken |
| Parallel deliveries into one mailbox | 10 (Dovecot) | More arrive as "try again later" and are delivered on the next attempt. Seen only when hundreds of mails go to one mailbox at once |
| Message size | 20 MB | Larger messages cost memory, disk and scan time on every hop; other servers refuse them anyway |
| New mail-group members | Seen within 5 minutes | The outpost refreshes its view of the directory every 5 minutes. Asking Authentik for every lookup instead would make each delivery as slow as a login |
| Logins by password | App passwords only | The account password is never accepted, whatever is configured here |

## Reading the load test

```bash
tests/load.py smtp --host <vm> --to <mailbox> -n 300 -c 10      # intake
tests/load.py imap --host <vm> --user <user> --password-file <f> -c 8 --seconds 60
```

- Run the intake test from an address in the module's own network or with `smtpLimits`
  off, or it measures the limit, not the server.
- All test mail goes to one mailbox, so some of it is deferred by the 10-deliveries limit
  and arrives a few minutes later. None is lost; `postqueue -f` on the VM hurries it.
- Every message carries `Subject: loadtest <run-id>`; remove them with
  `doveadm expunge -u <user> mailbox INBOX header Subject loadtest`.

## Test setup: a barebones site

Everything in this module was built and measured on a deliberately small setup. If it
holds there, a normal site has room to spare.

**The TAPPaaS site**

| Part | Size |
|---|---|
| Nodes | Two small desktop-class machines with 16 GB of memory each, of different CPU generations (six cores and four cores) |
| Mail VM | 2 cores, 4 GB, with ClamAV on |
| Identity VM (Authentik) | 2 cores, under 2 GB |
| Other modules | Suspended during the tests, to make room |
| Connection | A consumer line whose provider blocks outbound port 25 |

**The satellite**

| Part | Size |
|---|---|
| Server | An entry-level rented VPS: 2 virtual cores, 4 GB of memory, Debian 13 |
| Role | `mail-relay`: forwards the four mail ports through a WireGuard tunnel and carries outbound port 25 |
| Address | One IPv4 address that had no sending history, and was on a policy blocklist when rented |

**What that means for the figures**

- Mail intake and the outside ratings (`trust-scores.md`) do not depend on the size of the
  site: the satellite and the mail VM both had headroom.
- The login rate is the one figure the small setup caps, through the identity VM. Expect
  more with more cores and memory there.
- The VM uses a portable CPU model (`x86-64-v3`), so HA can restart it on a node with a
  different CPU.
- Deliverability is a property of the domain and the address, not of the hardware: a new
  address starts with no reputation whatever the server's size.

