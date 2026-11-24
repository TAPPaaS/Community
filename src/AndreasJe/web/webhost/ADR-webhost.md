# ADR — Webhost

| | |
|---|---|
| **Status** | **Proposed** — every decision is built and tested on a TAPPaaS cluster. |
| **Version** | 0.16 |
| **Date** | 2026-11-04 |
| **Authors** | see [AUTHORS.md](AUTHORS.md) |
| **Scope** | Community module `src/AndreasJe/web/webhost`: the `webhost` module and the `website` module it ships. |
| **Depends on** | ADR-007b (Apps), ADR-007f (Manager → Controller → Service), ADR-020 (declared-field change model), ADR-023 (proxy access rules), ADR-035 (module managers), ADR-038 (declarations; under review), ADR-039 (alert rules). |
| **Changelog** | v0.16 (2026-11-24) — D30: live releases are scanned nightly for known vulnerabilities, each has an SBOM, and installers get a Security page. v0.15 (2026-11-24) — documents tidied; no decision changed. v0.14 (2026-11-24) — D29: sites are created in a TAPPaaS environment; per-environment access by group; own domains. v0.13 (2026-11-24) — D28: backups past their retention are deleted by webhost; deleted sites' backups purged after their window; installers can delete a backup; canaries are not backed up. v0.12 (2026-11-24) — D28 administration pages for installers: Settings, with retention, and Health. v0.11 (2026-11-24) — D11: local journals capped, routine site agent runs log nothing, sites keep no git clone. v0.10 (2026-11-24) — D11 rewritten: sites ship their journal through core's journal client (#903); D27 crawlers built; the webhost container's size pairs (core ADR-044) in D25. v0.9 (2026-11-23) — fallback table brought up to date with core: #910, #912 and #913 fixed, #896 closed, #911 filed, #897 and #899 restated. v0.8 (2026-11-04) — D27 crawlers are seen, verified and governed per site (proposed). v0.7 (2026-11-04) — D24 extended with the portal's second design: dashboard home, mobile-first layouts, one time format. v0.6 (2026-11-03) — D25 states how the line reaches pages and that toggling only reloads the site's web server; D26 a site's first schema comes from its release. v0.5 (2026-11-02) — D25 visitor analytics, bundled and off until a site asks. v0.4 (2026-10-31) — D24 a portal people can read on their own; D20 extended with the pull log. v0.3 (2026-10-31) — D21 data folders, D22 PHP-FPM reload, D23 deploy target; D19 and D7 checked against the code. v0.2 (2026-10-31) — D17 site portal, D18 release inspection; webhost-manager registered by the platform. v0.1 (2026-10-31) — first published version. |

This is a living document: a decision is changed in place, its status updated and the change noted in the changelog. How each decision is built is in [DESIGN.md](DESIGN.md).

## Context

TAPPaaS needs a way to host many small websites: static sites from a git repository, WordPress, and PHP, Node.js and Python applications, some with a database of their own. Each site is internet-facing, so it is the most exposed workload on the platform. A site must be cheap to create, fully unattended, isolated from every other site, updated without an operator, and unable to reach anything it does not need.

**webhost is where you deploy, not where you develop.** Bring a release: finished files, or an app with its dependencies included. webhost inspects it, runs it, gives it a database when the template has one and keeps the runtime patched. It runs no build steps: build React, Vue, Astro or any other frontend first and ship its output.

## Decisions

### D1 — Two modules: `webhost` and `website`

`webhost` is one container per TAPPaaS installation. It holds the services every site shares (D6–D8), and its manager (D14) keeps the list of sites. `website` is the module every site is an instance of (`install-module.sh website --instance <site>`). A site is a platform module instance like any other: it is backed up, tested, updated and deleted by the platform's own verbs.

`webhost` provides the service `webhost:packages`. `module delete webhost` is refused while any site other than its canaries exists.

### D2 — One unprivileged Debian 13 container per site

Each site is an unprivileged LXC (`kind: lxc`) in the `dmz` zone, created by `cluster:lxc` from the stock Debian 13 template. No device passthrough, no privileged containers. `nesting=1` stays on: without it systemd boots degraded.

Sites take VMIDs from the manager's `siteVmidRange` (default 6300–6499) until core offers VMID ranges (#895/#294).

### D3 — A declaration per site

A site's settings are one file, `config/declarations/<site>/website.json` (the ADR-038 path), with the shape `{template, runtime, options, source, public, size, csp}`. Fields the platform owns (domain, size, TLS, proxy zones) are passed to the install as overrides; everything else stays in the declaration. A site's size defaults to its template's, which is deliberately small (512 MB for a static site, 2 GB for WordPress; 512 MB is also the module's default and the platform minimum); the declaration's own `size` raises it. Core's deployment size (ADR-044) does not size a site: the module passes each site explicit cores, memory and disk, so a site keeps the size its template or owner gives it.

