# TAPPaaS webhost module: specification

| | |
|---|---|
| **Version** | 0.26 (module version 0.26.0) |
| **Date** | 2026-12-13 |
| **Status** | Production: in use on a TAPPaaS cluster, upgraded in place by the platform's update. The declaration follows ADR-038, which is still under review; a change to it comes with a conversion in the update. Unit tests, the platform's module tests and the end-to-end suites pass on a TAPPaaS cluster; the suites cover the site lifecycle, presets, manager, portal, administration, restore, analytics, crawlers and security (scan, SBOM, platform checklist, site state) |
| **Authors** | see [AUTHORS.md](AUTHORS.md) |
| **Scope** | Community module `src/AndreasJe/web/webhost`: the `webhost` module and the `website` module it ships |
| **Builds on** | ADR-007b (Apps), ADR-007f (Manager → Controller → Service), ADR-020 (declared-field changes), ADR-023 (proxy access rules), ADR-035 (module managers), ADR-038 (declarations; under review), ADR-039 (alert rules), ADR-044 (deployment sizes) |
| **Changelog** | [CHANGELOG.md](CHANGELOG.md) |

This specification says what the module does and the rules it keeps. How each part is built is in [DESIGN.md](DESIGN.md); installing and operating it is in [INSTALL.md](INSTALL.md); what users get is in [README.md](README.md). Section headings carry the decision ids (D1–D30) that code comments and the other documents refer to; the index is in section 22.

## 1. Summary

webhost hosts many small websites on a TAPPaaS installation: static sites, WordPress, and PHP, Node.js and Python applications, some with a database of their own.

- Each site is its own unprivileged Debian 13 container in the `dmz` zone, with no SSH and outbound traffic filtered to a short list.
- Content comes from a git repository or an uploaded package. Every new release is inspected before it can go live, and every live release, static sites included, is scanned again on a schedule for known vulnerabilities in its dependencies and browser libraries, with an SBOM per release.
- Operating system and runtime packages come from dated Debian snapshots that a test site (a canary) runs before any real site gets them.
- A portal lets people who are not administrators create and run their own sites. It holds no rights: it files requests that the mothership checks and carries out.
- Visitor analytics (cookie-free), crawler control, backups with restore, retention and an administration area for installers are part of the module.

**webhost is where you deploy, not where you develop.** A release is finished files, or an app with its dependencies included. Nothing is built on the platform.

## 2. Principles

1. **One site, one container.** A compromised site is confined to its own container and the few destinations it is allowed.
2. **Nothing unreviewed goes live.** Content is inspected before publication; packages are tried on a canary before rollout. WordPress, whose code is not the owner's release, is the exception (7.5).
3. **Sites need nothing from the internet.** Packages, content and their logs' transport all go through the webhost container or the platform; WordPress alone reaches `wordpress.org` for its updates (7.5).
4. **The portal holds no rights.** Every change it asks for is validated again on the mothership, which looks up who is asking.
5. **Small by default.** A cluster runs only what its sites need, and a site's disk does not grow with its own logs or history.
6. **The platform's verbs first.** Sites are ordinary module instances: backed up, updated, restored and deleted by the platform. The module fills a gap itself only until the platform closes it (section 18.3).
7. **Plain words for owners.** Every page states the situation, what to do next and whether the live site is affected.

## 3. Scope

**In scope**

- Static sites, WordPress, and PHP, Node.js and Python apps, with an optional database (MariaDB, PostgreSQL, MongoDB) per site.
- Publishing from git (any HTTPS host, private repositories with a deploy token) or from uploaded packages.
- Release inspection, scheduled vulnerability scanning and SBOMs of live releases, a platform settings checklist per site.
- Package supply from Debian snapshots, canary testing and staged rollout.
- The site portal with its Administration area; the `webhost-manager` CLI.
- Visitor analytics, crawler visibility and policy, backups, restore, retention and clean-up.
- Sites in any TAPPaaS environment that has public domains.

**Out of scope**

