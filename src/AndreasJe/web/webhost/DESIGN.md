# Design

How webhost is built. What it does and the rules it keeps are in [SPEC.md](./SPEC.md); what it does for users is in [README.md](./README.md).

## Platform and sites

- **Boundary.** Community code only; no core edits. Proxmox is touched only through `cluster:lxc`, `pct exec` on the node that hosts the container (resolved with `pvesh` across the cluster's nodes, as core's node reader lists them), `pvesh` to read guest status and restore points, and `pvesm free` to delete a restore point.
- **One LXC per site**, unprivileged, Debian 13 (`debian-13-standard_13.6-1_amd64.tar.zst`). `nesting=1` (the `cluster:lxc` default): with `nesting=0`, systemd 257 boots `degraded` (`tmp.mount`, `run-lock.mount`, `dev-mqueue.mount` fail).
- **Declarations hold site settings**, not instance JSON (`config/declarations/<site>/website.json`).
  - Per-instance values the platform needs (domain, size, TLS) are passed to `install-module.sh` as `--field value` overrides.
  - `site-create.sh` sizes a site from its template's `defaults.size` with the declaration's `size` merged over it, and passes explicit cores, memory and disk. Core's deployment size (ADR-044) does not size sites.
  - The webhost container itself has the medium size (1 core, 2 GB, 16 GB); `webhost.json` has the small and large pairs (1 or 2 cores, 1 or 4 GB, 16 or 48 GB).
- **Files go into a guest with `cat`**, not `install /dev/stdin`: in an unprivileged container the host-side pipe cannot be reopened by path.
- **Secrets** are generated in the guest at `/etc/secrets/site.env` (0600) and escrowed with `module_secrets_file website <site>` when the platform provides it; otherwise a warning says they are not escrowed.
- **Proxmox notes.** Core sets a summary note on VMs only; the module sets the same layout on every container it manages (`set_guest_notes`) at install and update.
- **No SSH, no unused tools.** The SSH server, client and SFTP server, `wget` and the DNS lookup tools (bind9 with lmdb) are purged at install and on every update; `website/test.sh` fails if anything but `:80` listens beyond loopback. Core asks a container whether it has settled through `pct exec`, so no SSH is needed; the sites' own `test.sh` checks readiness.
- **Install order.** Caddy is configured before the site agent's first run: the agent checks a release through Caddy, and Debian's default Caddy page would pass a broken app.

## Web server and network

- **Caddy from `trixie-backports`** (2.11), signed by the Debian archive key, so there is no third-party key to pin. Trixie's own 2.6 lacks the `client_ip` matcher the admin-path rule needs. Caddy's admin API stays on its loopback default: Debian's `caddy reload` uses it.
- **CSP.** Runtime default, then the template (may only tighten), then the site's declaration `csp` (replaces whole directives: the operator's choice, validated per directive and source). HSTS carries no `includeSubDomains`: a site on an apex must not set policy for its sibling hosts.
- **Trusted proxies** in a site's Caddy are the platform proxy (`proxy_address`: the dmz zone's `.1`, from `zones.json`) and loopback, with `trusted_proxies_strict`. `X-Forwarded-For` from anyone else is ignored, so `adminPaths` and crawler verification see the real sender. Loopback stays trusted for the sites' own tests, which fake an outside client from inside the container.
- **Certificates.** Unset `public.tls` follows the environment's `dnsMode`. In a `wildcard` environment (core's certificate covers `<base>` and `*.<base>`), `site-create.sh` sets `http01` on names the wildcard cannot serve. `dns01` needs no inbound port; `http01` needs port 80 from the internet.
- **Egress.** `network:rules` cannot narrow a zone's `access-to` for one host, so each site filters its own outbound traffic with nftables (`runtimes/_guest/site-egress.sh`). This stops a compromised web process, which does not run as root; root in the container could remove it. Templates name extra hosts in `egress`.

## Releases, runtimes and databases

- **Release model.** `site-agent` polls the webhost container's mirror and assembles `/srv/site/releases/<rev>`:
  - `ls-remote` finds a new commit; a temporary clone is made only for it and removed after the export
  - `git archive` makes the release (so no `.git`), contains `subdir`, rsyncs with `--safe-links`
  - the `current` symlink is swapped atomically, `http://127.0.0.1/` is health-checked, a failure rolls back, three releases are kept
- **App releases.** Nothing is built in a site. For an app runtime the site agent restarts `site-app.service` after the swap and gives it `CHECK_WAIT` (30 s) to answer. `site-app-start` puts the release's `node_modules/.bin` on `PATH` and its `vendor/` on `PYTHONPATH`.
- **PHP runtime is native.** Debian PHP-FPM on a unix socket (`/run/php/php-fpm-site.sock`), MariaDB bound to 127.0.0.1, no Podman. WordPress core is unpacked from the pinned tarball; wp-cli configures and installs it.
- **PHP options.**
  - `options.docroot` sets the served directory; `options.cleanUrls` renders `try_files {path} {path}.php …` (`render_caddyfile`). Caddy ignores `.htaccess`.
  - Every release swap and rollback reloads PHP-FPM (`RELOAD=php*-fpm.service` from `runtimes/php/_php.sh`, run by `restart()` in the site agent), because FPM caches resolved script paths and would serve the previous release.
  - `runtimes/_db.sh` writes `DB_HOST` for every runtime; for PHP, `php_env` (`runtimes/php/_php.sh`) passes `DB_*` and `DATABASE_URL` to FPM as `env[]`.
