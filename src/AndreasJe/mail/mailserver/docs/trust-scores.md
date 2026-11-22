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
| Us → Gmail, Microsoft 365 | A real mail out | **Refused** (550 5.7.1) while the address was on the Spamhaus PBL; to be repeated now that it is removed |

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

## What holds the score back

| Gap | Whose | Fixed by |
|---|---|---|
| DMARC, TLS-RPT, SRV, CAA records | DNS host (Dynu free plan) | A domain of our own on a DNS host without the limit |
| DNSSEC and DANE | DNS host | The same, with a host that signs the zone |
| `_domainkey` existence check | DNS host | The same |
| Shared-suffix reputation | Domain | A domain of our own |
| Outbound mail refused by Gmail and Microsoft | Address (Spamhaus PBL) | Removed 22 November; the large receivers follow with a delay |
| IPv6 | Design | Not planned: the satellite carries mail over IPv4 |
| OCSP stapling | Module | Could be added; low value since Let's Encrypt is ending OCSP |

With a registered domain on a DNSSEC-signing host, the internet.nl categories DNSSEC, DANE,
DMARC and DKIM would pass, leaving IPv6 and the provider's RPKI as the only gaps.

## Not measured yet

- Inbox placement at Gmail and Microsoft for mail we send (waits on the PBL removal spreading).
- Throughput and load: Postfix `smtp-source`, Dovecot `imaptest`.
- An open-relay and abuse scan from outside (the module's own tests cover relay, sender
  spoofing and submission without login from the site).
- Sender reputation over time: Google Postmaster Tools and Microsoft SNDS need a domain of
  our own and real volume.

## Run them again

```bash
./test.sh mailserver                                   # the module's own 54 checks
lib/preflight.sh <mail-domain> <public-ipv4>           # blocklists, reverse DNS, port 25
nix run nixpkgs#testssl -- mail.<mail-domain>:993      # TLS grade
```

- mail-tester.com: open the site, send a mail from a mailbox on the server to the address it shows.
- Port25 and MXToolbox: send a mail to `check-auth@verifier.port25.com` and
  `ping@tools.mxtoolbox.com`; the reports arrive as replies.
- internet.nl: `https://internet.nl/mail/<mail-domain>/`.
