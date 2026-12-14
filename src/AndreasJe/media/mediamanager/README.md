# MediaManager

Primary audience: a household that runs Jellyfin on TAPPaaS and wants new films, series and
music to arrive in its library by themselves.

The media automation stack in one VM: qBittorrent, Sonarr, Radarr, Lidarr, Prowlarr, Bazarr,
Seerr and Unpackerr, connected to each other and to Jellyfin automatically. The admin UIs sit
behind Authentik; Seerr, the household's request page, uses its own Jellyfin login.

Status: Development. Installed and tested on a TAPPaaS 2.2 site; `test.sh` covers access,
wiring, storage, tiles and the optional VPN.

## What you get

| App | Address | Does | Who |
|-----|---------|------|-----|
| qBittorrent | `https://mediamanager.<domain>` | Downloads into `/data/downloads/<category>` | admins |
| Sonarr | `https://sonarr.<domain>` | Series: finds, downloads, hardlinks into `/data/jellyfin/TV` | admins |
| Radarr | `https://radarr.<domain>` | Films into `/data/jellyfin/Movies` | admins |
| Lidarr | `https://lidarr.<domain>` | Music into `/data/jellyfin/Music` | admins |
| Prowlarr | `https://prowlarr.<domain>` | Indexers, synced to Sonarr, Radarr and Lidarr | admins |
| Bazarr | `https://bazarr.<domain>` | Subtitles for what Sonarr and Radarr import | admins |
| Seerr | `https://seerr.<domain>` | Requests ("I want this series") for the household | anyone with a Jellyfin or Seerr login |
| Unpackerr | (no UI) | Extracts packed (RAR) releases so Sonarr, Radarr and Lidarr can import them | — |

*Admins* are members of the Authentik group `mediamanager-admins`, from the site's own
networks only (client and management zones, NetBird). One Authentik login covers all admin
addresses. Seerr has no Authentik gate, see [Access](#access). Each app has a tile in Authentik's app list (group "Media", with the app's own
logo from `icons/`) shown only to the people who may open it. The logos belong to their
projects.

## How it is meant to be used

The stack has one way in for wishes and one way out to the screen. Everything in between
runs by itself.

```mermaid
graph LR
    ask["Seerr<br/>household asks"] --> arr["Sonarr / Radarr / Lidarr<br/>pick a release"]
    arr --> qbt["qBittorrent<br/>downloads into /data/downloads/&lt;category&gt;"]
    qbt --> arr2["Sonarr / Radarr / Lidarr<br/>hardlink into /data/jellyfin, rename"]
    arr2 --> jf["Jellyfin<br/>rescans, the title appears"]
    arr2 -.-> bz["Bazarr<br/>subtitles"]
```

| Who | Uses | For |
|---|---|---|
| Everyone in the household | **Jellyfin** (apps on TV, phone, tablet; browser) | Watching. Works at home and from the internet |
| Everyone in the household | **Seerr** (browser, or "Add to Home Screen" on a phone or tablet) | Asking for a film or series, and seeing when it is there |
| Admins | **Sonarr, Radarr, Lidarr** | Anything Seerr does not cover: music, a specific release, quality, fixing a failed import |
| Admins | **Prowlarr** | Adding and repairing indexers. Not for downloading |
| Admins | **qBittorrent** | Watching progress and seeding. Not for adding downloads |
| Admins | **Bazarr** | Subtitle languages |

Rules that keep the library tidy:

- **Add through Seerr, or Sonarr/Radarr/Lidarr, not qBittorrent.** A torrent added in
  qBittorrent by hand is unknown to the *arr apps: it is not renamed, not imported and not
  upgraded. Never point a qBittorrent save path into `/data/jellyfin`; that is the library,
  and the apps alone write there.
- **Search for a release in Sonarr or Radarr (Interactive Search), not in Prowlarr.** A grab
  in Prowlarr does reach qBittorrent in the right category, but the app only imports what it
  knows it is waiting for.