- **Data dirs.** `options.dataDirs` (`website/declarations.schema.json`; `lib/validate.sh`: static refused, at most 20, relative paths inside the release) names release folders that hold app-written files.
  - `link_data_dirs` in `runtimes/_guest/site-agent.sh` links each to `/srv/site/data/dirs/<folder>`, seeds it from the repository on first use and chowns it to `DATA_OWNER` (`www-data` for php, `site` for node and python; set by `install_site_agent` in `runtimes/_common.sh`).
  - It runs on every new release and, when the setting is added without a new commit, on the live one; a path that resolves outside the release is refused.
  - The folders live outside the release, so they survive a push and are in the nightly backup.
- **Databases.** `runtimes/_db.sh` installs the template's database, binds it to loopback, and creates a user and database named after the site. MongoDB gets authorization on, a root user and the site's user. `db_check` opens the database with the site's own credentials in every test.
- **Database schema.** `options.dbInit` (`lib/validate.sh`, both schemas): a `.sql` or `.js` file inside the release.
  - `install_site_agent` writes `DB_INIT` and `DB_ENGINE` (the template's `database`) to `/etc/site-agent.conf`.
  - `db_init` in the site agent runs on each new release and on the live one. It skips when `DB_INIT` is empty or the engine is `none`, when the last result was `loaded`, or when the same file and release already failed, were refused or found missing. It refuses a path outside the release, counts tables as the site's own user (MariaDB `mysql`, PostgreSQL `psql`, MongoDB `mongosh`) and loads only at zero.
  - `db_state` writes `/srv/site/data/.db-init` (`loaded`, `not-empty`, `missing`, `refused`, `failed`).
  - `portal_dbinit` (request kind `dbinit`) sets or clears the option, updates the agent config, starts the agent and reports the result. The portal's Database card shows for templates with a database except WordPress.
- **Custom templates.** `lib/templates.sh` fetches each `templateSources` entry with `git fetch --depth 1 <repo> <commit>` (https only), refuses a source with any file under `templates/` other than `template.json`, checks each template (`template_check`: allowed keys, built-in runtime, CSP via `build_csp`, plain start command, at most ten egress hosts) and stores it in `config/declarations/webhost/templates/<source>-<name>/`. A template whose source is gone is removed unless a site still uses it.
- **Template guide.** Each `templates/*/template.json` has a `guide` ("What your site gets"), shown after a site goes live and on the site page: groups of `{group, items}`, with backticks for code. A flat list of lines still works for custom templates. `hint` is the "Good for" line on the template card.

## Packages, snapshots and canaries

- **Package snapshots.** A snapshot is a `snapshot.debian.org` timestamp, so every package version stays fetchable for as long as a lock names it.
  - apt-cacher-ng on the webhost container caches it (`ForceManaged`: no other upstream).
  - Sites trust the two trixie archive keys in `snapshots/keys/` (fingerprints in `snapshots/keys.txt`), not the template's keyring.
  - The lock lives on the webhost container (`/srv/webhost/www/snapshots/<runtime>.lock`, the previous one kept); `<runtime>-<ts>.versions` records what the canary ran.
- **Pins.** A template names the pins it needs (`wordpress`: `wp-cli`, `wordpress`; `mern`: `percona`, `percona-telemetry`).
  - For each candidate, `guest/webhost-upstreams.sh <key...>` resolves only the keys the runtime's templates in use need: latest wp-cli (GitHub release, SHA-512), WordPress (version API, SHA-1), Percona Server for MongoDB 8.0 and its telemetry agent (newest in Percona's trixie index; apt checks the signature).
  - A pinned file reaches the webhost container when the first site needs it (`artefact_ensure`), and a runtime's first lock is made when its first site is created (`lock_ensure`).
  - The result, over the runtime's current pins, goes to the canary as `WEBHOST_PINS` and into the lock as `PIN <key> <version> <file> <sha256>` lines when it passes.
- **Artefacts.** The webhost container serves pinned files from `/srv/webhost/www/artefacts/`; the site checks the SHA-256 from its runtime's lock before use.
- **Canaries.** One suspended website instance per runtime in use (a site of a new runtime gets one on the next webhost update), with content from `fixtures/`, on the heaviest template in use for that runtime (`CANARY_ORDER` in `install.sh`: `wordpress`, `lamp`, `php-app`, `mern`, `pern`, `node-app`, `django`, `python-app`, `static`).
  - An update creates it after the first site of that runtime exists, recreates it when the heaviest template changes, and removes it when no site uses the runtime; the install creates none. A canary is tested right after it is created.
  - When a lock is older than 20 hours, the webhost update takes a candidate (a timestamp and the latest pins), resumes the canary, runs `update-module.sh` with `WEBHOST_SNAPSHOT` and `WEBHOST_PINS` set and then `test-module.sh`, promotes on success, logs `canary-failed` otherwise, and suspends the canary again.
  - The first lock of a runtime is promoted without a canary (`SOURCE=bootstrap`).
  - `canary_no_backup` (`install.sh`, every update) turns a canary's backups off (`backup-manager modify --enabled false`, `backup-manager delete`) and records why (`--reason`, kept as `backup.reason`); `backup-manager reconcile --apply` then takes it out of the shared job (#972).
