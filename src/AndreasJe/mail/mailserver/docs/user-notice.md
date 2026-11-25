# Mail service: what you need to know

Replace every `<placeholder>` before you hand this out, and pick one option wherever it shows `a | b`. Delete the wording about a rented server where the site has no satellite.

## What this is

`<organisation>` runs a mail service for `<who may use it>`. Your address is `<your-username>@<mailDomain>`. The server is `mail.<mailDomain>` and it runs on `<where it is: site name and country>`. The administrators of `<organisation>` operate it. Public mail ports are reached through `<direct connection | a rented server at provider-name in country>`, which passes mail on and stores none.

## How to log in

You log in with an app password, never with your normal account password. Your normal password does not work for mail.

1. Ask `<contact>` for an app password, or create one yourself in `<where users make app passwords>`. Give it a label for the device, for example `mail-phone`.
2. The password is shown once. Copy it into your mail program straight away.
3. Use one app password per device. Do not share one between devices or people.
4. In your mail program:

   | Setting | Value |
   |---|---|
   | Username | `<your-username>@<mailDomain>` (your username alone also works) |
   | Password | The app password |
   | Incoming (IMAP) | `mail.<mailDomain>`, port 993, SSL/TLS |
   | Outgoing (SMTP) | `mail.<mailDomain>`, port 465 SSL/TLS, or port 587 with STARTTLS |

5. App passwords expire after `<180 days>`. Ask for a new one before then.

If you lose a device, tell `<contact>` at once. We revoke that device's app password and end its sessions. Your other devices keep working after they reconnect.

Mail login is one factor: whoever has your app password can read and send your mail. Keep it secret, and do not put it in a note or a message.

Webmail is `<at url | not available>`. `<account ready on sign-in: sign in there as you do for our other services and open Mail; your mail account is ready, with no app password. Filters and the automatic reply for absences are in the account's settings | add the account yourself: in the Mail app, use your address, an app password and the server settings above | webmail is not available>`.

## Where your mail is stored

- On a server at `<location>`, in `<country>`. Other copies exist only in the backups and snapshots described below.
- The server's disk is `<not encrypted | encrypted>`. Do not use this service for highly sensitive mail until `<condition>`.
- Daily backups are kept for five weeks, then deleted. They stay at the same place. There is `<no | an>` off-site copy.
- If you leave or ask for your mailbox to be deleted, we delete it from the server within `<period>`. We cannot remove one mailbox from a backup or from a snapshot taken before a software update. Backups age out within five weeks after deletion. The site keeps a fixed number of snapshots, not by age, so a snapshot can hold your mailbox longer.
- Server logs hold addresses of senders and recipients and the network addresses of devices. We keep them for `<log retention; 30 days unless the site changed it>`.
- Alert messages to the administrators can contain the network address of a device that failed to log in.

## Who can access your mail

The administrators of the mail server, `<names or role>`, can technically read every mailbox. Where we offer webmail, this includes the administrators of that service, because it opens your mailbox for you when you have signed in. They do not read your mail without `<a reason such as a legal duty, a security incident or your request>`, and they record each access in `<where>`.

Messages you send and receive also pass through other mail servers, and other people keep their own copies.

## What is scanned

- Incoming and outgoing mail is checked automatically for spam `<and viruses | (virus scanning is off on this server)>`. This is done by machine. No person reads your mail for it.
- Attachments of dangerous types (for example `.exe`, `.js`, `.scr`) are refused.
- Mail that looks forged or is flagged as spam may go to your Junk folder or be refused.

## Limits

- Largest message: `<20 MB>`. Other servers may refuse messages that are smaller than this.
- Mailbox size: `<5 GB>`.
- Sending: up to `<200>` messages an hour. After that, the rest wait.
- Do not send newsletters or bulk mail. Do not auto-forward your mail to outside mailboxes.

## Things to know

- Mail to Gmail, Outlook and some company addresses may land in the recipient's spam folder at first, until they have marked it as wanted or replied once. For important mail, confirm another way.
- No bounce message does not prove the mail reached an inbox.
- If the server is offline, incoming mail is usually delayed, not lost. Senders try again for several days.
- During maintenance or a fault you may not be able to log in. Status is posted at `<where>`.

## Contact

- Questions, app passwords, lost devices, suspected misuse: `<contact name>`, `<contact address or phone>`, `<hours>`.
- Security incident or suspected breach: `<security contact>`, at any time.
- Data-protection questions (access to your data, erasure): `<data-protection contact>`.