- **Seerr asks for a title, not a release.** It shows no releases; Sonarr or Radarr picks the
  best one the profile accepts. An admin sees every release, the rejected ones with their
  reason, in the app's Interactive Search, and can grab a rejected one there on purpose.
- **Only UHD DV keeps cams out.** Radarr's own profiles "Any" and "SD" allow CAM, TELESYNC
  and the like; delete them, or remove those qualities, if nobody should ever get one. In
  Seerr, leave "Advanced Requests" off for the household: it lets a requester pick the
  profile.
- **Keep finished torrents seeding.** The library holds a hardlink, so seeding costs no
  space. On private trackers the seed ratio and time per indexer in Prowlarr decide when the
  *arr apps may remove a torrent.
- **Admin UIs are for the site's own networks.** From outside, an admin opens them through
  NetBird. An iPad on home Wi-Fi or NetBird can use the whole stack. On the internet it
  reaches only Jellyfin and Seerr.

## Design

```mermaid
graph LR
    client["browser"] -->|https| caddy["Caddy on the firewall<br/>(TLS, forward-auth on mediamanager.&lt;domain&gt;)"]
    caddy -->|"http :8080, X-Forwarded-For"| nginx
    subgraph vm["mediamanager VM (zone: media)"]
        nginx["nginx :8080<br/>routes by host name"] -->|"is this person allowed?"| oauth2["oauth2-proxy<br/>(Authentik OIDC)"]
        nginx --> apps["qBittorrent, Sonarr, Radarr, Lidarr,<br/>Prowlarr, Bazarr, Seerr<br/>(127.0.0.1 only)"]
        wire["mediamanager-wire<br/>(connects the apps)"] -.-> apps
    end
    apps -->|NFS| share["share 'media'<br/>/data"]
    jellyfin["Jellyfin (zone: media)"] -->|"NFS, subdir jellyfin"| share
    apps -.->|"library refresh"| jellyfin
```

- **One VM, one door.** Every app listens on `127.0.0.1` only. nginx on port 8080 is the
  only open web port; it picks the app by host name and asks oauth2-proxy, on every request,
  whether the person has an Authentik session and the right group.
- **No logins in the apps.** qBittorrent trusts localhost, the *arr apps run with external
  authentication, Bazarr without; the gate in front of them decides. Seerr is the
  exception: no gate, its own sign-in.
- **One mount for downloads and library.** `/data` is the root of the NFS share `media`, so a
  finished download is hardlinked into the library: instant, no extra space, and qBittorrent
  keeps seeding.
- **Its own zone.** mediamanager handles untrusted input (an open torrent port, indexer
  sites, downloaded files), so it belongs in a dedicated zone with Jellyfin, away from the
  site's other services. See [INSTALL.md](INSTALL.md#1-a-dedicated-media-zone-recommended).
