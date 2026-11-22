# Trust scores

How outside testers rate the mail server. Measured on the pilot setup, 22 November 2026:
the `mailserver` module at home, public through a `mail-relay` satellite (netcup VPS,
`62.83.135.77`), mail domain `okayokayokay.gleeze.com` (a free Dynu name).

## Summary

| Tester | What it rates | Result |
|---|---|---|
| mail-tester.com | A mail we send: authentication, content, blocklists | **10 / 10** |
| Port25 verifier | SPF, DKIM and reverse DNS of a mail we send | **All pass** |
| MXToolbox deliverability | SPF, DKIM, DMARC of a mail we send | **All pass** |
| testssl.sh, port 993 | TLS of the IMAP service | **A+** (96 / 100) |
| testssl.sh, port 587 | TLS of submission | Same protocols and ciphers as 993; the tool caps every STARTTLS service at "T" |
| internet.nl mail test | Modern standards: IPv6, DNSSEC, DMARC/DKIM/SPF, STARTTLS/DANE, RPKI | **47 %** |
| Gmail → us | A real mail in | Delivered to the inbox, encrypted; sender's SPF, DKIM, DMARC pass |
| Microsoft 365 → us | A real mail in | Delivered to the inbox, encrypted; sender's SPF, DKIM, DMARC pass |
| Us → Microsoft 365 | A real mail out | **Accepted** once the address was off the Spamhaus PBL (refused with 550 5.7.1 before) |
| Us → Gmail | A real mail out | **Still refused** hours after the removal: "the IP you're using is not authorized to send email directly" |
| Abuse probe from outside | Relay tricks, address harvesting, login on port 25 | **All refused** (8 relay variants, VRFY, EXPN, AUTH) |
| Load: mail intake | 300 messages, 10 parallel sessions | **30 messages per second**, none lost |
| Load: IMAP logins | 8 clients logging in continuously | **1.4 logins per second**; a login takes 1.3 s alone, 5.5 s under that load |

The server itself scores at the top. Every point lost is in what surrounds it: the
free domain's DNS host and the rented address.

## What each tester found

### mail-tester.com: 10 / 10