The module validates declarations itself (`lib/validate.sh`, schema `website/declarations.schema.json`) until `module-manager declaration validate` exists. An invalid declaration fails before anything is created and names the path at fault. Nothing prompts.

### D4 — Native runtimes, selected by templates

A template names a runtime and may only tighten its defaults. Runtimes run natively on Debian, from the same snapshot as everything else:

| Runtime | Stack |
|---|---|
| `static` | Caddy |
| `php` | PHP-FPM on a unix socket, MariaDB on loopback, Caddy |
| `node` | Debian's Node.js, the app as `site-app.service` on 127.0.0.1:3000, Caddy in front |
| `python` | Debian's Python, gunicorn as `site-app.service` on 127.0.0.1:3000, Caddy in front |

A site is a place to run, not to build. A release is the repository's files as they are: built assets for a static site, and for an app its dependencies too (`node_modules`, or a Python `vendor/` directory on `PYTHONPATH`). Building happens before the push, in CI or on a developer's machine. Containers inside sites (`oci`) are added only when a real need appears.

### D5 — Content flows from git, released atomically in the site

A site agent in the guest (60 s timer) pulls the site's repo, assembles `releases/<rev>`, swaps `current` atomically, checks that the site answers and switches back if it does not. A failed revision is not retried until a new commit arrives. Content never waits for the platform's update pass. Media is copied in separately (`lib/media-sync.sh`) and never goes through git.

### D6 — Sites install from dated Debian snapshots through the webhost container

A package snapshot is a `snapshot.debian.org` timestamp. Each runtime has a lock, the promoted timestamp. Sites reach the snapshot only through apt-cacher-ng on the webhost container, which serves that upstream and no other.

apt in a site trusts only the Debian trixie archive and security keys shipped in the module (`snapshots/keys/`), not the template's keyring. Components outside the Debian snapshot (WordPress, wp-cli, Percona Server for MongoDB) are pinned too, in the runtime's lock beside the snapshot timestamp. A candidate takes the latest release of each: the webhost container downloads it and checks the checksum its vendor publishes, and the site checks the SHA-256 again before use. A component is resolved and fetched only while a site's template needs it (`pins` in the template), and a runtime gets its first lock when its first site is created: a cluster with only static sites fetches no WordPress, PHP, Node.js, Python or database packages at all. `snapshots/pins.list` holds only the first pins. Signing keys are never updated automatically: they are the trust anchors, so a new one is a module change.

The webhost container also mirrors each site's repo (https only), and the site agent pulls from that mirror. A site therefore needs no internet access to install, update or publish.

### D7 — A snapshot reaches sites only after a canary passes on it

Each runtime that a site uses has a canary, a suspended website instance on the heaviest template in use for that runtime (one with a database or pinned components first), so what the sites run is what the canary tries. It is created by the first update after a site of that runtime exists, and removed when no site uses the runtime; the install creates none. When a lock is older than 20 hours, the webhost update resumes the canary, updates it to a candidate (a snapshot timestamp and the latest pins), runs its tests, promotes the candidate only if they pass, and suspends the canary again. A failure is logged as `canary-failed` and the lock stays.

Sites upgrade to their runtime's lock in their own update. The first site that fails to upgrade halts the wave: later sites of that runtime skip the snapshot until a new one is promoted.

### D8 — Sites reach only what they need

A site may connect out to DNS, DHCP, the webhost container, Loki's push port, its own public name and the hosts its template lists in `egress` (WordPress: `wordpress.org` for core and plugin updates). Everything else is dropped.

Until `network:rules` can narrow a module's egress below its zone's `access-to`, each site enforces this with nftables in the guest. This stops a compromised web process, which does not run as root; it does not stop root in the container.

### D9 — No SSH in sites