- **Connected automatically.** `mediamanager-wire` runs on every install and update; see
  [How the apps are connected](#how-the-apps-are-connected).
- **Kept current.** Each app comes from whichever of the release's nixpkgs and
  nixos-unstable has the newer version, decided at every update; see [Updates](#updates).

## Access

| | Who | From |
|---|---|---|
| Seerr | its own sign-in: a Jellyfin account, or a local Seerr account | the site's networks until Seerr is set up; then anywhere the proxy accepts (home, NetBird, internet) |
| qBittorrent, Sonarr, Radarr, Lidarr, Prowlarr, Bazarr | `mediamanager-admins` | the site's active client and management zones, NetBird and the admin overlay; anything else gets 403 |

- **Seerr decides for itself.** No Authentik in front: phones, tablets and "Add to Home
  Screen" keep Seerr's own session instead of an Authentik one that lapses every 4 hours.
  Seerr signs people in with their Jellyfin user name and password, or with a local Seerr
  account. Jellyfin accounts made by "Sign in with Authentik" have a random password, so
  such a person needs either a password set in Jellyfin or a local Seerr password (Seerr:
  Users > the person > Password). Seerr cannot sign in through Authentik itself.
- **Seerr's setup wizard is never public.** Until the first setup is finished, the
  wizard hands the owner account to whoever completes it, so Seerr answers the site's
  networks only. `mediamanager-wire` opens it (`/etc/mediamanager/seerr-public.conf`) once
  Seerr reports that it is set up.
- **Mobile apps, opt-in.** By default every admin app is behind Authentik, API included;
  the apps reach each other on localhost and need nothing else. A site that uses an app
  such as Helmarr lists the apps it needs, `"apiKeyAccess": ["radarr", "sonarr"]`: their
  `/api` then skips Authentik and the app's own API key (Settings > General) decides. The
  network check stays (home, mgmt, NetBird; from outside use NetBird). In the mobile app
  use the name with HTTPS and no port (`https://radarr.<domain>`). An API key is full
  control of its app, so list only what is needed; Prowlarr's key also opens the tracker
  accounts. qBittorrent and Bazarr have no login of their own and cannot be listed. Seerr
  works in such apps from anywhere.
- **Authentik decides who for the admin UIs.** oauth2-proxy checks an OIDC session from Authentik's
  `mediamanager` app (`identity:identity`) and the group per app. With an Authentik session
  already open this is an automatic redirect, no second login. The session cookie
  (`_mediamanager_auth`) covers all the module's subdomains and lives 4 hours.
- **nginx decides from where.** For the admin UIs it checks the client address Caddy
  reports. Caddy overwrites any `X-Forwarded-For` a client sends, and nginx believes the
  header only from the zone gateway, which is where Caddy connects from. The allowed
  networks are read from `zones.json` on every update.
- **No address is trusted for login.** A NetBird peer that reaches a VM directly arrives
  from the zone gateway too, because the routing peer masquerades; an address alone
  therefore never replaces the Authentik check.
- **Caddy's own gate** (`identity:accessControl`) covers `mediamanager.<domain>`; the
  platform does not put it on extra routes, so the subdomains rely on the gate in the VM.
- **Fail-closed.** Until `identity:identity` has written the OIDC client, oauth2-proxy does
  not start and nothing is served.
- **Admins:** `identity-manager user modify <user> --add-groups mediamanager-admins`.
  The household needs no Authentik group for Seerr; `users` shows them Seerr's tile.
  `akadmin` is in neither and sees no tiles.

## Choosing apps

Each app is enabled by its entry in `proxyRoutes`. The route list **is** the app selection:
remove `{"name": "lidarr", "port": 8080}` and the next update removes the route, Lidarr, its
tile and its links in Prowlarr. qBittorrent is always there. All routes point at port 8080.

## How the apps are connected

`mediamanager-wire` (`wire.nix`) runs on every install and update; `update.sh` shows its
output. It adds what is missing, corrects what it owns and removes the links of apps that
are no longer enabled:

- Sonarr, Radarr and Lidarr: qBittorrent as download client (categories `tv`, `movies`,
  `music`), the library root folders, hardlinks on.
- Sonarr and Radarr: a quality profile **UHD DV** with custom formats. 2160p first, 1080p
  as fallback, WEB and BluRay only (no remuxes, no cams). Within a resolution Dolby Vision
  with an HDR10 fallback scores highest, then HDR10+, HDR, DV without fallback (wrong
  colours on players without DV), SDR. 3D and cam/telesync releases are never taken, even
  when labelled WEB-DL; the tags count only after the year or episode, so titles such as
  "Piranha 3D" are still found. Upgrades continue until DV with HDR10. Created only when missing,
  by name: change scores or qualities in the apps freely. Seerr uses this profile.
  To allow 3D (or cams), set that format's score to 0 in the profile (Settings > Profiles >
  UHD DV); an update keeps it. Deleting the format does not work: the next update makes it
  again, with its -10000.
- Prowlarr: Sonarr, Radarr and Lidarr as applications, so indexers added in Prowlarr reach
  all of them; and qBittorrent as its own download client, with the indexer categories
  mapped to qBittorrent's (films to `movies`, series to `tv`, ...; anything else to
  `prowlarr`).