- **Update wave.** The first site that fails to upgrade to a lock writes `<runtime>.halt` on the webhost container. Later sites skip their package step for that lock and print `DEFERRED`. A retry that succeeds, or a new promoted lock, clears it.
- **Git mirrors.** The webhost container keeps a bare mirror of each declared repo (30 s timer, https only), served over git's dumb HTTP protocol. The cicd side writes the list from the declarations. Content of a new commit is live within about two minutes.

## Logs and growth limits

- **Log shipping.** Sites and the webhost container ship their journal through core's journal client (Alloy, `logging:logs`, #903).
  - `install_log_shipper` (`runtimes/_common.sh`, called by `install.sh`, `update.sh` and the site install) applies core's `apply_log_shipping_debian` from `~/bin/log-shipping.sh`, so a new site ships from its first install, and removes leftover shipper units. The client brings core's 5-minute heartbeat line, which `tests/e2e.sh` looks for in Loki.
  - The package comes from `apt.grafana.com`: `guest/acng.conf` passes that one host through (`PassThroughPattern: ^apt\.grafana\.com:443$`) and `packages_apply` (`lib/webhost.sh`) sets `Acquire::https::Proxy::apt.grafana.com` to the apt cache, so sites still have no internet egress.
  - Core pins the version; it is outside the package snapshots and the canary.
  - The client pushes over TLS (port 3111) signed by the site's CA: `install_site_ca` puts `~/config/site-ca.pem` in the guest under `/usr/local/share/ca-certificates/tappaas/`, as core does over SSH on Debian hosts, and restarts the client when the bundle changes.
  - A failed apply only warns: the journal stays on the guest.
- **Growth limits.** `install_guest_hygiene` (`runtimes/_common.sh`, every install and update):
  - `journald_conf` caps the local journal: 64M on disk, 16M in memory, `MaxRetentionSec` from `retention.siteLogDays` (default 7), one vacuum per run
  - apt's package cache is turned off (`Keep-Downloaded-Packages "false"`, cache cleaned after dpkg)
  - the agent, egress and mirror units use `LogLevelMax=notice` and log only events, so a run that changes nothing writes nothing
  - no git clone is kept (see Release model)

## Manager

- **Layout.** `webhost-manager` is bash (ADR-035 D2 layout: `manager/webhost-manager/` with `install.sh`, `update.sh`, `test.sh`, `help.json` for `--help --json`).
- **Declaration.** It seeds its declaration from the release file on first use, adopting every deployed site, and merges keys a later release adds.
- **Validation.** `lib/declaration.jq` validates ADR-038 D1's subset and names each finding's path; a finding inside `sites[i]` blocks that site only.
- **Applying.** Changes to `public` and `size` go through `module-manager modify`; the rest through the site's update. A failed apply puts the site's declaration back.

## Portal

- **Files.** `guest/webhost-portal.py` (`tappaas-webhost-portal.service`, port 8080) is the HTTP handler and routing only, including the not-found page (`fail()`). Pages live in `guest/portal_*.py`, pushed by `install.sh` to `/usr/local/lib/webhost-portal/`:
  - `portal_core.py`: shared helpers, `STYLE`, the Umami client with active, realtime and event values, the time helper, pills, builders
  - `portal_home.py`: Sites dashboard and list
  - `portal_site.py`, `portal_new.py`, `portal_request.py`, `portal_analytics.py`
  - `portal_admin.py`: Administration
  - `portal_geo.py`: map data