`openssh-server` is removed at install and on every update. The module reaches a site only through `pct exec` on the node that hosts it, found with `pvesh` across all configured nodes. A site listens on `:80` and nothing else beyond loopback.

### D10 — A security floor in every site's web server

Every site's Caddy config carries HSTS for its own host only (no `includeSubDomains`), `X-Content-Type-Options`, `Referrer-Policy`, `frame-ancestors`, no `Server` header, and a Content-Security-Policy. The CSP is layered: runtime default, then the template (may only tighten), then the declaration's `csp` (replaces whole directives, every source validated).

Template `adminPaths` (e.g. `/wp-admin`) answer 403 unless the client is in a private range. The access log masks client IPs and drops query strings. Internal ports bind to loopback or a unix socket.

### D11 — Sites ship their journal through core's client

Each site and the webhost container ship their journal to Loki through core's journal client (Alloy, `logging:logs`, core issue #903).

- Core applies it at each update; the module applies it too at a site's install, so a new site ships from the start. The client brings core's 5-minute heartbeat line.
- The client's package comes from Grafana's repository. A site reaches it through the webhost container's apt cache, which passes that one host through and nothing else, so sites still have no internet egress (D8; the egress rules allow the logging host's ports 3101, 3111 and 3120).

Local journals are a short buffer, since Loki holds the stream, and a site's disk does not fill up with its own logs:

- Every site and the webhost container get a journald drop-in (`50-webhost.conf`): `SystemMaxUse=64M`, `RuntimeMaxUse=16M`, `MaxRetentionSec` from `retention.siteLogDays` of the manager declaration (default 7 days). It is applied on every install and update, with one vacuum.
- The agent, egress and mirror units run with `LogLevelMax=notice`, so systemd's per-run Started/Finished lines are not written, and the scripts log only events: a run that changes nothing writes nothing.
- Every alert line (`rollback`, `content-pull-failed`, `egress-not-applied`, `mirror-failed`, `inspection-blocked`) is logged at notice or above, and systemd's `Failed` lines for a failing unit are warnings, which pass the filter.
- Sites keep no downloaded packages (apt `Keep-Downloaded-Packages "false"`; the webhost's apt cache holds them).
- Sites keep no git clone: the agent polls the mirror with `ls-remote`, clones into a temporary directory only for a new commit, exports it and removes the clone (the mirror speaks dumb HTTP, which has no shallow fetch).

Core pins the client's version, outside the module's package snapshots (D6, D7): the canary does not try it, and it moves when core moves.

The client pushes over TLS, signed by the site's own CA. Core puts that CA on Debian guests over SSH, which these guests do not run (D9), so the module puts the site's CA bundle in each guest's trust store itself, laid out as core does it.

### D12 — Secrets are generated in the guest

A site's secrets (database, admin) are generated in the guest at first install, never regenerated, and never appear in JSON or logs. They are escrowed with `module_secrets_file` (#902) where the platform provides it.

### D13 — TLS follows the environment

A site with no `public.tls` follows its environment's `dnsMode`. In a `wildcard` environment, a name the wildcard certificate cannot serve gets `http01`. `dns01` needs no inbound port; `http01` needs port 80 from the internet.

### D14 — `webhost-manager` drives sites from one declaration

A manager per ADR-035 (`webhost-manager`, `--help --json`) owns the `site` verbs (add, list, show, modify, delete, secret, token, backups, restore, quarantine, release), `media sync`, `template`, `snapshots`, `analytics sync`, `portal sync`, `backups prune`, `reconcile` and `validate`. Its declaration lists the sites. The webhost update reconciles that list: new sites are added, changed sites modified (immutable fields refused), removed sites reported as orphaned and deleted only with `prune: true`. Quarantine suspends a site, revokes its content access and keeps its disk.

The declaration is `config/declarations/<instance>/webhost-manager.json`, with the schema `manager/webhost-manager/schema.json` in ADR-038's subset. Each site's own declaration (`config/declarations/<site>/website.json`) is written from its entry. A site whose entry does not validate is blocked with the path at fault; the other sites go on.

Alert rules (ADR-039) are events and states, never `absent`: a suspended canary would otherwise alert all the time. Per site: `rollback`, `content-pull-failed`, `agent-failed`, `egress-not-applied`. On the webhost container: `canary-failed`, `snapshot-stale`, `update-wave-halted`, `mirror-failed`, `inspection-blocked`, `vulnerability-found`.

This decision is revisited when ADR-038 is accepted.

### D15 — App templates and presets

Templates for applications from git: `php-app`, `node-app`, `python-app`. Presets add the site's own database, on loopback, with credentials generated in the guest into the site's secrets as `DATABASE_URL`:

| Preset | Runtime | Database |
|---|---|---|
| `lamp` | `php` | MariaDB |
| `pern` | `node` | PostgreSQL |
| `django` | `python` | PostgreSQL |
| `mern` | `node` | Percona Server for MongoDB 8.0 |

MongoDB is not in Debian. It comes from Percona's repository through the webhost cache, with Percona's packaging key pinned in the module (`snapshots/keys/`) and its versions in the `node` runtime's lock, like every other pinned component (D6). Percona's `mongos` depends on its telemetry agent; it is installed with `PERCONA_TELEMETRY_DISABLE=1` and its service masked (the egress filter would block it in any case). MongoDB 8 needs AVX on every node.

App templates allow no egress: nothing is fetched at run time.

### D16 — Custom templates are data only

`templateSources` in the webhost-manager declaration lists git repositories, each pinned to a full commit id. The webhost update fetches each at its commit and accepts only **preset** templates: a `template.json` on a built-in runtime, with no other files, whose CSP may only tighten the runtime's, whose start command is a plain command line and whose `egress` names at most ten hosts. An accepted template is named `<source>-<name>` and cannot replace a built-in. A source that ships hooks or a runtime is refused: third-party template code never runs on the mothership or in a site.

### D17 — A site portal that holds no rights

A portal in the webhost container (`guest/webhost-portal.py`, port 8080) lets people who are not administrators create and delete their own sites. It is reached at the webhost instance's proxy name (`webhost.<domain>`, `proxyDomain` overrides it), only from the operator's own zones and the admin VPN, behind the Authentik gate (`identity:accessControl`, `gateGroups` `webhost` and `installer`).

The portal holds no rights. It writes request files and uploads under `/srv/webhost/portal/requests` and nothing else. The mothership (`webhost-manager portal sync`, every minute) validates each request (name free, domain unused, template exists, owner's limit), adds the site to the declaration with its `owner`, and creates it only after its content passes inspection (D18). Delete requests are accepted from the owner or an installer and archive the site.

Members of `webhost` see and manage only their own sites, at most 10; members of `installer` manage all. The portal accepts connections only from the firewall and verifies Authentik's signed token (`X-Authentik-Jwt`: HS256 with the gate provider's secret, audience, issuer, expiry), like the TAPPaaS console. Forms carry a CSRF token. The gate key is written to the container by the sync and refreshed hourly.

### D18 — Every release is inspected before a site can serve it

The webhost container keeps a private copy of each site's content (`/srv/webhost/mirror`): a mirror of its https repository, or a repository built from uploaded packages by `guest/webhost-ingest.py`, which refuses absolute paths, `..`, links out of the package, device files, and more than 2 GB or 50,000 files. Each new revision of the site's ref is inspected by `guest/webhost-inspect.py`; the result is recorded in `/srv/webhost/inspect/<site>.json`. Only a revision that passes is published to the repository sites pull from (`/srv/webhost/www/git`). A blocked revision never reaches a site, which keeps its last good release.

Blocking rules: server code or ELF executables in a static site; links pointing outside the release; a file over 100 MB or a release over 2 GB; web-shell patterns in PHP; secrets (private keys, AWS, GitHub, Slack, Stripe keys); a dependency with a known critical vulnerability (CVSS 9 or higher) found by OSV-Scanner in the lockfiles. Lower-severity vulnerabilities and configuration files such as `.env` only warn. `node_modules` and `vendor` are covered by the dependency scan, not the pattern scan.

OSV-Scanner is installed from its latest release and checked against the project's published SHA-256 list on every webhost update. A site accepts a finding on purpose with `inspection.accept` in its declaration, a rule name or an advisory id; accepted findings are shown as accepted. A block is logged as `inspection-blocked site=… rules=…` and raises an alert on the webhost container. The inspection applies to every site, including those the operator creates.

### D19 — Deleted sites can be restored

A delete keeps the site's declaration as a record (`~/config/webhost-deleted/<name>.json`), its private mirror and inspection result (`/etc/webhost/retain.list`) and its deploy token. Backups are the platform's nightly job; restore points are listed from Proxmox storage content. `webhost-manager site restore` restores the backup into the site's own VMID, deployed or deleted: the platform's archive keeps a deleted site's config and VMID, so the site comes back with its own name and address, and its record puts it back in the declaration. Changes after the backup are lost. The portal offers both to the owner or an installer, behind a confirm.

### D20 — Owners see what happened

While a request creates or restores a site, the sync pushes its log to the portal every 10 s. The request page shows the error, the progress tail and the full log on demand. The log is sanitized first: colour codes are stripped and values after `password`, `secret`, `token` and `api_key` are hidden. Each template's `guide` tells the owner what the site gets once it is live. The mirror keeps the last 20 inspected revisions per site and the time of its last successful fetch; the site page shows them as Recent pulls.

### D21 — Data folders outlive releases

A release is replaced on every push and stays read-only, so files an app writes cannot live in it. `options.dataDirs` lists release folders (for example `uploads`); the site agent links each to `/srv/site/data/dirs/<folder>`, seeds it from the repository on first use and gives it to the app user. Those folders are in the nightly backup. A path that resolves outside the release is refused, and `static` sites cannot declare any.

### D22 — PHP-FPM reloads on every release swap

PHP-FPM caches the resolved paths of scripts, so after the `current` link moves it would keep serving the previous release. The site agent reloads FPM on every swap and every rollback. Node and Python apps restart their service instead.

### D23 — A deploy target, not a development environment

The intent in Context stands: no build step, no editor, no shell in the site. Templates are grouped as Sites (served files) and Stacks (code that runs), each with a label an owner recognises and a short guide of what the site gets (D15). The portal and the README show the label, not the template name.

### D24 — A portal people can read on their own

The portal is redesigned for people who are not experts. It shares the look of the TAPPaaS console but stays a standalone app: it does not join the console's navigation. Every page opens with a sentence that states the situation. The pipeline is a stepper with a line on what each step does. A failed or blocked request says in plain words what happened, what to do next and that a live site is unaffected, with the log as a secondary detail. The portal holds a plain explanation and fix for each inspection rule.

The home page is a Sites dashboard with analytics folded in, not a separate page: what needs a person, visitor numbers, a world map of where visitors come from (with views for each continent) and the sites list. A user menu behind the signed-in name shows the role and Log out. Layouts are mobile-first and follow the width of their container. Every time is relative, with the exact UTC time on hover. Technical detail shows only behind "Show technical log".

The portal's CSP stays as it was: no scripts, no web fonts. Forms change through CSS `:has()`, and restore and delete rely on browser validation plus the checks on the server.

A failed create can be tried again (`POST /requests/<id>/retry`). The new request keeps the original owner and goes through the same sync checks. The sync does not keep tokens or packages, so a request that had one goes back to the prefilled form, which asks for it again. Replacing an access token is a step of its own, and saving it empty removes the token.

### D25 — Visitor analytics are part of webhost, off until a site asks

Webhost counts visitors for the sites it hosts with Umami: cookie-free, and one instance for every site. It is bundled in the webhost container, not a module of its own, so the hosting package stays one thing to install and one owner. Umami comes from nixpkgs, built on the mothership and copied into the container as a closure, the same way pinned components arrive (D6); PostgreSQL is Debian's. Nothing runs until the first site turns analytics on, and it stops when the last one turns it off; the data stays.

A site's own web server proxies `/_a/` to the webhost container, so the tracker is first-party: the site's CSP stays `'self'`, and no visitor talks to a third party. Owners switch analytics per site in the portal; the switch only reloads that site's web server, with no update or restart. The script line reaches the pages by runtime: the site agent inserts it into the HTML of each release for static sites, a PHP-FPM prepend hook inserts it into HTML responses for PHP sites, and owners of Node and Python apps add it themselves. The portal shows the numbers from Umami's API under its own Analytics page, through a read-only Umami account; owners never log in to Umami, and the portal never holds its admin account. Visit data is dumped nightly inside the container, so the container's backup holds a consistent copy.

Visit data is kept forever by default; `retention.analyticsMonths` (D28) keeps a number of months instead.

The container's memory limit is 2 GB (the medium size, core ADR-044; the small and large pairs in `webhost.json` are 1 GB and 4 GB, with 1 or 2 cores and 16 or 48 GB of disk), which is a limit, not a reservation. It is sized for a few dozen sites and around a million page views a month in total; a busier cluster gives the container more cores first.

### D26 — A site's first schema comes from its release

A site with a database can name a file of its release in `options.dbInit` (`.sql`, or `.js` for MongoDB). The site agent loads it once, only into a database that has no tables, using the site's own database user, so the file can do nothing the site could not. A database with data is never touched. The outcome is recorded on the site and shown in the portal; a failed or refused file is not retried for the same release.

### D27 — Crawlers are seen, verified and governed per site

Visitor analytics (D25) count browsers that run the tracker; crawlers do not, so they are invisible there. Webhost sees them in the sites' own access logs instead. The log keeps no request headers and client addresses stay masked; a pinned list of known crawlers (`website/crawlers.json`: id, name, operator, category, `User-Agent` pattern, the operator's range list or none) lets each site's web server name a crawler in a `crawler` field, `<id>:verified`, `<id>:claimed` or `<id>:unverified`. Categories are `ai-training`, `ai-answers`, `search` and `other`.