- Building: no build steps, editors or shells in sites.
- Outbound internet from sites (WordPress's own update host excepted), mail from sites, SSH into sites.
- Other runtimes (Ruby, Go, Java) and containers inside a site.
- A web application firewall: inspection checks releases, not requests, and crawler control is not a firewall.

## 4. Architecture

### 4.1 Components

| Component | Where | What it does |
|---|---|---|
| `webhost` module | one container per installation (VMID 630 by default, `dmz`) | package cache, snapshot store, git mirrors, inspection and scanning, the portal, visitor analytics |
| `website` module | one container per site (`install-module.sh website --instance <site>`) | the site's web server, runtime, database and site agent |
| `webhost-manager` | the mothership (`tappaas-cicd`) | the manager per ADR-035: the declaration of all sites, reconcile, the portal sync, snapshots and canaries, backup clean-up |
| Canaries | one stopped site per runtime in use | try each new package snapshot before any site gets it |
| Service `webhost:packages` | provided by `webhost` | the package source sites depend on |

`module delete webhost` is refused while any site other than its canaries exists. (D1)

### 4.2 A release, from push to live

```
git push / upload ──► webhost container                      site container
                      private mirror ─► inspection ─► served repo ─► site agent (60 s)
                                        │ block: stays here         releases/<rev>, swap `current`,
                                        ▼                           check it answers, else roll back
                                    portal + alert
                                    scheduled scan of the served revision ─► vulnerabilities, SBOM
```

### 4.3 Who changes what

- The **mothership** owns the declaration and runs every platform verb (install, modify, delete, restore, backup).
- The **webhost container** owns content flow (mirror, inspection, publication) and package supply (cache, snapshot store).
- A **site** owns only its release swap, its database and its web server.
- The **portal** writes request files and uploads, and reads state files. Nothing else.

## 5. Base and versions

| Part | Source |
|---|---|
| Container OS | Debian 13 (trixie), the stock `cluster:lxc` template |
| Web server | Caddy from trixie-backports, in sites and in the webhost container |
| PHP | Debian's PHP-FPM |
| Node.js, Python | Debian's packages; gunicorn for Python |
| MariaDB, PostgreSQL | Debian's packages |
| MongoDB | Percona Server for MongoDB 8.0, through the webhost cache, key pinned in the module |
| WordPress, wp-cli | upstream releases, pinned per runtime lock, vendor checksum verified |
| Package cache | apt-cacher-ng in the webhost container |
| Inspection, scanning, SBOM | OSV-Scanner, latest release, verified against its published SHA-256 list on every webhost update; RetireJS's browser library database (`jsrepository-v4.json`, data only), fetched on every webhost update, the previous copy kept when a fetch fails |
| Visitor analytics | Umami from nixpkgs (built on the mothership, copied as a closure), PostgreSQL from Debian |
| Journal shipping | core's journal client (Alloy, `logging:logs`), version pinned by core |

## 6. Sites

### 6.1 The declaration (D3)

A site's settings are one file, `config/declarations/<site>/website.json` (the ADR-038 path), written from the site's entry in the manager declaration:

| Field | Meaning |
|---|---|
| `template`, `runtime` | what the site is (immutable) |
| `environment` | the TAPPaaS environment it lives in (immutable; section 10) |
| `source` | `{repo, ref}` for git, or `{upload: true}`; absent for WordPress |
| `public` | `domain`, `zones` (`["internet"]` makes it public), optional `tls` |
| `size` | cores, memory, disk; raises the template's |
| `options` | per-template options (6.3) |
| `csp` | Content-Security-Policy directives that replace the defaults' |
| `inspection.accept` | rule names or advisory ids accepted on purpose (8.4) |

Fields the platform owns (domain, size, TLS, proxy zones) are passed to the install as overrides; everything else stays in the declaration. The module validates declarations itself (`lib/validate.sh`, `website/declarations.schema.json`) until the platform validates module-owned fields. An invalid declaration fails before anything is created and names the path at fault. Nothing prompts.

### 6.2 Templates and runtimes (D4, D15, D23)

A template names a runtime and may only tighten its defaults. Runtimes run natively:

| Runtime | Stack |
|---|---|
| `static` | Caddy |
| `php` | PHP-FPM on a unix socket (errors and version hidden, no URL includes, session cookies HttpOnly, Secure, SameSite=Lax, strict mode), MariaDB on loopback, Caddy |
| `node` | the app as `site-app.service` on 127.0.0.1:3000, Caddy in front |
| `python` | gunicorn as `site-app.service` on 127.0.0.1:3000, Caddy in front |

Templates are grouped for owners as **Sites** (served files: `static`, `wordpress`) and **Stacks** (code that runs: `php-app`, `node-app`, `python-app`, and the presets `lamp`, `pern`, `mern`, `django`). Each has a label owners recognise and a guide of what the site gets. Presets add the site's own database on loopback, with credentials generated in the guest as `DATABASE_URL`:

| Preset | Runtime | Database |
|---|---|---|
| `lamp` | `php` | MariaDB |
| `pern` | `node` | PostgreSQL |
| `django` | `python` | PostgreSQL |
| `mern` | `node` | Percona Server for MongoDB 8.0 (needs AVX on every node; its telemetry agent is disabled and masked) |

App templates allow no egress: nothing is fetched at run time.

### 6.3 Options

| Option | Effect |
|---|---|
| `docroot` | served directory (default `public/` for `php-app`) |
| `cleanUrls` | `/page` runs `page.php` when no such file exists |
| `dataDirs` | release folders whose contents persist (6.4); not for `static` |
| `dbInit` | a `.sql` (MongoDB: `.js`) file of the release that creates the first schema (6.5) |
| `analytics` | count visitors (section 12) |
| `crawlers` | `allow`, `no-training` or `no-ai` (section 13) |
| `start`, `memoryLimit`, `phpMaxChildren`, `uploadMaxFilesize` | runtime tuning within the template's limits |
| `wpFileMods` | `wordpress`: allow code changes from wp-admin (default false, 7.5) |

`siteDefaults` in the manager declaration is merged under every site's own options: a site that sets no value of its own follows a change of the default.

### 6.4 Releases (D5, D21, D22)

- A site agent (60 s timer) asks the webhost mirror for the site's ref with `git ls-remote`. For a new commit it clones into a temporary directory, exports `releases/<rev>`, removes the clone, swaps `current` atomically, and checks that the site answers. If not, it switches back and logs `rollback`; a failed revision is not retried until a new commit arrives. A fetch that fails logs `content-pull-failed` and the agent ends normally: the mirror may be restarting, and the alert comes only when it lasts.
- A release is read-only. `options.dataDirs` folders are linked to `/srv/site/data/dirs/<folder>`, seeded from the repository on first use, owned by the app user and included in the nightly backup. A path that resolves outside the release is refused; at most 20 folders.
- PHP-FPM is reloaded on every swap and rollback (it caches resolved script paths). Node and Python apps restart their service.
- Media is copied in with `webhost-manager media sync` and served at `/media/`; it never goes through git.
- Content never waits for the platform's update pass: a passing commit is live within about two minutes.

### 6.5 Databases and the first schema (D26)

- Each database is the site's own, on loopback, with credentials generated in the guest.
- `options.dbInit` names a file of the release. The site agent loads it once, only into a database with no tables, as the site's own database user (MariaDB with `mysql`, PostgreSQL with `psql -1` and `ON_ERROR_STOP`, MongoDB with `mongosh`), so the file can do nothing the site could not. A database with data is never touched.
- The outcome is kept in `/srv/site/data/.db-init` (`loaded`, `not-empty`, `missing`, `refused`, `failed`) and shown in the portal. It is not retried for the same file and release.

### 6.6 Secrets (D12)

A site's secrets (database, admin) are generated in the guest at first install, never regenerated, and never appear in JSON or logs. They reach PHP as environment variables (`DB_HOST`, `DB_NAME`, `DB_USER`, `DB_PASSWORD`, `DATABASE_URL`) and apps through their service environment. They are escrowed with the platform's module secrets file where it provides one; `webhost-manager site secret` prints them for the operator.

### 6.7 Sizing

A site's size defaults to its template's, which is small; the declaration's `size` raises it. The module passes explicit cores, memory and disk, so the platform's deployment size does not resize a site.

| Template | Cores | Memory | Disk |
|---|---|---|---|
| `static` | 1 | 512 MB | 4 GB |
| `php-app`, `node-app`, `python-app` | 1 | 512 MB | 8 GB |
| `lamp`, `pern`, `django` | 1 | 1 GB | 8–10 GB |
| `wordpress`, `mern` | 2 | 2 GB | 10–12 GB |

The webhost container follows the platform's deployment size (ADR-044): small 1 core, 1 GB, 16 GB; medium (default) 1 core, 2 GB, 16 GB; large 2 cores, 4 GB, 48 GB. Memory is a limit, not a reservation. As a rough guide, medium is sized for a few dozen sites and around a million page views a month; a busier installation gives the container more cores first. (D25)

## 7. Packages and updates

### 7.1 Snapshots (D6)

- A package snapshot is a `snapshot.debian.org` timestamp, the archive and the security archive together. Each runtime has a **lock**, the promoted timestamp.
- Sites reach the snapshot only through apt-cacher-ng on the webhost container, which serves that upstream and no other (and Grafana's repository for the journal client, section 15).
- apt in a site trusts only the Debian trixie archive and security keys shipped in the module (`snapshots/keys/`). Signing keys are never updated automatically; a new key is a module change.
- A runtime gets its first lock when its first site is created. A cluster with only static sites fetches no PHP, Node.js, Python, database or WordPress packages.

### 7.2 Pinned components (D6)

Components outside Debian (WordPress, wp-cli, Percona Server for MongoDB) are pinned in the runtime's lock beside the snapshot timestamp. A candidate takes the latest release of each: the webhost container downloads it and checks the checksum its vendor publishes, and the site checks the SHA-256 again before use. A component is fetched only while a site's template needs it.

The scanners follow the same rule for code: OSV-Scanner, which reads every release, is pinned in the module by version and SHA-256, and a module change moves it. Advisory data stays current: OSV-Scanner asks the OSV service at each scan, and RetireJS's database is fetched on every webhost update, used only if it parses, and matched under the time budget of 8.2.

### 7.3 Canaries and rollout (D7)

- Each runtime in use has a canary: a stopped website instance on the heaviest template in use for that runtime (one with a database or pinned components first), so what sites run is what the canary tries. It is created by the first update after a site of that runtime exists and removed when none is left; the install creates none.
- When a lock is older than `snapshotRefresh` hours (default 20), the webhost update starts the canary, updates it to a candidate (the newest snapshot and the latest pins), runs its tests, promotes the candidate only if they pass, and stops the canary again. A failure logs `canary-failed` and the lock stays.
- Sites upgrade to their runtime's lock in their own update. The first site that fails to upgrade halts the wave (`update-wave-halted`): later sites of that runtime skip that snapshot until a newer one is promoted.
- No promotion for two days logs `snapshot-stale`.
- A Debian security fix therefore reaches sites within about one to two days, and only after a canary ran it.
- Canaries are rebuilt from their config and are not backed up (14.4). Their backup policy carries the reason, so the platform's health report tells it as a decision, and a canary is suspended, so the platform leaves it out of its probes. On a platform whose `backup-manager` takes no reason, every update acknowledges the canaries in the health report instead (`health-manager ack`). A canary that fails its run still alerts through `canary-failed`.

### 7.4 Custom templates (D16)

`templateSources` in the manager declaration lists git repositories, each pinned to a full commit id. The webhost update fetches each at its commit and accepts only preset templates: a `template.json` on a built-in runtime with no other files, whose CSP may only tighten the runtime's, whose start command is a plain command line and whose `egress` names at most ten hosts. An accepted template is named `<source>-<name>` and cannot replace a built-in. A source that ships hooks or a runtime is refused: third-party template code never runs on the mothership or in a site.

### 7.5 WordPress

WordPress is the one template whose code does not come from the owner's repository, so it runs under different rules from other sites.

- **Install.** A new WordPress site gets the WordPress and wp-cli releases pinned in the php runtime's lock, the ones its canary ran.
- **Changes from wp-admin** to code are refused by default: a must-use plugin webhost writes (`wp-content/mu-plugins/webhost-file-mods.php`) defines `DISALLOW_FILE_MODS`, unless `wp-config.php` defines it first. `options.wpFileMods: true` removes it for one site; the next site update applies a change either way.
- **Updates.** After the install WordPress updates from `wordpress.org`, not through the lock: each site update runs `wp core update --minor`, `wp plugin update --all` and `wp theme update --all`, past the lock. While the lock is on, WordPress's own background updates are off too. These updates are not tried on a canary first. A major core version needs `wpFileMods` for the time of the update.
- **Plugins and themes** are installed in wp-admin only where `wpFileMods` is on. They do not go through release inspection, the dependency scan or the SBOM.
- **What still applies.** Its own container, outbound traffic only to `wordpress.org`, `/wp-admin`, `/wp-login.php` and `/xmlrpc.php` only from the operator's own zones (9.3), the PHP hardening and the platform checklist (9.5), and backups.

## 8. Release security

### 8.1 Content intake (D18)

- The webhost container keeps a private copy of each site's content (`/srv/webhost/mirror`): a mirror of its HTTPS repository (30 s timer), or a repository built from uploaded packages.
- Uploads (`.zip`, `.tgz`, `.tar.gz`, up to `portal.maxUploadMb`, default 100 MB) are refused if they hold absolute paths, `..`, links out of the package, device files, or more than 2 GB or 50,000 files. Each accepted upload becomes a commit.
- Deploy tokens for private repositories live in `~/.webhost-tokens/<site>` on the mothership (0600) and in `/etc/webhost/tokens/` in the container (0640, group `webhost-mirror`). The mirror sends one only as an HTTP header for its repository's host. Sites never see a token; the portal keeps no copy.

### 8.2 Inspection (D18)

Each new revision of a site's ref is inspected; only a pass is published to the repository sites pull from (`/srv/webhost/www/git`). A blocked revision never reaches a site, which keeps its last good release. The inspection applies to every site, including those the operator creates.

| Blocks | Warns |
|---|---|
| server code or ELF executables in a static site | a dependency vulnerability below CVSS 9 |
| a link pointing outside the release | configuration files that may hold passwords (`.env`, `wp-config.php`) |
| a file over 100 MB, a release over 2 GB | the scanner unavailable |
| PHP web-shell patterns | |
| secrets: private keys, AWS, GitHub, Slack, Stripe keys | |
| a dependency with a known vulnerability of CVSS 9 or higher, found by OSV-Scanner in the lockfiles | |

**Severity.** An advisory's CVSS score decides. An advisory without one is rated by its own database's label (GitHub's critical, high, moderate, low); one with neither counts as high: it warns and is counted, never passed as low.

Lockfiles scanned: `composer.lock`, `package-lock.json`, `npm-shrinkwrap.json`, `yarn.lock`, `pnpm-lock.yaml`, `requirements.txt`, `poetry.lock`, `uv.lock`, `Pipfile.lock`. `node_modules` and `vendor` are covered by the dependency scan, not the pattern scan. Static sites are not lockfile-scanned (they run no server code). A block logs `inspection-blocked site=… rules=…` and raises an alert.

**Browser libraries** (every site, static ones included): the release's `.js` files are matched against RetireJS's library signatures (file name, path, content, hash), and the scripts its pages (`.html`, `.htm`, `.php`, `.twig`, `.tpl`) load from elsewhere (`<script src>`) by their address, including `package@version` paths on npm CDNs. A known vulnerability in a browser library only warns at inspection, whatever its severity: it runs in the visitor's browser, and the owner decides. `node_modules` and `vendor` are left to the lockfile scan; one release gets at most 120 seconds.

### 8.3 Scheduled scan of live releases (D30)

This extends inspection (8.2), which judges a release once, when it comes in.

- On a schedule, and after each revision it publishes, the webhost container scans every site's live release (the served revision) against current vulnerability data, with the same lockfiles and accepted findings as inspection, and its browser libraries. A browser library finding warns here as at inspection, whatever its severity: it never counts as critical and raises no alert, so a release that passed inspection is not reported critical a minute later. The mirror queues the scan after publishing; it runs outside the mirror's loop and never holds up publishing.
- A finding does not stop the site. A newly known critical vulnerability (CVSS 9 or higher, not accepted) logs `vulnerability-found site=… ids=…` once per advisory and raises an alert. The site's page and the home page show it, and the owner updates the dependency and releases again; that release is inspected as usual.
- The schedule is `security.scanEvery` in the manager declaration: `6h`, `12h`, `daily` (05:30, the default) or `weekly` (Mondays 05:30). Installers set it under Settings; it is applied to the container at once.
- Results are in `/srv/webhost/inspect/<site>.vulns.json`.

**Dependencies without a lockfile** (sites that run code on the server): Composer's `vendor/composer/installed.json` when there is no `composer.lock`; libraries copied into PHP code, by the version constant in a file of their own (PHPMailer, TCPDF, Smarty, HTML Purifier, Twig); npm's `node_modules/.package-lock.json` when there is no lockfile; Python packages by their `*.dist-info/METADATA` when there is no Python lockfile. webhost writes lockfiles for them and OSV-Scanner checks those as it checks the release's own, with the same levels.

**CDN packages**: a script a page loads from an npm CDN (`package@version`) or from cdnjs or Google (`/ajax/libs/<name>/<version>/`) that RetireJS does not name is checked against OSV as an npm package when its version is exact; like every browser library, it only warns at inspection.

**What leaves the cluster.** OSV-Scanner sends the names and versions of the packages it finds to the public OSV service to look up advisories; no code, addresses or site names. RetireJS's database is downloaded and matched locally.

### 8.4 SBOM and accepted findings (D30, D18)

- Each live release has a CycloneDX 1.5 SBOM (`/srv/webhost/inspect/<site>.sbom.json`), written by webhost from the same scan: every package in its lockfiles (OSV-Scanner with `--all-packages`), the dependencies found without a lockfile, the browser libraries RetireJS names, CDN packages, scripts named by their own banner (`/*! Name v1.2.3`) and outside scripts without a version (by address). Each component carries a package URL where there is one, how it was found (`webhost:identified-by`) and where (`webhost:found-in`). The site's own scripts are not components. Owners and installers download it from the site's page. It does not list the container's operating system packages, which follow the runtime's lock.
- `inspection.accept` in a site's declaration lists rule names or advisory ids accepted on purpose. Accepted findings are shown as accepted and do not block or count as critical.

## 9. Network and isolation

### 9.1 Containers (D2, D9)

- Unprivileged LXC from the stock template: no device passthrough, no privileged containers. `nesting=1` stays on (without it systemd boots degraded).
- The SSH server, client and SFTP server packages are removed at install and on every update, in sites and in the webhost container, and so are `wget` and the DNS lookup tools of the stock image (bind9 with lmdb): nothing uses them. Python stays: the container's network configuration (`ifupdown2`) needs it. The module reaches a site only through `pct exec` on the node that hosts it, found with `pvesh` across the configured nodes.
- A site listens on `:80` and nothing else beyond loopback; internal ports bind to loopback or a unix socket.
- Sites take VMIDs from `siteVmidRange` (default 6300–6499).

### 9.2 Egress (D8)

A site may connect to DNS, DHCP, the webhost container, the logging host's ports 3101, 3111 and 3120, its own public name, and the hosts its template lists in `egress` (WordPress: `wordpress.org`). Everything else is dropped by nftables in the guest, which stops a compromised web process (not running as root); it does not stop root in the container. A failure to apply the rules logs `egress-not-applied`.

### 9.3 Web server floor (D10)

- Every site's Caddy config sends HSTS for its own host only (no `includeSubDomains`), `X-Content-Type-Options`, `Referrer-Policy`, `frame-ancestors`, no `Server` header, and a Content-Security-Policy.
- The CSP is layered: runtime default, then the template (may only tighten), then the declaration's `csp` (replaces whole directives; every source validated). The default blocks third-party scripts.
- Template `adminPaths` (for example `/wp-admin`) answer 403 unless the client is in a private range.
- The client's address is the one the platform proxy forwards (`X-Forwarded-For`), believed only from the proxy (the dmz zone's `.1`) and from the container itself; from any other sender, the connection's own address counts. Crawler verification (13) uses the same address.
- The access log masks client addresses and drops query strings.

### 9.4 TLS (D13)

A site with no `public.tls` follows its environment's `dnsMode`. In a `wildcard` environment, a name under the environment's primary domain uses core's wildcard certificate; any other name gets `http01`, which needs port 80 from the internet. `dns01` needs no inbound port.

`public.aliases` lists other names for the site — `www.<domain>`, the bare domain, an old name — that answer with a redirect to `public.domain`, path and query kept (core's `proxyAliases`). Each gets the environment's certificate when that covers it, else its own `http01` certificate, and needs a public DNS A record; a bare domain gets no inside DNS record. Removing an alias from the declaration withdraws it.

### 9.5 Platform settings checklist (D30)

Every 6 hours, and after a webhost update, the portal sync reads each running site's settings back from its container (`runtimes/_guest/site-baseline.sh`, read-only, through `pct exec`) into `/srv/webhost/portal/baseline.json`:

| Check | Applies to |
|---|---|
| No SSH server | every site |
| Only port 80 open, everything else on loopback | every site |
| Outbound traffic filtered (the egress table is loaded) | every site |
| Security headers on every response (HSTS, CSP, `X-Content-Type-Options`, `Referrer-Policy`) | every site |
| Local logs capped | every site |
| PHP hides its version and errors, and includes no URLs | `php` |
| PHP session cookies: HttpOnly, Secure, SameSite, strict mode | `php` |
| Database on loopback only | sites with MariaDB, PostgreSQL or MongoDB |
| Database users have rights on their own database only; no PostgreSQL superuser; MongoDB requires a login | the same |
| The app runs as its own user, not root | `node`, `python` |

A setting that is off shows on the site page and on Security; the site's next update puts it back. The checklist verifies webhost's own settings; it does not judge the app's code.

## 10. Environments (D29)

- A site is installed into a TAPPaaS environment: `environment` in its declaration, default the platform's default environment. Only environments with public domains are offered.
- The environment decides the site's certificates (10 and 9.4), its backup retention and its data residency (site, then environment, then module). It is chosen at creation and cannot change. The install passes `--environment <env>` with `--instance <site>`, so the site's config stays `config/<site>.json`.
- **Address.** The site's name is its unique id. The address is one label under a domain of an environment the person may use (its primary or an alias), or that domain itself; the chosen domain implies the environment. A person may instead give a domain of their own, pointed at the site's public address, which gets its own certificate; it may not lie under any environment's domains.
- **Who may use which environment.** `environments.<env>.groups` in the manager declaration lists the Authentik groups whose members may create sites there; missing or empty means everyone with portal access. Installers may always use every environment.
- **Enforcement.** The portal offers only what a person may use; the mothership checks again on every create: the environment exists and has domains, the groups allow it, the domain fits the rules and is not in use. `webhost-manager site add --environment` is an operator verb and not limited by groups.
- The environments and their domains are managed by the platform. The portal shows the environment only when more than one has domains.

## 11. Site portal

### 11.1 Access and trust (D17)

- `guest/webhost-portal.py` in the webhost container (port 8080), at the webhost instance's proxy name (`webhost.<domain>`), reachable only from the operator's own zones and the admin VPN, behind the Authentik gate (`gateGroups` `webhost` and `installer`).
- The portal accepts connections only from the firewall and verifies Authentik's signed token (`X-Authentik-Jwt`: HS256 with the gate provider's secret, audience, issuer, expiry). The gate key is written by the sync and refreshed hourly. Forms carry a CSRF token.
- Members of `webhost` see and manage only their own sites, at most `portal.siteLimit` (default 10). Members of `installer` (the admin groups) see and manage all.
- The portal writes only request files and uploads under `/srv/webhost/portal/` and reads state files. Its CSP allows no scripts and no web fonts. It runs as its own user, which cannot read the deploy tokens.
- The mothership does not take the portal's word on who may do what: before it acts on a request it looks up the requesting user's groups in Authentik and ignores the groups the request states. A request from a user Authentik does not know, or has deactivated, is rejected; while Authentik cannot be reached, requests wait. The user name itself comes from the portal, so a compromised webhost container could still file a request in another user's name (19).

### 11.2 Requests

`webhost-manager portal sync` (a user timer on the mothership, every minute) takes each request, checks the requester's rights again and carries it out. Every request has a page that follows it as a stepper.

| Kind | Who | What happens |
|---|---|---|
| `create` | owner, within the site limit | checks name, domain, template, environment and limit; adds the site with its `owner`; creates it only after its content passes inspection |
| `delete` | owner or installer | archives the site (14.2) |
| `restore` | owner or installer | restores a backup, in place or for a deleted site |
| `token` | owner or installer | sets or removes a deploy token |
| `analytics` | owner or installer | analytics on or off; reloads only the site's web server |
| `crawlers` | owner or installer | sets the crawler policy; reloads only the site's web server |
| `dbinit` | owner or installer | sets `options.dbInit` and loads the schema |
| `webhost-settings` | installer | changes Settings fields (11.4) |
| `backup-delete` | installer | deletes one backup, never the newest (14.3) |

- While a request creates or restores a site, its log is pushed to the portal every 10 s; the page shows the progress tail, the error and the full log on demand. Logs are sanitized: colour codes stripped, values after `password`, `secret`, `token` and `api_key` hidden. (D20)
- A failed create can be tried again; the new request keeps the original owner and passes the same checks. The sync keeps no tokens or packages, so a request that had one returns to the prefilled form. (D24)

### 11.3 Pages (D20, D24)

- **Sites (home).** What needs a person (blocked releases, failed requests, sites without a backup in 48 hours, live releases with a known critical vulnerability; for installers, sites running while the platform still records them as suspended); visitor numbers summed over counting sites with pages viewed right now; a world map of visitor countries with continent views; the sites list (cards on a phone, a table on wider screens; installers see the owner and can filter by environment); deleted sites that can be restored.
- **Site page.** Status in one sentence; how to update (an upload site takes a new package here); Recent pulls (the last 20 inspected revisions and when the mirror last looked); visitors; crawlers; database schema; last inspection; Dependencies (known vulnerabilities, what the release uses, the SBOM); Platform settings (the checklist, 9.5); backups with restore; what the site gets; delete.
- **Site analytics.** 24 hours, 7, 30 or 90 days (section 12).
- **New site.** Template, name and address (grouped by environment when there are several), content from git or an upload, public or not.
- **Design rules.** Every page opens with a sentence stating the situation. A failed or blocked request says what happened, what to do and that a live site is unaffected, with the log as a detail. Each inspection rule has a plain explanation and fix. Layouts are mobile-first and follow their container's width. Times are relative with the exact UTC time on hover. A user menu behind the signed-in name shows the role and Log out.

### 11.4 Administration (D28, D30)

Shown and served only to the admin groups; everyone else gets a 403 page.

- **Settings** (`/admin/settings`) edits the manager declaration through a `webhost-settings` request carrying only changed, whitelisted fields. The sync re-checks the admin group, validates ranges, rewrites the declaration through the manager's validated write, hands the portal its new settings and logs the change. An invalid result leaves the declaration as it was.

  | Field | Range | Effect |
  |---|---|---|
  | `portal.siteLimit` | 1–100, default 10 | sites per owner; existing sites stay |
  | `portal.maxUploadMb` | 10–2000, default 100 | largest upload; inspection still refuses files over 100 MB |
  | `snapshotRefresh` | 1–720 hours, default 20 | when a lock is due for a new candidate |
  | `security.scanEvery` | `6h`, `12h`, `daily`, `weekly`; default `daily` | how often live releases are scanned again (8.3); applied to the container at once |
  | `siteDefaults.analytics`, `siteDefaults.crawlers` | | applies to every site without its own value; web servers reload without restart |
  | `retention.*` | section 14.3 | |
  | `environments.<env>.groups` | group names | who may create sites in an environment |
  | `archiveUnlisted` | boolean | archive deployed sites no longer listed (shown with a warning) |

  Groups, the VMID range, runtimes and template sources are shown read-only.
- **Health** (`/admin/health`, read-only). Each sync writes `/srv/webhost/portal/health.json`. Cards, each "ok" or "needs attention" with when it was checked: package snapshots per runtime (lock, age, last candidate, halted rollout); git mirrors and inspection; vulnerabilities (attention on a known critical finding, or a live release not scanned within one scan interval plus 12 hours); visitor analytics; crawler address ranges; portal (sync, requests, uploads, disk); backups (sites without a restore point in 48 hours); retention and the next clean-up.
- **Security** (`/admin/security`, read-only).
  - A summary line: sites with a known critical vulnerability; otherwise "nothing critical" with the number of lower findings; otherwise no known vulnerabilities.
  - Every live release with a pill per severity (critical, high, lower, accepted; "none known", or "none found" when nothing is recognisable), its revision, scan time and SBOM.
  - Findings grouped per package or library version: each advisory with its severity, summary and CVE or GHSA ids, then where the version is used (the file, or the page and the CDN address).
  - Which platform settings are off, per site (9.5).
  - What is covered: lockfile and unlisted dependencies, browser libraries, platform settings, intake and scheduled scans, operating system packages through snapshots (with each runtime's lock age), the SBOM, and what is not covered.
  The site page's Dependencies card shows the same for one site.

## 12. Visitor analytics (D25)

- Umami counts visitors without cookies, one instance for all sites, bundled in the webhost container. Nothing runs until the first site turns analytics on; it stops when the last one turns it off, and the data stays.
- A counting site's web server proxies `/_a/` to the webhost container (only `/_a/script.js` and `/_a/api/send`), so the tracker is first-party and the site's CSP stays `'self'`.
- The script line reaches pages by template: inserted by the site agent into each static release's HTML; inserted by a PHP-FPM prepend hook into PHP sites' HTML responses; added by the owner for Node and Python apps (the portal shows how). Switching analytics reloads only the site's web server.
- The portal reads numbers through a read-only Umami account, cached for an hour; owners never log in to Umami and the portal never holds its admin account.
- Visit data is dumped nightly (01:30, 14 kept) inside the container, so the container's backup holds a consistent copy. It is kept forever by default; `retention.analyticsMonths` keeps a number of months instead (a daily job at 03:40 deletes older visits in one transaction).
- Analytics counts referrers per site; sites are not rolled up under a parent domain.

## 13. Crawlers (D27)

- Each site's access log names known crawlers in a `crawler` field, `<id>:verified`, `<id>:claimed` or `<id>:unverified`, from a pinned list (`website/crawlers.json`: id, name, operator, category, `User-Agent` pattern, the operator's published address ranges or none). Categories: `ai-training`, `ai-answers`, `search`, `other`. No request headers are kept and client addresses stay masked.
- **Verified**: the address is inside the operator's published ranges, fetched less than 7 days ago. The address is checked at request time and never stored. A crawler claiming a known name from outside those ranges is refused (403) whatever the policy. An operator without ranges, or with ranges older than 7 days, is never refused as an impostor.
- **Policy** (`options.crawlers`): `allow` (default) refuses only impostors; `no-training` also refuses AI training crawlers; `no-ai` also refuses AI answer crawlers. No policy refuses search engines. A refusing policy serves a `robots.txt` that starts with its rules and continues with the site's own; `/robots.txt` is never refused. Crawlers seen only through `robots.txt` (Google-Extended, Applebot-Extended) appear only there.
- Range lists are read at each webhost install and update; a failed fetch keeps the previous list. Sites take them at their next update.
- The portal shows per site the crawlers of the last 7 days (verification, requests, refusals, top pages, whether `robots.txt` was read), read from the site's journal every 30 minutes.
- This is crawler control, not a firewall: a `User-Agent` can be faked, and for operators without published ranges the refusal relies on the name.

## 14. Backup, restore and retention

### 14.1 Backup (D19)

Sites are backed up nightly by the platform's backup job (`backup:vm`). Restore points are read from Proxmox storage content, which also lists an archived site's backups. `dataDirs` and the database live on the site's disk and are included.

### 14.2 Delete and restore (D19)

- A delete archives the site through the platform, which keeps its config and VMID. The module keeps the declaration as a record (`~/config/webhost-deleted/<name>.json`), the private mirror and inspection result (`/etc/webhost/retain.list`) and the deploy token.
- `webhost-manager site restore <site> [--backup ID]` restores into the site's own VMID, deployed or deleted; a deleted site comes back with its name and address and returns to the declaration. Changes after the backup are lost.
- The portal offers both to the owner or an installer behind a confirm. A deleted site is listed for restore for `retention.deletedSiteBackups` days.

### 14.3 Retention and clean-up (D28)

| Field | Default | Meaning |
|---|---|---|
| `retention.siteBackups` | empty | a period (`5w`, `3m`, `1y`; 1 week to 10 years) put on every site's backup policy; empty leaves each site's own |
| `retention.deletedSiteBackups` | 30 days | how long a deleted site stays restorable; then its backups are purged |
| `retention.analyticsMonths` | 0 (forever) | months of visit data kept |
| `retention.siteLogDays` | 7 | local journal retention in each site (section 15) |
| `retention.prune` | true | delete backups past their retention; off: the nightly run only previews |

- A user timer on the mothership (04:15) runs `webhost-manager backups prune --apply`. It deletes a restore point of a declared site or canary when it is older than the site's retention, always keeping the newest of each live site, and purges a deleted site's backups (`backup-manager purge`) once its window has passed and no guest or declared site uses its VMID.
- Only VMIDs inside `siteVmidRange` that belong to a declared site, a canary or a deleted-site record are touched, and each action is checked again when it runs. A restore point is deleted with `pvesm free <volid>` on the node that hosts the container, and each deletion is logged (`backup-pruned`). The backup server reclaims the space at its next garbage collection.
- An installer can delete a single backup (not the newest) from the site's page (`backup-delete` request). Owners cannot.
- Health shows the next clean-up (computed at most every 6 hours).

### 14.4 Canaries

Canaries are rebuilt from their config. Every update turns their backup off, with the reason on the backup policy (`backup.reason`), and takes them out of the shared backup job; the clean-up deletes any restore points they have, the newest included.

## 15. Logs and growth limits (D11)

- Each site and the webhost container ship their journal to Loki through core's journal client. The module applies it at a site's install so a new site ships from the start; core applies it at each update and pins its version, outside the module's snapshots. The client's package comes from Grafana's repository, which the webhost apt cache passes through as its one extra upstream.
- The client pushes over TLS signed by the site's CA. Core delivers that CA over SSH, which these guests do not run, so the module installs the CA bundle in each guest's trust store itself.
- **Local journal**: a drop-in caps it at 64 MB on disk and 16 MB in memory, kept for `retention.siteLogDays` days.
- **Quiet units**: the agent, egress and mirror units run with `LogLevelMax=notice` and log only events; a run that changes nothing writes nothing. Every alert line is logged at notice or above.
- **No kept downloads or clones**: apt keeps no downloaded packages in sites; the site agent keeps no git clone.

## 16. Module contract

### 16.1 Modules and services

| | `webhost` | `website` |
|---|---|---|
| Kind | `lxc`, zone `dmz` | `lxc`, zone `dmz`, one instance per site |
| Depends on | `cluster:lxc`, `network:proxy`, `network:rules`, `identity:accessControl` | `cluster:lxc`, `webhost:packages`, `network:proxy`, `network:rules`, `backup:vm` |
| Integrates with | `logging:logs` | `logging:logs` |
| Provides | `webhost:packages` | |

### 16.2 Manager declaration (`config/declarations/<instance>/webhost-manager.json`)

Schema `manager/webhost-manager/schema.json` (ADR-038 subset). The webhost update reconciles it.

| Field | Meaning |
|---|---|
| `sites` | one entry per site, keyed by `name`: its website declaration plus `owner` and `state` (`active` or `quarantined`) |
| `siteDefaults` | merged under every site's options |
| `siteVmidRange` | VMIDs new sites take (default 6300–6499) |
| `runtimes` | runtimes that get snapshots and a canary |
| `snapshotRefresh` | hours after which a lock is due for a new candidate |
| `templateSources` | preset template repositories, each pinned to a commit |
| `portal` | `siteLimit`, `maxUploadMb` |
| `environments` | per environment, `groups` |
| `retention` | section 14.3 |
| `security` | `scanEvery`, the vulnerability scan's schedule (8.3) |
| `archiveUnlisted` | archive deployed sites no longer listed |

### 16.3 Files in the webhost container

| Path | Content |
|---|---|
| `/srv/webhost/mirror/<site>.git` | private copy of each site's content |
| `/srv/webhost/www/git/<site>.git` | published revisions sites pull (dumb HTTP) |
| `/srv/webhost/www/snapshots`, `artefacts` | runtime locks and pinned components |
| `/srv/webhost/inspect/<site>.json`, `.history.jsonl`, `.fetched` | last inspection, the last 20 inspected revisions, last fetch |
| `/srv/webhost/inspect/<site>.vulns.json`, `.sbom.json` | scan result and SBOM |
| `/var/lib/webhost/jsrepository.json` | RetireJS's browser library database |
| `/srv/webhost/portal/requests`, `uploads`, `tokens` | the portal's requests, uploaded packages, tokens in transit |
| `/etc/webhost/portal.json` | the portal's settings |
| `/srv/webhost/portal/health.json`, `backups.json`, `sites.json` | state the sync hands the portal |
| `/srv/webhost/portal/crawlers.json`, `baseline.json` | crawler statistics and the platform settings checklist of every running site |
| `/etc/webhost/mirrors.list`, `retain.list`, `tokens/` | the mirror's site list, deleted sites kept for restore, deploy tokens |

### 16.4 Timers

| Timer | Where | When | What |
|---|---|---|---|
| the platform's update | mothership | nightly, on the platform's update schedule | `update-module.sh webhost`, then each site's: canary run, snapshot promotion, the sites' upgrade wave (7.3) |
| `webhost-portal-sync.timer` | mothership, user | every minute | `webhost-manager portal sync` |
| `webhost-portal-checks.timer` | mothership, user | every 10 minutes | `webhost-manager portal checks`: crawler statistics; the checklist at most every 6 hours |
| `webhost-backups-prune.timer` | mothership, user | 04:15 | `webhost-manager backups prune --apply` |
| `tappaas-webhost-mirror.timer` | webhost container | every 30 s | mirror, inspect, publish |
| `tappaas-webhost-rescan-queue.path` | webhost container | when the mirror publishes | scan of the release just published |
| `tappaas-webhost-rescan.timer` | webhost container | `security.scanEvery`, daily 05:30 by default | vulnerability scan and SBOM of live releases |
| `webhost-analytics-backup.timer` | webhost container | 01:30 | dump of visit data |
| `tappaas-webhost-analytics-prune.timer` | webhost container | 03:40 | delete visits past retention |
| site agent | each site | every 60 s | pull, release, roll back |

### 16.5 Alerts (ADR-039)

Rules are events and states, never `absent`: a stopped canary would otherwise alert all the time. (D14)

| Rule | Where | Kind | Meaning |
|---|---|---|---|
| `rollback` | site | event | a release did not answer and was rolled back |
| `content-pull-failed` | site | state | the site cannot read its repository from the mirror |
| `agent-failed` | site | state | the site agent fails |
| `egress-not-applied` | site | event | the egress rules could not be applied |
| `canary-failed` | webhost | event | a snapshot failed its canary and was not promoted |
| `snapshot-stale` | webhost | state | no snapshot promoted for two days |
| `update-wave-halted` | webhost | event | a site failed to upgrade; later sites skip that snapshot |
| `mirror-failed` | webhost | state | a repository could not be fetched for half an hour |
| `inspection-blocked` | webhost | event | a new revision was blocked |
| `vulnerability-found` | webhost | event | a newly known critical vulnerability in a live release |

## 17. Manager (D14)

`webhost-manager` (ADR-035, `--help --json`) on the mothership:

| Verb | Does |
|---|---|
| `site add <name> <site.json> [--environment ENV]` | add a site to the declaration and create it |
| `site list`, `site show <name>` | declared and deployed sites, with state |
| `site modify <name> --set PATH=VALUE… [--unset PATH]` | change a site's declaration and apply it |
| `site delete <name> [--remove]` | archive a site (`--remove` drops the config too) |
| `site secret`, `site token` | print secrets; set or remove a deploy token |
| `site backups`, `site restore [--backup ID]` | list restore points; restore, also a deleted site |
| `site quarantine`, `site release` | suspend a site and revoke its content access, keeping its disk; undo |
| `media sync <name> <dir>` | copy media into the site |
| `template list`, `validate`, `sync` | templates; check one against the preset rules; fetch `templateSources` |
| `snapshots list`, `snapshots build [--runtime R]` | locks and halted waves; test a new snapshot now |
| `analytics sync`, `portal sync` | run analytics while wanted; take the portal's requests |
| `backups prune [--apply] [--json]` | backups past their retention |
| `reconcile [--apply]`, `validate` | compare declaration and deployment; check the declaration |

**Reconcile states**: `ok`; `created` / `modified`; `blocked: <reason>` (the entry does not validate; other sites go on); `refused: <field> is immutable` (`template`, `runtime`, `environment`); `quarantined`; `orphaned` (deployed but not declared; archived only with `archiveUnlisted: true`); `failed: …` (a modify puts the site's declaration back).

## 18. Operations

### 18.1 Dependencies at run time

- If the webhost container is down, sites keep serving but cannot install, update or publish new content, and the portal is unavailable.
- With analytics on, the webhost container holds data that cannot be rebuilt from git and config; its backup matters, and restoring it rolls visit data back too.
- Each runtime in use costs one stopped canary's disk at all times, and its CPU and memory during the nightly snapshot run.

### 18.2 Known limitations

- WordPress, its plugins and its themes are not scanned and not tried on a canary after the install (7.5).
- Browser libraries bundled into a site's own scripts without a version signature, and scripts a page adds at run time, are not recognised.
- Libraries copied into PHP code are found only for the libraries webhost knows by their version constant.
- Outside scripts are SBOM components named by their address, without a version; a strict SBOM consumer may want them filtered out.
- The app's own code is not analysed: code review and code scanning belong in the owner's own process, before a release.
- Operating system packages are kept current by snapshot, not checked per advisory; a halted wave keeps a runtime's sites on the older lock until a newer snapshot is promoted.
- Crawler verification depends on operators publishing their address ranges.
- One serving hostname per site; other names (`public.aliases`) only redirect to it. No wildcard routes.
- The egress filter does not stop root inside a site's container.

### 18.3 Fallbacks for platform gaps

Each row is retired when the gap is closed upstream.

| Gap | Upstream state | What the module does |
|---|---|---|
| Per-guest backup retention | the platform records the value only | webhost deletes its own guests' expired restore points (14.3) |
| Container volumes | #894, open | site data on the root disk |
| VMID ranges | #895 / #294, open | `siteVmidRange`, `--vmid` |
| Linked clones | #898, open | full creates |
| HA for containers | #900, open | recreate from config and backup |
| Module-owned fields that validate | #899, open | webhost validates `options` itself |
| Per-module egress below the zone | #911, open | nftables in the guest (9.2) |
| Wildcard routes | #897, open (extra hostnames and redirects closed by core's `proxyAliases`) | named hosts only |
| The site's CA on containers without SSH | no issue yet | the module installs the CA bundle through `pct exec` (15) |

### 18.4 CVE decisions for the platform's scan

The platform scans the Debian packages of the webhost container and of every site and counts each open CVE until the module says how it is affected (platform ADR-047). The module ships those decisions: `webhost-components.json` and `website/website-components.json`, one record per source package with how the module uses it and a level and reason per CVE.

- A CVE is "not affected" only where the vulnerable code cannot be reached by what the module runs; where a site's own code can reach a library (libxml2 through PHP, Python for a Python site), the upstream level stands or is lowered with a reason.
- A record holds for every site of the `website` module, so a static site is counted like a PHP site.
- Records are reviewed within 90 days, and whenever the scripts they rest on change (for example if the mirror started to merge, or the portal to parse XML). `health-manager cve validate <file>` checks a file; `health-manager cve preview <file>` shows what it changes.
- The cheaper answer comes first: a package nothing uses is removed (9.1), not decided.

## 19. Security: risk register

| Risk | Control | What remains |
|---|---|---|
| A site's code is compromised | one unprivileged container per site; no SSH; egress dropped; internal ports on loopback | root in that container can lift its own egress filter; DNS queries can carry data out |
| Malicious or careless content goes live | inspection before publication; blocked revisions never reach a site | patterns outside the rules; accepted findings |
| A dependency becomes vulnerable after release | scheduled scan, alert, owner notice | the site keeps serving until the owner releases a fix |
| A poisoned scanner or advisory database | OSV-Scanner pinned in the module by version and SHA-256; RetireJS's database is data only, used only if it parses, and its patterns run with a time budget per release | a poisoned RetireJS database can hide a library or slow a scan; it runs no code |
| A poisoned package update | dated snapshots, pinned signing keys, vendor checksums checked twice, canary first, halted waves | a defect the canary's tests do not exercise |
| Third-party templates run code | only data-only preset templates, pinned to a commit | a template's permitted egress hosts |
| The portal is abused | Authentik gate, signed token check, CSRF, own zones and VPN only; no rights; every request re-checked on the mothership, with the requester's groups looked up in Authentik | a compromised installer account |
| A deploy token leaks | stored on the mothership and in the container only, readable there by the mirror's user alone, sent as a header to its host only | the git host's own token scope |
| Secrets leak through logs | generated in the guest, never in JSON or logs; request logs sanitized | secrets an app prints itself |
| Visitors are tracked by third parties | first-party, cookie-free analytics; CSP `'self'` by default | what a site's own code sends |
| Crawlers take content for AI training | per-site policy, verified crawlers, refused impostors | crawlers that fake a name without published ranges |
| The webhost container is compromised | it runs no site code; its services run as separate users; untrusted content is parsed with size and time budgets; from the internet only Umami's tracker and endpoint are reachable, through the sites' `/_a/`; the mothership looks up who asks and re-checks every request | it holds every deploy token and the gate key, decides what sites pull, and can file requests in any user's name: it is the module's most valuable target |
| The mothership reads what a compromised site writes | the platform checklist and crawler statistics are read as data (parsed, counted, never run); journals go to the platform's log store | a compromised site can report its own settings as in place, or skew its statistics |
| Backups grow without bound | retention enforced nightly; canaries not backed up; local logs capped | the backup server's own chunk reuse |

## 20. Tests

| Tier | Where | What |
|---|---|---|
| Unit | `tests/unit.sh` | declarations, validation, templates, CSP, egress, mirror and inspection, the scheduled scan, backup planning, the portal's pages (`tests/portal/test_*.py`) |
| Crawlers | `tests/crawlers.sh` | crawler log statistics without a cluster |
| End to end | `tests/e2e*.sh` | on a cluster: site lifecycle, presets, manager, portal, administration, restore, analytics, crawlers, security |
| Page tools | `tests/portal/pages/` | every portal page rendered with sample data; CSP and width checks at 390, 1100 and 1440 px; the README screenshots |
| Module test | `test.sh`, `website/test.sh` | the platform's module tests for the container and each site |

## 21. Open items

- The decision on HA for site containers waits for the platform (#900).
- Additional hostnames and redirects per site wait for #897.
- Per-module egress below the zone waits for #911; until then egress is filtered in each guest.
- The site CA delivery to containers without SSH has no upstream issue yet.

## 22. Decision index

| Id | Topic | Section |
|---|---|---|
| D1 | two modules, `webhost` and `website` | 4.1 |
| D2 | one unprivileged Debian 13 container per site | 9.1 |
| D3 | a declaration per site | 6.1 |
| D4 | native runtimes selected by templates | 6.2 |
| D5 | content from git, released atomically | 6.4 |
| D6 | dated Debian snapshots through the webhost container | 7.1, 7.2 |
| D7 | canaries before rollout | 7.3 |
| D8 | egress | 9.2 |
| D9 | no SSH in sites | 9.1 |
| D10 | web server security floor | 9.3 |
| D11 | journal shipping and growth limits | 15 |
| D12 | secrets generated in the guest | 6.6 |
| D13 | TLS follows the environment | 9.4 |
| D14 | the manager and its declaration; alerts | 16.2, 16.5, 17 |
| D15 | app templates and presets | 6.2 |
| D16 | custom templates are data only | 7.4 |
| D17 | a portal that holds no rights | 11.1, 11.2 |
| D18 | every release inspected | 8.1, 8.2, 8.4 |
| D19 | deleted sites can be restored | 14.1, 14.2 |
| D20 | owners see what happened | 11.2, 11.3 |
| D21 | data folders outlive releases | 6.4 |
| D22 | PHP-FPM reloads on every swap | 6.4 |
| D23 | a deploy target, not a development environment | 1, 6.2 |
| D24 | a portal people can read on their own | 11.2, 11.3 |
| D25 | visitor analytics | 12, 6.7 |
| D26 | the first schema from the release | 6.5 |
| D27 | crawlers seen, verified and governed | 13 |
| D28 | administration, retention and clean-up | 11.4, 14.3, 14.4 |
| D29 | environments | 10 |
| D30 | scheduled scan of live releases and SBOMs | 8.3, 8.4, 11.4 |