- **Rights.** It runs as `webhost-portal`, which shares only the uploads folder with the mirror (group `webhost-upload`); the deploy tokens are readable by `webhost-mirror` alone. It writes only request files and uploads under `/srv/webhost/portal/`. It accepts connections from the firewall only and verifies `X-Authentik-Jwt` (HS256 with the gate provider's secret from `/etc/webhost/portal-gate.json`, audience, issuer, expiry); forms carry a CSRF token. Settings are in `/etc/webhost/portal.json`.
- **Access.** The core service `identity:accessControl` with `gateGroups` `["webhost","installer"]` puts the Authentik gate in front; `webhost` members see their own sites (limit 10), `installer` members all.
- **Look.** All styling is inline in `STYLE` (`portal_core.py`), in the same visual language as the TAPPaaS console, but the portal stands alone.
  - Layouts follow container width: top bar with a Menu below 1000 px, side menu from there; the sites list is cards below 760 px and a table above.
  - The CSP has no scripts and no web fonts (system font stacks). Form behaviour is CSS `:has()`.
  - Times are relative, the exact UTC time in the title.
  - The home page sums analytics over the sites that count (states all, some, none), refreshes every 60 s and adds pages being viewed now from Umami's realtime data.
  - The site page runs in this order: header, status and findings, how to update and recent pulls, visitors, last inspection, backups (one radio form, one confirm), what your site gets (folded), danger zone.
  - The Owner column shows for installers.
  - The page text for each inspection rule is in `RULES`; add a rule there when `guest/webhost-inspect.py` gains one.
- **User menu.** `page()` renders a no-script `<details class="user">` behind the signed-in name (desktop) or avatar (phone): who is signed in, the role (Installer or Site owner) and Log out, which goes to Authentik's `/outpost.goauthentik.io/sign_out` and ends the session. The side menu has Sites, and Administration (Settings, Health, Security) for installers.
- **Visitor map.** The home page draws where visitors come from as inline SVG (no script, no image request, so the portal's CSP holds).
  - `guest/portal_geo.py` holds one path per country, the canvas size and a view box per region. `tests/portal/pages/world_map.py --write` generates it from Natural Earth's 50m admin-0 countries (public domain, pinned tag), Miller projection, simplified per country.
  - `?map=world|europe|north-america|south-america|africa|asia|oceania` picks the view and keeps the other query values; an unknown value gives the world.
  - Each country's `<title>` names its visitors and share; fills use the same five steps as the legend.
- **Request logs.** While the sync creates or restores a site it pushes the log to `/srv/webhost/portal/logs/<request>.log` every 10 s.
  - `log_clean` strips colour codes and hides values after `password`, `secret`, `token` and `api_key`; `log_error` extracts the failure line.
  - The request page shows a result block on top, the pipeline as a folded stepper, a plain-language log and the whole log only under "Show technical log".
  - A failed create can be tried again: `POST /requests/<id>/retry` writes a new request under the same owner, unless the request had a token or a package, which the sync does not keep; those go back to the form (`/new?from=<id>`), prefilled without secrets.
- **Pull log.** `guest/webhost-mirror.sh` touches `/srv/webhost/inspect/<site>.fetched` after each successful fetch and appends each inspected revision to `<site>.history.jsonl` (`rev`, `checked`, `verdict`, `rules`; the last 20). The site page shows them as Recent pulls.

## Portal sync

`webhost-manager portal sync` (`lib/portal.sh`) runs every minute from the user timer `webhost-portal-sync.timer` (lingering on).

- Writes the portal's settings, refreshes the gate key hourly from Authentik's API (`~/.authentik-credentials.txt`) and writes `sites.json`.
- Looks up each request's user in Authentik (`portal_user_groups`: `core/users/?username=`, exact and active only) and replaces the request's `groups` with Authentik's; an unknown user is rejected, and when Authentik cannot be asked the request waits. `WEBHOST_TEST_IDENTITIES` names a file to use instead, for the end-to-end suites.
- Validates each request, adds the site with `owner`, asks for its inspection and calls the site create only on a pass. A blocked inspection rejects the request with the findings.
- Request kinds (the `portal_sync` case list): `create`, `delete`, `token`, `analytics`, `crawlers`, `dbinit`, `restore`, `webhost-settings`, `backup-delete`; anything else is rejected. Delete needs the owner or an installer and archives the site.
- Afterwards it lists the restore points (`portal_backups`), writes `sites.json` and `health.json`.

`webhost-manager portal checks` runs every 10 minutes from `webhost-portal-checks.timer`, with its own lock: the crawler statistics (`portal_crawler_stats`) and the platform checklist (`portal_baseline`), so slow reads never hold up requests.

## Inspection

- **Flow.** `guest/webhost-mirror.sh` keeps a private copy per site in `/srv/webhost/mirror`, runs `guest/webhost-inspect.py` on each new revision of the ref, writes `/srv/webhost/inspect/<site>.json` and publishes to `/srv/webhost/www/git` only on a pass.
- **Rules.** Blocks: server code and ELF in a static site, links out of the release, files over 100 MB, a release over 2 GB, PHP web-shell patterns, secrets, critical vulnerabilities. Everything else is a warning.
- **Vulnerabilities.** OSV-Scanner over lockfiles (`composer.lock`, `package-lock.json`, yarn, pnpm, `requirements.txt`, `poetry.lock`, `uv.lock`); CVSS 9 or higher blocks. `node_modules` and `vendor` are not pattern-scanned.
- **OSV-Scanner** is fetched from its latest release and checked against the project's SHA-256 list on every webhost update.
- **Accepted findings.** `inspection.accept` in a declaration lists rule names and advisory ids accepted on purpose.
- **Deploy tokens.** `webhost-manager site token`, or the portal via `/srv/webhost/portal/tokens/<request>` (taken and removed by the sync), store them in `~/.webhost-tokens/<site>`. `mirrors_sync` copies them to `/etc/webhost/tokens/` (0640, group `webhost-mirror`), and the mirror sends one as `http.<host>.extraHeader` through the environment, never on a command line.
- **Alert.** A block logs `inspection-blocked site=… rules=…`, matched by an alert rule on the webhost container (capture `site`).
- **Scheduled scan.** `guest/webhost-rescan.sh` (`tappaas-webhost-rescan.timer`, user `webhost-mirror`, on the schedule `security.scanEvery` sets: a drop-in `schedule.conf` written by `webhost_scan_schedule` at install, update and when Settings changes it; daily 05:30 by default; after publishing, the mirror appends the site to `/srv/webhost/inspect/.rescan-queue`, which `tappaas-webhost-rescan-queue.path` hands to `webhost-rescan --queue`, outside the mirror's loop) exports each site's served revision and runs `webhost-inspect --vulns <dir> <runtime> <accepted> <sbom>`: dependencies only, written to `/srv/webhost/inspect/<site>.vulns.json` (`scanned`, `reason`, `packages`, `findings`, `critical`, `high`, `other`, `accepted`). A critical advisory not in the previous file logs `vulnerability-found site=… ids=…`.
- **Browser libraries.** `webhost-inspect` loads RetireJS's database, `/var/lib/webhost/jsrepository.json` (fetched by `install.sh` on every install and update; kept when a fetch fails), compiles each library's `filename`, `uri` and `filecontent` patterns (`§§version§§` → `[0-9][0-9.a-z_\-]+`) and its `hashes`, and matches `.js` files and the `<script src>` addresses of pages; `package@version` on npm CDNs maps through the library's `npmname`. Versions compare as RetireJS does (`at_or_above`). Findings are grouped per library version with every place it is used (`files`). They always `warn`, at inspection and in the scheduled scan; a critical one is counted with the high findings and raises no alert.
- **SBOM.** The same run writes `/srv/webhost/inspect/<site>.sbom.json` (OSV-Scanner, CycloneDX 1.5) for the lockfiles, adds a component per browser library version, and removes the file when there is neither. The portal serves it at `/sites/<site>/sbom` to the owner and installers.
- **Portal.** `guest/portal_security.py`: the Security page, the Health card, the site page's Dependencies card and the home page's "vulnerable" row.
- **Ingest.** `guest/webhost-ingest.py` builds a site's repository from uploaded packages (`.zip`, `.tgz`, `.tar.gz`, up to the portal's upload limit `portal.maxUploadMb`, default 100 MB) for sites with `source.upload: true`. It refuses absolute paths, `..`, links out of the package, device files, and more than 2 GB or 50,000 files; each upload becomes a commit the mirror inspects.

- **Unlisted dependencies.** `assess()` in `webhost-inspect` runs OSV-Scanner at most twice per release: over its own lockfiles, and over lockfiles it writes into a temporary directory for what none lists (`server/composer.lock` from `installed.json` and the PHP version constants, `server-py/requirements.txt` from `dist-info`, `server-node/package-lock.json` copied from npm's hidden lockfile, `browser/package-lock.json` for exact CDN versions RetireJS does not name). Findings name where each package was found. `--all-packages` gives every package, which the SBOM lists; webhost writes the SBOM itself.
- **Platform settings.** `portal_baseline` (`lib/portal.sh`) runs `runtimes/_guest/site-baseline.sh <runtime>` in every running site through `pct exec` when `/srv/webhost/portal/baseline.json` is older than 6 hours; the webhost install marks the file stale so the next sync checks again. The script uses `ss`, `nft`, `mariadb`, `psql` and `systemctl` read-only and prints `[{id, title, ok, detail}]`.

- **Canaries in the health report.** A canary is suspended and its backup is off with a reason, which the platform reports as a decision. Where `backup-manager` takes no reason, `canary_no_backup` runs `health-manager ack lxc/canary-<runtime> --sticky` with a note on every update; once the reason is recorded it lifts that acknowledgement (`health-manager unack`).

## Site state

- `portal_sites` reads each guest's real status once per sync (`pvesh get /cluster/resources` from the first node that answers). A site whose config carries the platform's `suspended` mark but whose guest runs is shown as live with `recorded_suspended` (started outside `module-manager resume`, so the nightly update skips it; installers see it under Needs a person). A guest stopped without the mark is `stopped`. When no node answers, the recorded mark decides.

## Backup and restore

- `site backups` lists restore points from Proxmox (`pvesh` storage content), because `pbs-controller list` counts VM backups only; backups are the platform's nightly job.
- `site restore` runs `backup-manager restore restore <site> --backup-id … --storage …` into the site's own VMID, starts the container and runs `update-module`.
- `site delete` archives the module (config and VMID kept, `status: archived`) and writes the declaration entry to `~/config/webhost-deleted/<name>.json` (`deleted_record`, `WEBHOST_DELETED`).
- Restoring a deleted site restores into that same VMID, so it keeps its name, MAC and address, then puts the entry back in the declaration, resets the status and runs `update-module`. A site deleted with `--remove` cannot be restored.
- `mirrors_sync` writes `/etc/webhost/retain.list`; `guest/webhost-mirror.sh` keeps the private mirror and inspection result of every site on it, so a deleted site can come back. Deploy tokens (`~/.webhost-tokens/<site>`) survive a delete for the same reason.
- Changes after the backup are lost.

## Analytics

`lib/analytics.sh` (D25).

- **Sync.** `analytics_wanted` is true when a declared site has `options.analytics`; `analytics_sync` then runs `analytics_ensure` and `analytics_register`, otherwise `analytics_stop` (service and backup timer off, data kept). `install.sh`, `update.sh` and `webhost-manager analytics sync` call it.
- **Install.** `analytics_closure` builds `nixpkgs#umami` on the mothership; `analytics_copy` sends the closure's missing store paths into the container with `tar` over `pct exec`; it is linked at `/opt/webhost-analytics/umami`.
- **Service.** `webhost-analytics.service` runs as user `webhost-analytics` on `127.0.0.1:3000` (hardened unit), against Debian's PostgreSQL (role and database `umami`); secrets are in `/etc/webhost/umami.env` (0600).
- **Accounts.**
  - `analytics_accounts` replaces Umami's first-start `admin`/`umami` password (stored in `/etc/webhost/umami-admin.json`, 0600).
  - It creates the view-only user `webhost-portal` in the team `webhost` (`/etc/webhost/portal-umami.json`, 0640, group `webhost-portal`).
  - `analytics_register` creates a Umami website per site and writes the map `/etc/webhost/analytics-sites.json` (site to website id, 0644).
- **Backup.** `webhost-analytics-backup.timer` runs `pg_dump` at 01:30 into `/srv/webhost/analytics/backup`, 14 kept.
- **Retention.** `guest/webhost-analytics-prune.py` (`tappaas-webhost-analytics-prune.timer`, daily 03:40, user postgres) reads `retention.analyticsMonths` from `portal.json`. At 0 it exits. Otherwise it deletes `event_data`, `revenue`, `website_event` rows and sessions with no remaining events (and their `session_data`) older than the cutoff, in one transaction (`--dry-run` only counts).
- **Tracker route.**
  - In `guest/Caddyfile`, `/_a/*` strips the prefix and proxies only `/script.js` and `/api/send` to Umami; the rest is 404.
  - `render_caddyfile` adds `handle /_a/*` proxying to the webhost container for a site with `options.analytics` (`push_caddyfile` passes `WEBHOST_HOST`), so the site's CSP stays `'self'`.
- **Toggle.** `portal_analytics` (`lib/portal.sh`, request kind `analytics`, owner or installer) sets `options.analytics`, rewrites the website declaration, re-renders the site's Caddyfile and reloads Caddy gracefully (`site_caddy` → `push_caddyfile`), runs `analytics_sync` and `site_analytics_pages`. On failure the previous setting is restored. No site update, no restart. The request has its own stepper (New, Applying, Done); the form is guarded by a CSS `:has()` confirm checkbox.
- **Script line by runtime.**
  - static: `ANALYTICS_TAG` in `/etc/site-agent.conf` (`analytics_tag`); `tag_pages` in `runtimes/_guest/site-agent.sh` inserts it before `</head>` in every `.html`/`.htm` of a release (marker `<!-- webhost-analytics -->`, redone only when the line changes)
  - PHP: `php_analytics` (`runtimes/_common.sh`) writes `/etc/php-webhost-analytics.php` and sets `auto_prepend_file` in the FPM pool, which buffers output and inserts the line in HTML responses only (`php_env` keeps it across updates)
  - Node and Python: the owner
- **Portal reading.** The `Umami` class in `portal_core.py` reads `/stats` and `/metrics` with the view-only account, through `Umami.cached` (one hour). The home page is the overview (`/analytics` redirects to `/`); the per-site page is `/sites/<name>/analytics` (24h, 7d, 30d, 90d). Country names come from Umami's `intl` file.

## Crawlers

`lib/crawlers.sh` (D27) over the pinned list `website/crawlers.json` (`id`, `name`, `operator`, `category`, `ua`, `ranges` URL or null, `robotsOnly`).

- **Ranges.** `crawlers_refresh` (install and update) fetches each published range list into `~/config/webhost-crawler-ranges.json` (`CRAWLER_RANGES`; `fetched` and `ranges` per id). A list is kept on a failed fetch and accepted at 1 to 5000 valid prefixes.
- **Caddy rules.** `crawlers_caddy <policy>` prints site-block lines for `render_caddyfile` (`options.crawlers`, default `allow`):
  - per crawler a `header_regexp User-Agent (?i)<ua>` matcher
  - with ranges fetched less than 7 days ago: `client_ip` matchers, `log_append crawler <id>:verified|claimed`, and `respond 403` for the not-in-range match
  - without: `crawler <id>:unverified`
  - a blocked category adds `respond 403` for the crawler; every refusing matcher excludes `/robots.txt`
  - `robotsOnly` entries have no matcher
- **robots.txt.** `crawlers_robots` makes the policy's `User-agent` rules with `Disallow: /`; `install_site_agent` passes it as `ROBOTS_BLOCK`. `robots_file` in `runtimes/_guest/site-agent.sh` writes it, then the release's own `robots.txt` (or `public/robots.txt`), to `/srv/site/data/.robots`; `render_caddyfile` serves `/robots.txt` from there when a policy blocks anything.
- **Validation.** `validate.sh` and both schemas accept `allow`, `no-training`, `no-ai`.
- **Toggle.** `portal_crawlers` (request kind `crawlers`) sets or clears the option (the entry keeps no key for `allow`), rewrites the declaration, re-renders the Caddyfile and reloads Caddy (`site_caddy`), runs `site_robots`. On failure the previous policy is restored. No update, no restart.
- **Statistics.** `portal_crawler_stats` runs `crawlers_stats_program` over `journalctl -u caddy --since -7d` in each running site and writes `/srv/webhost/portal/crawlers.json` (with `crawlers_catalog`) at most every 30 minutes or after a policy change; `guest/portal_site.py` shows it in the Crawlers card.

## Administration

`guest/portal_admin.py` serves `/admin/settings` and `/admin/health`, and `guest/portal_security.py` `/admin/security`, to members of `admin_groups` only (other users get the 403 page; `page(admin=True)` adds the Administration menu group).

### Settings

- A Settings POST writes a request of kind `webhost-settings` with the changed whitelisted fields (`siteLimit`, `maxUploadMb`, `snapshotRefresh`, `analytics`, `crawlers`, `archiveUnlisted`, `backupPrune`, `siteBackups`, `deletedSiteBackups`, `analyticsMonths`, `siteLogDays`, `environments`).
- `portal_webhost_settings` (`lib/portal.sh`) re-checks the requester's groups, validates ranges, rewrites `webhost-manager.json` through `hm_write` (the manager's schema check), pushes `portal.json` (`portal_push_conf`) and, when a `siteDefaults` value changed, renders again the sites that set none of their own (`portal_defaults_apply`).
- `portal.siteLimit` and `portal.maxUploadMb` are in the manager schema; the portal reads the upload limit from `portal.json` on every request.
- Retention (`retention` in the schema):
  - `portal_retention_apply` runs `backup-manager modify <site> --retention` for every deployed site on a change and for each site `portal_create` makes
  - `portal_backups` lists only deleted sites inside `deletedSiteBackups` days and `portal_restore` refuses older ones
  - `retention.siteLogDays` is read by the site journal drop-in (see Logs and growth limits); `retention.analyticsMonths` by the analytics clean-up

### Backup clean-up

`lib/backups.sh` (D28).

- **Plan.** `backups_plan` returns the actions as JSON:
  - per live site and canary, the restore points (`site_backups`) older than the period (`backups_period_days`: d/w/m/y, m = 30, y = 365; the declaration's `siteBackups`, else `backup-manager resolve`), except the newest `BACKUPS_MIN_KEEP` (1)
  - none kept for a canary whose `backup.enabled` is false (`backups_keep`)
  - per deleted-site record older than `deletedSiteBackups`, a `purge`, only when the VMID is in `siteVmidRange`, not used by a live site or canary and not by a guest in `pvesh get /cluster/resources` (unreadable counts as in use)
- **Apply.** `backups_apply` re-checks each action (volume matches the VMID and the backup storage, VMID owned by a declared site, canary or record, volume not among the newest), then runs `pvesm free <volid>` over ssh on the webhost node, or `backup-manager purge <vmid> --yes` and removes the record. It logs `backup-pruned` to the journal (and `BACKUPS_LOG`).
- **Command.** `webhost-manager backups prune [--apply] [--json]` previews or applies; `--apply` acts only while `retention.prune` is not false (declaration, schema, Settings checkbox `backupPrune`).
- **Timer.** `install.sh` and `update.sh` write `webhost-backups-prune.timer` (user timer, 04:15, `Persistent`) running it with `--apply`.
- **Health.** `portal_health` adds a `prune` section (`backups_prune_summary`: counts, size, `enabled`; plan cached 6 h under `~/.cache/webhost`) that the Retention card shows as Next clean-up.
- **Manual delete.** The request kind `backup-delete` (`portal_backup_delete`) is installer-only, refuses the newest backup and a volume of another VMID, and deletes through `backups_apply` with a one-item plan. The site page shows it as a form with a `:has()` confirm checkbox.

### Health

`portal_health` writes `/srv/webhost/portal/health.json` on every sync (journal part cached 10 minutes). The Health page judges it at render time, and takes backups from `backups.json`.

## Environments

- **Schema.** `environment` is optional in `website/declarations.schema.json`, the manager schema's site entry (immutable) and `lib/validate.sh`; absent means `defaultEnvironment`. The manager schema's `environments` (`propertyNames` and `additionalProperties`, which `lib/declaration.jq` checks) holds `groups` per environment.
- **Create.** `lib/site-create.sh` reads the environment, refuses one without `domains.primary`, takes the wildcard decision (own `http01` outside `*.<primary>` when `dnsMode` is wildcard) from it, and passes `--environment <env>` next to `--instance <site>` when it is not the default. In `copy-update-json.sh`, `--instance` names `config/<site>.json`, the environment is persisted on it, and the `-<env>` suffix applies only without an instance.
- **Portal data.** `portal_environments` (`lib/portal.sh`) reads `config/environments/*.json` with domains, adds the groups and the default; `portal_settings` publishes `environments` and `default_environment` next to `base_domain`. `portal_sites` adds `environment` per site.
- **Checks.** `portal_address` is the mothership's check of a create request (`portal_create` rejects with its message); it stores `environment` in the site's entry only when it differs from the default.
- **Settings.** `webhost-settings` accepts `environments` (`{env: [groups]}`, empty removes the entry).
- **Pages.**
  - `guest/portal_new.py`: with one usable environment and no aliases the form has a single `domain` field. Otherwise it has `addr` (under/own), `subdomain`, `domain_base` (a `<select>` with an `<optgroup>` per environment when several) and, for an own domain, `domain` and `environment`; the own-domain fields appear through CSS `:has()`.
  - `guest/portal_home.py` filters with `?env=`.
  - `guest/portal_admin.py` has the Environments card (`env_groups_<env>`).

## Platform behaviour

| Item | Behaviour |
|---|---|
| `nesting=0` on Debian 13 | boots `degraded` (three mount units fail), so sites keep `nesting=1` |
| `backup:vm` for a container | install adds the container to the daily backup job (canaries are taken out of it); restore is `webhost-manager site restore` (`tests/e2e-restore.sh`) |
| Restore points | read from Proxmox storage content (`pvesh`), which also lists an archived site's backups |
| DMZ egress | the zone allows the internet; `network:rules` adds exceptions but cannot narrow it per host, so sites filter outbound traffic in the guest. The logging host's ports 3101, 3111 (the journal client's TLS push) and 3120 (metrics) are reached through the `logging:logs` pinhole; Grafana's package repository is the one host the apt cache passes through |
| CVE scan | `health-manager scan` covers NixOS closures and OCI images, not Debian containers |
| `forgejo:repo` for a container | not used: the webhost container mirrors each repository over HTTPS and sites pull from it |

## Layout

```
webhost.json install.sh update.sh test.sh delete.sh    webhost module
webhost-alerts.json website/website-alerts.json       alert rules (ADR-039)
SPEC.md                                               specification
webhost-components.json website/website-components.json   CVE decisions for the platform's scan (platform ADR-047)
webhost-manager.json manager/webhost-manager/          the manager, its schema and release declaration
guest/          files for the webhost container (mirror, webhost-inspect.py, webhost-rescan.sh, webhost-ingest.py, webhost-analytics-prune.py, webhost-portal.py, portal_*.py, Caddy, apt-cacher-ng)
services/       packages/ (webhost:packages)
snapshots/      keys/ keys.txt pins.list percona.pin <runtime>.packages
fixtures/       canary and test content (static, php, node, python)
lib/            common.sh webhost.sh analytics.sh crawlers.sh backups.sh validate.sh declaration.jq csp.sh templates.sh site-create.sh media-sync.sh portal.sh
runtimes/       _preamble.sh _common.sh _app.sh _db.sh _guest/ static/ php/ node/ python/
templates/      static/ wordpress/ php-app/ node-app/ python-app/ lamp/ pern/ django/ mern/
website/        website.json install/update/test/delete.sh declarations.schema.json crawlers.json
examples/
docs/           screenshots/ (the README's, made by tests/portal/pages/screenshots.py)
tests/          unit.sh crawlers.sh portal/ (unit tests; pages/ holds the page tools) e2e.sh e2e-manager.sh e2e-presets.sh e2e-portal.sh e2e-admin.sh e2e-restore.sh e2e-analytics.sh e2e-crawlers.sh e2e-security.sh
```

## Tests

| Suite | Needs | Covers |
|---|---|---|
| `tests/unit.sh` | nothing | declaration validation, CSP rules, Caddyfile rendering, the certificate rule, release and rollback, the journal client (apt cache pass-through), the egress rules, the repo mirror, custom template rules, `options.analytics` validation, the `/_a/` route (absent unless asked), the site agent's `tag_pages` and `db_init`, and a "portal pages" section running `tests/portal/test_*.py` (core, home, site, new, request, analytics, admin, retention, security) |
| `tests/crawlers.sh` | nothing | the crawler list, policies, Caddy rules (every refusal excludes `/robots.txt`), `robots.txt`, range refresh and log statistics; also run by `tests/unit.sh` |
| `manager/webhost-manager/test.sh` | nothing | the declaration schema, `--help --json` |
| `tests/e2e.sh <public-repo.git>` | a cluster with `webhost` | static and WordPress sites: install, update, restart, media, the journal and a heartbeat line reaching Loki, content changes, snapshots and egress (a corrupted cached `.deb` is refused), the delete guard |
| `tests/e2e-manager.sh` | a cluster with `webhost` | three declared sites (one invalid), modify, an immutable change refused, quarantine, orphaned |
| `tests/e2e-presets.sh [log-dir] [preset...]` | a cluster with `webhost` | one fixture site per app template and preset: created, health and database checked, removed |
| `tests/e2e-restore.sh [log-dir]` | a cluster with `webhost` | one throwaway site: backup, in-place restore, delete, listed as restorable, restored |
| `tests/e2e-portal.sh` | a cluster with `webhost` | the portal: requests, inspection and delete, end to end |
| `tests/e2e-admin.sh [log-dir]` | a cluster with `webhost` | `webhost-settings` requests: refused for a non-installer, out of range or unknown; a valid change reaches the declaration and `portal.json`; `health.json` is written; settings put back |
| `tests/e2e-crawlers.sh [log-dir]` | a cluster with `webhost` | one throwaway site: a crawler from its operator's addresses is served and logged `verified`, one from elsewhere is refused, `/robots.txt` is never refused, a crawler without published addresses is served; a `no-training` portal request refuses training crawlers, still lets search in and writes `robots.txt`; statistics reach the portal's file; the policy is lifted |
| `tests/e2e-security.sh [log-dir]` | a cluster with `webhost` | one throwaway PHP site without a lockfile: scanned after the publish, the SBOM lists a library copied into the code, a Composer package and a browser library from a CDN, a browser library only warns, the SBOM download, a new release replaces the result; the platform checklist reports a setting that is off and sees it back; a stopped, a suspended and a started-outside-resume site show their real state |
| `tests/e2e-analytics.sh [log-dir]` | a cluster with `webhost` | one throwaway site: analytics on through a portal request, site registered in Umami, tracker served on the site's domain under `/_a/`, a page view accepted and read back with the portal's view-only account, only the tracker and its endpoint reachable through `/_a/`, analytics off removes the route and stops the service when no site is left |

The e2e suites use throwaway sites only and remove them.