- SpamAssassin: clean (0.2; DKIM valid for the author's domain, SPF pass).
- SPF: `62.83.135.77` is authorized (`v=spf1 mx ~all`).
- DKIM: valid, 2048-bit key.
- Reverse DNS: the address, the HELO name and `mail.okayokayokay.gleeze.com` agree.
- MX and A records: in place.
- Blocklists: not listed on any of 20, including Spamhaus SBL, XBL, PBL and Barracuda.
- Remarks: no DMARC record of our own (the parent `gleeze.com` publishes
  `p=reject; sp=reject`); the test mail had no HTML part and no List-Unsubscribe header,
  which only matter for newsletters.

### Port25 verifier and MXToolbox

Both answer a mail with a report. Port25: SPF pass, reverse DNS ("iprev") pass, DKIM pass.
MXToolbox: SPF, DKIM and DMARC shown as passing.

### testssl.sh

- TLS 1.2 and 1.3 only; SSLv2, SSLv3, TLS 1.0 and 1.1 are not offered.
- Forward secrecy with AEAD ciphers; ECDSA certificate from Let's Encrypt, chain of trust OK,
  in Certificate Transparency.
- No known vulnerability found (Heartbleed, ROBOT, POODLE, BEAST, LOGJAM and the rest).
- Not offered: OCSP stapling, and no CAA record in DNS.

### internet.nl: 47 %

| Category | Result | Why |
|---|---|---|
| STARTTLS quality | 14 of 14 checks pass | TLS version, ciphers, key exchange, certificate. Tested on port 25 from the internet |
| DANE | Fails | Needs a DNSSEC-signed zone; the DNS host does not sign |
| DNSSEC | Fails | Same |
| DMARC | Fails | The DNS host's free plan refuses the record (four records at most) |
| DKIM | Fails its existence check | The DNS host answers "no such name" for `_domainkey`; the key itself is published and every other tester validates it |
| SPF | Passes | |
| IPv6 for the mail server | Fails | By design: mail runs over IPv4 only |
| CAA | Recommended | The DNS host offers CAA on paid plans only |
| RPKI | Partly fails | Route announcements of the address's and the DNS host's networks; not ours to set |

### Abuse probe from outside

Run from the satellite through the tunnel to port 25, as another mail server arrives.

| Probe | Answer |
|---|---|
| Relay to an outside address: plain, percent hack, double-at, source route, bang path, quoted address, our own domain as sender, null sender | All `554 5.7.1 Relay access denied` |
| Mail to an unknown mailbox | `550 5.1.1`, refused during SMTP |
| Mail to a real mailbox and to postmaster | Accepted |
| `VRFY`, `EXPN` (address harvesting) | Disabled |
| `AUTH` on port 25 | Not offered; login exists only on 465 and 587 |
| STARTTLS on port 25 | Offered |

Postfix trusts only itself (`mynetworks` is loopback and the VM's own address); the
tunnel and the satellite are outside it.

### Load

Measured with `tests/load.py` from the mothership against the mail VM (2 cores, 4 GB,
ClamAV on).

**Mail intake.** 300 messages of 10 KB over 10 parallel sessions on port 25: all accepted in
10 seconds, 30 messages per second, every one scanned by Rspamd and ClamAV. Median time per
message 0.2 s, 95th percentile 0.5 s. The VM stayed at a load of 0.9 with 2 GB free. All
300 were to one mailbox, and Dovecot allows 10 parallel deliveries per mailbox: 25 got
"try again later" and arrived on Postfix's next attempt. None was lost.

**IMAP logins.** Each login is checked with Authentik (an app password, no cache). One
client alone: 1.3 s per login. Eight clients logging in continuously: 1.4 logins per second
in total, 5.5 s each. The mail VM is idle meanwhile; Authentik is the limit — the identity
VM (2 cores, 1.8 GB) runs at full load. Open sessions are not affected: a mail client that
keeps its connection (IMAP IDLE) logs in rarely.

## What holds the score back

| Gap | Whose | Fixed by |
|---|---|---|
| DMARC, TLS-RPT, SRV, CAA records | DNS host (Dynu free plan) | A domain of our own on a DNS host without the limit |
| DNSSEC and DANE | DNS host | The same, with a host that signs the zone |
| `_domainkey` existence check | DNS host | The same |
| Shared-suffix reputation | Domain | A domain of our own |
| Outbound mail refused by Gmail | Address: Gmail's own view of the range, which followed the Spamhaus PBL | PBL entry removed 22 November; Microsoft accepted within hours, Gmail not yet |
| Login speed under load (1.4 logins/s) | Design: every login asks Authentik | A short Dovecot login cache (minutes), or more memory and cores for the identity VM |
| IPv6 | Design | Not planned: the satellite carries mail over IPv4 |
| OCSP stapling | Module | Could be added; low value since Let's Encrypt is ending OCSP |

With a registered domain on a DNSSEC-signing host, the internet.nl categories DNSSEC, DANE,
DMARC and DKIM would pass, leaving IPv6 and the provider's RPKI as the only gaps.

## Not measured yet

- Inbox or spam folder at Gmail and Microsoft for mail we send (Gmail still refuses; the
  Microsoft reply was accepted, its placement is to be read in the mailbox).
- Sender reputation over time: Google Postmaster Tools and Microsoft SNDS need a domain of
  our own and real volume.
- Large messages and many mailboxes at once (the intake run used one mailbox and 10 KB mails).

## Run them again

```bash
./test.sh mailserver                                   # the module's own 54 checks
tests/load.py smtp --host <vm> --to <mailbox>          # intake: messages per second
tests/load.py imap --host <vm> --user <u> --password-file <f>   # logins per second
lib/preflight.sh <mail-domain> <public-ipv4>           # blocklists, reverse DNS, port 25
nix run nixpkgs#testssl -- mail.<mail-domain>:993      # TLS grade
```

- mail-tester.com: open the site, send a mail from a mailbox on the server to the address it shows.
- Port25 and MXToolbox: send a mail to `check-auth@verifier.port25.com` and
  `ping@tools.mxtoolbox.com`; the reports arrive as replies.
- internet.nl: `https://internet.nl/mail/<mail-domain>/`.
