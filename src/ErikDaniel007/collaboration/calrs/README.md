# calrs

Primary audience: anyone who wants guests to book time with them without sending mails back and forth.

A self-hosted booking page. A guest opens your public link, picks a free slot, and gets an invite. calrs checks your calendars for busy time, so a slot that is taken in any connected calendar is not offered.

## What you get

| Capability | Access from | How |
|------------|-------------|-----|
| Booking pages, one per event type | home, work, mgmt, netbird | `https://<proxyDomain>/` through the platform proxy |
| Admin and dashboard | home, work, mgmt, netbird | sign in with the site's identity provider (OIDC) |
| Busy-time check over several calendars | the admin UI | CalDAV and Microsoft 365 (Graph), set up per calendar |

## What is not included

- Public access from the internet. The proxy allows internal zones only for now; adding `internet` to `proxyAllowedZones` makes the booking pages public.
- A unique video room per booking. Event types carry a static link (Teams, Zoom).
- Outgoing mail. SMTP is not set up by this module yet.
- Proton calendars. Proton has no CalDAV.

## Requirements

- A free `vmid` (default 355) and a zone (default `srvWork`).
- The site's proxy, identity provider and backup modules.
- The module runs one pinned container image, `ghcr.io/olivierlambert/calrs:2.0.0`, pulled from ghcr.io. The digest is in `calrs.nix`.

## Alternatives considered

- Tymeslot — near tie on score; calrs wins on API/MCP, one binary and no CLA. Tymeslot is the fallback if calrs fails the pilot.
- A Nix build of the calrs binary — needs its own `cargoHash` and upkeep at every release, with no gain here.

## Dependencies

| Depends on | Purpose |
|------------|---------|
| `cluster:vm` | The VM |
| `templates:nixos` | The NixOS image |
| `backup:vm` | VM backup |
| `network:proxy` | Public route with TLS |
| `network:rules` | Firewall rules |
| `identity:identity` | Sign-in for the admin side |

For installation steps see [INSTALL.md](./INSTALL.md).