- Bazarr: linked to Sonarr and Radarr.
- Seerr: Sonarr and Radarr, once someone has done Seerr's first sign-in, with the UHD DV
  profile. Seerr trusts nginx's `X-Forwarded-For`, so its log names the visitor's address
  for every sign-in.
- Unpackerr: watches the queues of Sonarr, Radarr and Lidarr (configured at build time, runs
  whenever one of them is selected). It extracts a packed release next to the download,
  keeps the archive for seeding and deletes the extracted copy 5 minutes after the import;
  the library keeps its hardlink.
- Jellyfin, when it is installed and mounts the same share: Sonarr, Radarr and Lidarr ask it
  to rescan after every import, and Jellyfin gets a library for each of them (Shows,
  Movies, Music) if it has none on that folder yet. The Jellyfin API key this needs is
  made by `update.sh`, see [INSTALL.md](INSTALL.md#first-time-setup).

Besides every update, the wiring also runs by itself after the two setup steps it waits for:
Seerr's first sign-in and a new Jellyfin API key.

Left to the operator: indexers in Prowlarr (with each tracker's seed ratio and time),
subtitle languages in Bazarr, Seerr's first sign-in. The Jellyfin API key is made by
`update.sh` (a key named `mediamanager`, from Jellyfin's own TAPPaaS key).

Not in this module, and worth checking on the site: the firewall's CrowdSec should count
failed Seerr sign-ins (`/api/v1/auth/*`) as it does Jellyfin's. `test.sh` reports it when
it does not.

## Storage

```
/data/                      the root of the NFS share 'media'
  downloads/  incomplete/  movies/  tv/  music/  audiobooks/  games/  prowlarr/    qBittorrent
  jellyfin/   TV/  Movies/  Music/                              the library (Jellyfin: /media)
  recycle/    sonarr/  radarr/  lidarr/                         what the apps delete, kept 14 days
```

- **Never split `/data` into two mounts.** Separate mounts turn every import into a full
  copy and make hardlinks fail.
- **The share lives where the site wants it:** on a NAS registered with `storage-manager`
  or on a node's pool. The module mounts it by name.
- **Without a share** everything is on the VM's own disk and Jellyfin, in its own VM, cannot
  see it. Declaring the share later moves `/data` into it on the next update.
- **Files the apps delete go to `recycle/`** (upgrades, rescans, deletes) and are removed
  after 14 days. Set your own folder in the app to keep it; the module only fills an empty one.
- **Before a Library Import, clear `Sample/` folders and `*sample*` clips** out of release
  folders copied into the library by hand. Sonarr can take a 1-minute sample for the episode
  and delete the real file as its duplicate.
- **App databases never go on NFS;** they are on the VM disk and in its backup.
- **The apps share the group `media`** with umask 002, so hardlinks also work while `/data`
  is on the VM's disk.

## Updates

Every module update rebuilds the VM. For qBittorrent, Sonarr, Radarr, Lidarr, Prowlarr,
Bazarr, Seerr, Unpackerr, oauth2-proxy and nginx it compares the version in the release's pinned
nixpkgs with the one on nixos-unstable and uses the newer. A security fix therefore arrives
with the next update, whichever channel has it first; once the release catches up, its
package is used again. The rest of the system stays on the release. The build needs GitHub
reachable from tappaas-cicd. If a newer app breaks, the post-update test reports it and the
previous system generation can be restored.

## Optional: VPN for torrents

Off by default; torrents then use the site's WAN address through the `network:nat` port
forward. A site that wants torrent traffic behind a VPN adds one field to its instance
config:

```json
"vpn": { "provider": "proton" }
```

- **Only qBittorrent goes through the VPN.** It runs in its own network namespace whose only
  way out is the WireGuard tunnel. A dropped tunnel means no traffic (kill switch), DNS is
  the provider's, and nscd is hidden from it so lookups cannot go around the tunnel. The
  other apps, the web UIs and Prowlarr's indexer searches use the normal network.
- **Any WireGuard provider works.** Its `.conf` goes in `/etc/secrets/vpn-wireguard.conf` on
  the VM; until it is there, qBittorrent stays stopped. A failed handshake is retried every
  30 seconds.
- **Incoming port**, which seeding needs:

  | `provider` | How |
  |---|---|
  | `proton` | Leased over NAT-PMP every 45 seconds and handed to qBittorrent (P2P server, paid plan) |
  | `airvpn` | The port reserved in AirVPN's client area, as `"forwardedPort": <port>` |
  | `privado` | None. The WireGuard config expires after 30 days; update warns from day 25 |
  | `other` | `forwardedPort` if the provider has one, else no incoming port |

- With the VPN on, the VM closes port 12767; remove `natRules` as well.
- European providers with WireGuard configs: Proton VPN (Switzerland; forwarded ports on paid
  plans, its free plan blocks P2P), AirVPN (Italy; fixed forwarded ports), PrivadoVPN
  (Switzerland; free plan, no forwarded ports). Mullvad has had no forwarded ports since 2023.

## Security

- **Zone:** see Design. Inside a zone there is no firewall between VMs.
- **Sandboxed services:** qBittorrent, Sonarr, Radarr, Lidarr, Bazarr and Unpackerr run with a read-only
  system (`ProtectSystem=strict`), writing only their own data and `/data`, with no
  capabilities, no new privileges and a system-call filter. Prowlarr and Seerr run as
  dynamic users with their own sandboxing.
- **One VM, one trust boundary:** the apps trust each other on localhost and share their API
  keys (`/etc/secrets/arr.env`, 0600). Prowlarr holds tracker passkeys; they are in the VM
  backups.
- **The Jellyfin API key is Jellyfin admin.** Jellyfin keys have no scopes, and the
  rescans and libraries need admin. `update.sh` makes the key (`mediamanager`) with
  Jellyfin's own TAPPaaS key and pipes it from one VM to the other, so it is never shown or
  logged. A key made by hand is no weaker, and it passes through a clipboard. Whoever takes
  over this VM, which runs a torrent client, is a Jellyfin admin. Revoke the key in
  Jellyfin (Dashboard > API Keys); the next update makes a new one.
- **Request log:** nginx writes one line per request to the journal (tag `nginx_access`),
  which `logging:logs` ships to the site's log store: visitor address, name, method, path,
  status. Never the query string, which can carry an API key.
- **Secrets never enter the repository:** API keys are generated on the VM, OIDC credentials
  come from `identity:identity`, the VPN config is copied in by hand.

## Settings that are declarative

qBittorrent's settings and categories are rewritten from `mediamanager.nix` on every start;
changes to them in the WebUI do not survive a restart. The *arr apps keep their own
settings, except bind address, login method and API key.

## What is not included

- Readarr: retired upstream.
- FlareSolverr, for indexers behind Cloudflare challenges.

## Dependencies

| Depends on | Purpose |
|------------|---------|
| `cluster:vm` | The VM, cloned from the NixOS template |
| `backup:vm` | VM backups, including the apps' databases (the share is not part of them) |
| `network:proxy` | `mediamanager.<domain>` and one subdomain per app, all to port 8080 |
| `identity:accessControl` | Authentik forward-auth on `mediamanager.<domain>` |
| `network:nat` | WAN 12767 TCP/UDP to qBittorrent (the zone must list `internet` in `pinhole-allowed-from`); qBittorrent and the VM firewall follow the rule's `internalPort`, so a site sets its own port here |
| `network:rules` | Firewall paths, including the one to the share |
| `storage:nfs` | The share `media` at `/data` |
| `templates:nixos` | Builds and applies `mediamanager.nix` |
| `identity:identity` | Authentik OIDC app for oauth2-proxy; creates `mediamanager-admins` |

For installation see [INSTALL.md](./INSTALL.md).
