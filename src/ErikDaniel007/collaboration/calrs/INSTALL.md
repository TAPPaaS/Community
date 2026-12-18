# calrs — Installation

Primary audience: TAPPaaS admin.

## Prerequisites

1. The proxy, identity and backup modules are installed on the site.
2. A public DNS name for the booking page, set as `proxyDomain` in the module config.

> To deviate from the defaults in `./calrs.json` (target node, storage,
> zone/VLAN, sizing), copy the json to `/home/tappaas/config` and edit it
> before installing.

## Install

    module-manager add calrs

## Post-install

The module starts calrs with the database and the encryption key in `/var/lib/calrs`. The next steps are not automated yet:

1. Sign-in with the identity provider (OIDC) and the SMTP settings: not done by this module yet.
2. Add the calendars (Microsoft 365, outlook.com, CalDAV) in the calrs admin UI.
3. Back up the whole of `/var/lib/calrs`: the database `calrs.db` and the key `secret.key`. Without the key, the stored calendar passwords cannot be read.

## Verification

    module-manager test calrs

| Check | Expected |
|-------|----------|
| Open `https://<proxyDomain>/` | The calrs page loads over HTTPS |

## Troubleshooting

**The page does not load, or the redirect after sign-in is wrong**
`CALRS_BASE_URL` comes from `proxyDomain`. Check that it is set and that the proxy route exists.

**The container does not start**
On the VM: `journalctl -u podman-calrs`. Check that `/var/lib/calrs` is owned by user `calrs` (uid 970).