A crawler is verified when its address is inside the ranges its operator publishes, fetched less than 7 days ago. The full address is checked at request time and never stored. A crawler that claims a known name from outside those ranges (`claimed`) is refused with 403 whatever the policy. An operator that publishes no ranges cannot be verified and is never refused as an impostor (`unverified`); the same holds for a crawler whose ranges are older than 7 days. `/robots.txt` is never refused. The module reads the range lists at each webhost install and update (`crawlers_refresh`); a failed fetch keeps the previous list. Sites take them at their next update.

Each site chooses `options.crawlers`: `allow` (default), `no-training` or `no-ai`. A policy refuses the blocked categories (`ai-training`; both `ai-training` and `ai-answers`) in the site's web server, before the site sees the request, and the site serves a `robots.txt` made of the policy's rules followed by the site's own. Crawlers that only read `robots.txt` (Google-Extended, Applebot-Extended) appear in its rules and nowhere else. Changing the policy in the portal only reloads the site's web server.

The portal shows per site which crawlers came in the last 7 days, read from the site's journal every 30 minutes: verified, claimed or not verifiable, requests, refusals, top pages, whether `robots.txt` was read.

This is crawler control, not a web application firewall: attack patterns are stopped before a release goes live (D18), and stock Caddy covers the rules above. The firewall's shared proxy is the stronger enforcement point for all sites; until the platform offers it, enforcement is per site.

### D28 — Administration pages for installers

The portal has an Administration group, shown and served to members of `admin_groups` (`installer`) only; everyone else gets the 403 page. It holds two pages and keeps D17's rule: the portal holds no rights.

- **Settings** (`/admin/settings`) edits what the manager declaration holds:
  - `portal.siteLimit` (1 to 100, default 10) and `portal.maxUploadMb` (10 to 2000, default 100)
  - `snapshotRefresh`, the `siteDefaults` options `analytics` and `crawlers`, and `prune`
  - retention (below) and the groups per environment (D29)
  - Saving writes a request of kind `webhost-settings` with only the changed, whitelisted fields. The sync re-checks that the requester is in the admin groups, validates ranges and values, rewrites the declaration through the manager's own validated write (`hm_write`), hands the portal its new `portal.json` at once and records the change in the request log. A declaration that does not validate is left as it was and the request is rejected with the reason.
  - Groups, the VMID range, runtimes and template sources are shown read-only.
- **What a change does.** Limits and snapshot refresh change nothing running. A changed `siteDefaults` value applies to every site that does not set its own, new and existing alike; those sites are rendered again and their web servers reload without restart. `prune` is shown with a warning, since it archives sites that are no longer listed.
- **Retention** (`retention` in the declaration, edited on the same page):
  - `siteBackups`: a period such as `5w`, 1 week to 10 years (m = 30 days, y = 365 days); empty means each site's own policy, as `backup-manager resolve` gives it. It is put on every site's backup policy with `backup-manager modify --retention`, and on each new site. The platform only records a per-guest value, so webhost enforces it for its own guests (below).
  - `deletedSiteBackups`: days (1 to 365, default 30) the portal lists a deleted site for restore and accepts its restore; after that its backups are purged.
  - `analyticsMonths`: 0 to 60, default 0 = keep forever. A daily timer in the webhost container (`webhost-analytics-prune`, 03:40) deletes older visits from Umami in one transaction and logs the counts; at 0 it does nothing.
  - `siteLogDays`: 1 to 30, default 7; the local journal retention in each site container (D11). All logs are also kept centrally.
- **Enforcement** (`retention.prune`, boolean, default true; `lib/backups.sh`). A daily user timer on the mothership (04:15) runs `webhost-manager backups prune --apply`.
  - Restore points: it deletes a restore point of a declared site or canary when it is older than the site's retention (the declaration's `siteBackups`, else the policy's). It always keeps the newest `MIN_KEEP` (1) of each guest, so the newest backup of a live site is never deleted.
  - Canaries: they are rebuilt from their config and are not backed up. Every update sets `backup.enabled` false and drops their `backup:vm` opt-in (`backup-manager modify`, `backup-manager delete`, then `backup-manager reconcile --apply`, which takes them out of the shared job, #972). The clean-up deletes all of a canary's restore points, the newest included.
  - Deleted sites: for a record older than `deletedSiteBackups` days it runs `backup-manager purge <vmid> --yes` and removes the record, but only when no guest and no declared site uses that VMID.
  - Safety: only VMIDs inside `siteVmidRange` that belong to a declared site, a canary or a deleted-site record are ever touched; every action is checked again at execution.
  - A single restore point is deleted with `pvesm free <volid>` on the node that hosts the container; each deletion is logged (`backup-pruned site= vmid= volid= age=`, tag `tappaas-webhost`, priority notice).
  - With `prune` off the timer run only previews. `webhost-manager backups prune` without `--apply` always previews.
  - The backup server reclaims the space with its own garbage collection (daily 03:00 on the platform datastore), so freed chunks go with the next run after the deletion.
  - The Health page shows the next clean-up (counts and size; the plan is computed at most every 6 hours by the sync).
- **Manual delete.** An installer sees a Delete control on a site's Backups, for every backup except the newest, behind a confirm checkbox. It files a request of kind `backup-delete` (`site`, `volid`); the sync re-checks the installer group, that the volume belongs to the site's VMID and is not the newest, and deletes it through the same code. Owners cannot.
- **Health** (`/admin/health`) is read-only. Each sync writes `/srv/webhost/portal/health.json`: package snapshots per runtime (lock, age, last candidate on the canary, halted rollout), the mirror timer and its last result, visitor analytics, the age of the crawler address ranges, requests waiting and failed, uploads and container disk, and, from `backups.json`, sites without a recent backup. The slow part (the journal) is kept for ten minutes. Each card says "ok" or "needs attention" and when it was checked.

### D29 — Environments

A site is installed into a TAPPaaS environment: `environment` in its declaration (default: the platform's default environment, `site.json` `defaultEnvironment`). Only environments with public domains are offered; internal ones (management) never are.

- **What follows from the environment.** The site's certificates (the environment's `dnsMode`: a name under the primary of a wildcard environment uses core's certificate, anything else gets its own `http01`), its backup retention and its data residency (resolved site, then environment, then module). The site's config stays `config/<site>.json`: the install passes `--environment <env>` together with `--instance <site>`, so the platform records `environment` on the instance without suffixing its name. The environment is chosen at creation and cannot be changed afterwards.
- **Choosing the address.** The site's name stays its unique id. The address is a subdomain (the name when empty) under one of the domains of an environment the person may use (its primary and aliases); the chosen domain implies the environment. Alternatively a person gives a domain of their own and picks the environment it belongs to: they point the domain at the site's public address and it gets its own certificate. An own domain may not lie under any environment's domains. A name under an environment domain is one label directly under it, or the domain itself.
- **Who may use which environment.** `environments.<env>.groups` in the manager declaration lists the Authentik groups whose members may create sites there; missing or empty means everyone with portal access. Installers may always use every environment. With exactly one usable environment the form looks as it did before environments; with several, the domains are grouped by environment.
- **Enforcement.** The portal only offers what a person may use; the mothership checks again on every create request (D17): the environment exists and has domains, the requester's groups allow it, the domain fits the rules above and is not used by another site. `webhost-manager site add` takes `--environment` (or `environment` in the declaration) and, being an operator verb, is not limited by groups.
- **Settings.** Installers edit the groups per environment under Administration, Settings (request kind `webhost-settings`, D28). The environments and their domains are managed by the platform, not by webhost.
- **Visibility.** The sites list and a site's page show the environment only when more than one environment has domains; the list can be filtered by environment.

### D30 — Live releases are scanned nightly, and each has an SBOM

Inspection (D18) judges a release once, when it comes in. A vulnerability published later must still reach the people who run the site.

- **The scan.** Each night at 05:30, and after each release it publishes, the webhost container scans the live release of every site (the revision sites pull) with OSV-Scanner against current vulnerability data. Same lockfiles, same levels and same `inspection.accept` as D18. Static sites run no server code and are not scanned; WordPress keeps its own code and is not mirrored.
- **A finding does not stop the site.** The release keeps serving. A newly known critical vulnerability (CVSS 9 or higher, not accepted) logs `vulnerability-found site=… ids=…`, once per advisory, and raises an alert. The site's page says so and the home page lists it under what needs a person, so the owner can update and release again; that release is inspected as usual.
- **SBOM.** Each live release with dependencies gets a CycloneDX 1.5 SBOM of them, written by the same scan. Owners and installers download it from the site's page. It lists the release's dependencies, not the container's operating system packages, which come from the runtime's snapshot (D6, D7).
- **Security page.** Installers get Administration, Security (`/admin/security`): each live release with its findings, revision, scan time and SBOM, and what is and is not covered. Health (D28) has a Vulnerabilities card: attention when a live release has a known critical vulnerability or was not scanned in 36 hours.
- **Files.** `/srv/webhost/inspect/<site>.vulns.json` and `<site>.sbom.json`, removed with the site's mirror.

## Fallbacks for core gaps

Each row is retired when the gap is closed upstream.

| Gap | Upstream state | What the module does |
|---|---|---|
| Per-guest backup retention | the platform records the value only and deletes nothing | webhost deletes its own guests' expired restore points (D28) |
| A guest leaving the backup job | #972, fixed: `backup-manager reconcile --apply` takes a guest with backups off out of the job | canaries have backups off and are reconciled out of the job; the clean-up deletes any restore points they have (D28) |
| Container volumes | #894 (open) | site data on the root disk |
| VMID ranges | #895 / #294 (open) | the manager's `siteVmidRange` (default 6300–6499), `--vmid` |
| Linked clones | #898 (open) | full creates |
| HA for containers | #900 (open) | recreate from config and backup |
| Module-owned config fields that validate | #899 (open; ADR-038 on hold for the manager and controller redesign) | webhost validates `options`; `lib/declaration.jq`, ADR-038 D1's subset |
| Per-module egress below the zone | #911 (open) | nftables in the guest (D8) |
| Extra hostnames, redirects and wildcard routes | #897 (open, design agreed; path routes rejected) | a hostname per site |
| The site's CA on containers without SSH | not filed yet | the module installs the CA bundle through `pct exec` (D11) |

Retired:

| Gap | Outcome |
|---|---|
| Container templates (#896) | closed as rejected: the stock Debian template with signed repositories is enough (D6) |
| Guests without SSH in `wait_for_guest_settled` (#910) | fixed in core: a container is asked through `pct exec`; the `TAPPAAS_READY_WAIT=10` override is gone |
| Alert rules not applied (#912) | fixed in core: the module's rules are provisioned at each update (ADR-039) |
| Journal shipping for containers (#903) | fixed in core: Debian guests ship through Alloy; sites and the webhost container use it (D11), the module's own shipper is gone |
| Container backups not listed (#913) | fixed in core. Restore points are still read from Proxmox storage content, which also covers archived sites |

## Consequences

- A site's attack surface is its web server: no SSH, no outbound internet, internal ports on loopback.
- Package updates arrive at most once a day, after a canary, and never on a site that has not passed through the canary's snapshot.
- The webhost container is a dependency of every site. If it is down, sites keep serving but cannot install, update or publish new content.
- One suspended canary per runtime in use costs its disk at all times and its CPU and memory during the nightly snapshot run. A cluster with only static sites has one.
- With analytics on, the webhost container holds data that cannot be rebuilt from git and config: its backup and a restore of it matter, and a restore rolls the visit data back with it.
- The portal is the first web face for people who are not administrators. It can only request sites, and every release still passes inspection.
