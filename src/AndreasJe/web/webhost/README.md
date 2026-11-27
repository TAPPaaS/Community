# Webhost

Primary audience: TAPPaaS admin who hosts websites, for themselves or for others.

Websites on TAPPaaS: each site in its own locked-down container, published by pushing to a git repository and kept up to date without anyone watching.

**webhost is where you deploy, not where you develop.** Bring a release: finished files, or an app with its dependencies included. webhost inspects it, runs it, gives it a database when the template has one and keeps the runtime patched. It runs no build steps: build React, Vue, Astro or any other frontend first and ship its output.

**Why webhost**

- **Safe by default, without being an expert.** Every release is inspected before it goes live, every package update is tried on a test site first, and each site is isolated: its own container, no SSH, and no connections out to the internet beyond what its template lists.
- **You know what your sites run.** Every live release has an SBOM, and live releases are scanned again on a schedule for known vulnerabilities in their dependencies and browser libraries.
- **Private by design.** Cookie-free analytics, crawler and AI-training control per site, and your sites and their data stay on your own cluster.
- **It looks after itself.** Logs and backups are kept within limits, and the Health and Security pages show what is in order and what needs a person.

| Version | Status | Maintainer | Stack |
|---|---|---|---|
| 0.24.0 | Production | @AndreasJe | web-hosting |

<p>
  <img src="docs/screenshots/dashboard.png" alt="The Sites dashboard: visitors right now, the week's numbers and a world map of where visitors come from" width="76%">
  <img src="docs/screenshots/dashboard-phone.png" alt="The same dashboard on a phone" width="21%">
</p>

## Quick start

1. Install the module on the mothership (about four minutes; details in [INSTALL.md](./INSTALL.md)):

       install-module.sh webhost

2. Open `https://webhost.<domain>` from your own network and log in. Members of `installer` manage every site; members of `webhost` get their own.
3. Choose **New site**, pick a template, give it a name and a git repository (or upload a package), and press **Create site**. The next page follows each step until the site is live, in two to three minutes.
4. Push to the site's branch to publish a new release. It is inspected, and live within about two minutes when it passes.

The same is possible without the portal: `webhost-manager site add <site> <declaration.json>` (see [INSTALL.md](./INSTALL.md)).

## What you get

| Capability | Access from | How |
|------------|-------------|-----|
| A site per container: static files, WordPress, or a PHP, Node.js or Python app | the internet, or only your own zones | `https://<site domain>` through the TAPPaaS proxy |
| Publishing by `git push` | your git host | live within about two minutes; a release that does not answer is rolled back |
| A database per site (MariaDB, PostgreSQL or MongoDB) | the site itself, on loopback | `DATABASE_URL` in the site's environment |
| Nightly updates, tested first | — | each night's packages are tried on a test site for each runtime you use before any real site gets them |
| Every release inspected | — | a release with server code in a static site, a web shell, a leaked secret or a critical known vulnerability is held back; the site keeps its last good release |
| Scheduled vulnerability scan and SBOM | the site portal | every live release is scanned again on a schedule (daily by default); a newly known critical vulnerability shows up and raises an alert; an SBOM per release; see Security |
| One place to manage every site | the TAPPaaS mothership | `webhost-manager site add / list / show / modify / quarantine / release / delete` |
| Restore | the TAPPaaS mothership | `webhost-manager site backups <site>`, `site restore <site> [--backup ID]`; also for a deleted site |
| Backup clean-up | the TAPPaaS mothership | old backups are deleted nightly; see Backup and restore |
| Crawler control | the site portal | per site: see which search engines and AI crawlers come, verify them, keep AI crawlers out; see Crawlers |
| Visitor analytics | the site portal | cookie-free counts per site, off until the owner turns them on; see Analytics |
| Media outside git | the TAPPaaS mothership | `webhost-manager media sync <site> <dir>`, served at `/media/` |

## Site portal

People who are not administrators can create their own sites at `https://webhost.<domain>`. Setup is in [INSTALL.md](./INSTALL.md).

### Access

- The portal is reached only from your own zones and the admin VPN, behind the Authentik login. It is not on the internet.
- It can only ask for sites: every request is checked and every release inspected.
- Members of the `webhost` group see only their own sites, at most 10 (Settings changes the limit). Members of `installer` see and manage all.
- Your name (or avatar, on a phone) at the top right opens a menu with your role and Log out.

### Creating a site

- Log in, pick a template, name the site and give a git repository and branch, or upload a package (`.zip`, `.tgz`, `.tar.gz`; the largest upload is `portal.maxUploadMb`, default 100 MB). Inspection has its own fixed limits: 100 MB per file and 2 GB per release.
- The address is a name under one of your organisation's domains (the name of the site when you leave it empty), or a domain of your own: point it at the site's public address and it gets its own certificate.
- Where the platform has several environments, the domains are listed by environment. The environment decides certificates, backup retention and where data lives. You see the environments your groups allow; installers see all, and set the groups under Settings, Environments.
- A status page follows the request as a stepper: new, checking, inspecting, creating, live. It says in plain words what stopped a request and what to do next. A failed create can be tried again.
- While a site is created or restored, the request page shows the last lines of the progress log and, on failure, the error. "Show the log" opens the whole log, with colour codes stripped and values after password, secret, token and api_key hidden.
- When a site goes live, the page lists "What your site gets": what the template provides and how to use it. The site page shows it too.

<p>
  <img src="docs/screenshots/new-site.png" alt="The New site form: kind of site, name and address, content" width="49%">
  <img src="docs/screenshots/creating.png" alt="A site being created: the stepper is at Inspecting, with the progress in plain words" width="49%">
</p>

### Home page and site page

- **Home page.** A Sites dashboard:
  - what needs a person first
  - visitor numbers summed over the sites that count them, refreshed every minute, with pages being viewed right now
  - a world map of where visitors come from, with views for the world and each continent
  - the sites list: cards on a phone, a table on wider screens; installers also see the owner, the environment (when there are several) and can filter by it
  - "Deleted sites", which can be brought back
- **Site page.** In order: status and findings (a blocked release shows what was found and how to fix it), how to update (an upload site takes a new version here), and these cards:
  - Recent pulls: the last 20 revisions webhost fetched, each passed or blocked, and when it last looked for changes
  - Visitors: analytics on or off behind a confirm checkbox, and a link to the site's analytics page (24h, 7d, 30d, 90d; `/analytics` redirects to the home page)
  - Crawlers: the policy (`options.crawlers`) and the crawlers seen in the last 7 days
  - Database, for templates with a database except WordPress: the schema file to load (`options.dbInit`; the New site form has the same field)
  - Dependencies: known vulnerabilities in the live release's dependencies and browser libraries, grouped per version with where each is used, and the release's SBOM to download
  - Backups: nightly backups, one choice and one confirm to restore in place; installers can delete a single backup except the newest
  - What your site gets
  - Danger zone: delete the site
- Replacing a repository's access token is a step of its own; saving it empty removes the token.
- All times are relative ("3 h ago") with the exact UTC time on hover. Technical detail is only under "Show technical log". The pages use no scripts and no web fonts.

<img src="docs/screenshots/site.png" alt="A site page: nothing needs doing, how to update the site, recent pulls, visitors this week, last inspection and backups" width="100%">

### Administration (installers)

Installers get an Administration group in the menu.

- **Settings** (saved as a `webhost-settings` request):
  - Limits: sites per owner, largest upload
  - Package snapshot refresh
  - Vulnerability scan: how often live releases are scanned again (every 6 or 12 hours, daily, weekly)
  - Defaults for sites that set none: analytics, crawlers
  - Retention: how long backups, deleted sites' backups, analytics and site logs are kept; whether old backups are deleted
  - Removal of sites that are no longer listed
  - Environments: which groups may create sites in each
- **Health** (read-only): snapshots, mirrors, vulnerabilities, analytics, crawler address ranges, portal, backups and the next backup clean-up.
- **Security** (read-only): a summary of what is critical and what is lower, every live release with its findings and SBOM, and what is and is not covered; see Security.

<p>
  <img src="docs/screenshots/settings.png" alt="Administration, Settings: limits, package snapshots, defaults for new sites and retention" width="49%">
  <img src="docs/screenshots/health.png" alt="Administration, Health: one card per part of the platform, all ok" width="49%">
</p>

## Pick a template

**Sites**: nothing of yours runs on the server.

| Your site is… | Template (label) | What runs |
|---|---|---|
| WordPress | `wordpress` (WordPress) | PHP and MariaDB; WordPress is installed for you |
| Plain HTML, CSS and JavaScript, or a built frontend's `dist/` | `static` (Static files) | Caddy serves the repository as it is |

**Stacks**: your code runs on the server.

| Your app is… | Template (label) | What runs |
|---|---|---|
| PHP | `php-app` (PHP) | PHP-FPM serves the repository's `public/` directory |
| PHP with a database | `lamp` (PHP + MariaDB) | as above, plus its own MariaDB |
| Node.js (Express, a Next.js server…) | `node-app` (Node.js) | `npm start` behind Caddy |
| Node.js with a database | `pern` (Node.js + PostgreSQL), `mern` (Node.js + MongoDB) | as above, plus its own database; the app is yours |
| Python (Flask…) | `python-app` (Python (WSGI)) | gunicorn behind Caddy |
| Django | `django` (Django + PostgreSQL) | gunicorn behind Caddy, plus its own PostgreSQL |

### WordPress: changes from wp-admin

A WordPress site does not come from your repository, so webhost cannot inspect what is added through wp-admin. By default it therefore refuses changes to code from wp-admin: installing, updating or deleting plugins and themes, updating core, and the theme and plugin file editors (WordPress's `DISALLOW_FILE_MODS`). Content, settings, users and media work as usual.

- **Updates still happen.** webhost's nightly site update runs `wp core update --minor`, `wp plugin update --all` and `wp theme update --all`. WordPress's own background updates are off while the lock is on, so updates arrive with that run, not during the day.
- **To allow changes from wp-admin** for one site, set the option and apply it:

  ```sh
  webhost-manager site modify <site> --set options.wpFileMods=true
  ```

  Plugins and themes added this way are not inspected or scanned, and their updates are not tried on a canary first.
- **To lock it again**, set `options.wpFileMods=false` the same way. What was installed stays installed.
- **A major core version** (6.x to 7.x) is not taken by the nightly run. Allow changes, update in wp-admin (Dashboard, Updates), then lock again.

### Options (PHP and stacks)

In the site's declaration:

- `options.docroot` sets the served directory (default `public/` for `php-app`).
- `options.cleanUrls: true` makes `/page` run `page.php` when no such file exists. Caddy ignores `.htaccess`; express its rewrites with `cleanUrls`.
- `options.dataDirs` lists folders of the repository that hold data the app writes (uploads), for example `"options": {"dataDirs": ["uploads", "img/user"]}`. A release is replaced on every push, so such files must live elsewhere: each folder is linked to a persistent location, filled once from what the repository ships, owned by the app user, and included in the nightly backup. Relative folders inside the release, at most 20; not for `static`.
- `options.crawlers` is `allow` (default), `no-training` or `no-ai` (see Crawlers).
- `options.analytics: true` counts the site's visitors (see Analytics). Default off.
- `options.dbInit` names a `.sql` file of the release (for MongoDB a `.js` file) that creates the first schema (see Database schema).
- `csp` (top level, not in `options`) overrides CSP directives per site. The default blocks third-party scripts; allow a CDN with, for example, `"csp": {"script-src": ["'self'", "https://cdn.example.org"]}`.

`DB_HOST`, `DB_NAME`, `DB_USER`, `DB_PASSWORD` and `DATABASE_URL` reach PHP as environment variables (`getenv()`). A new release reloads PHP-FPM, so the new code is served at once.

## Analytics

- Visitors are counted with Umami: no cookies, one instance for every site, inside the webhost container. Numbers are read in the portal (home page and each site's analytics page); owners never log in to Umami.
- A site with `options.analytics: true` proxies `/_a/` to the webhost container, so the tracker is first-party and the site's CSP stays `'self'`. Only `/_a/script.js` and `/_a/api/send` are served; everything else under `/_a/` is 404.
- Turn it on in the portal (site page, confirm checkbox) or with `webhost-manager site modify <site> --set options.analytics=true`. The change is instant: only the site's web server is reloaded gracefully with or without the `/_a/` route. No site update, no restart; if it fails, the previous setting is put back.
- How the script line (`<script defer src="/_a/script.js" data-website-id="…"></script>`) reaches the pages depends on the template:

| Template | Line added by |
|---|---|
| `static` | webhost: the site agent inserts it before `</head>` in every `.html`/`.htm` of each release, marked `<!-- webhost-analytics -->`; removed when off |
| `wordpress`, `php-app`, `lamp` | webhost: PHP-FPM prepends a file that inserts it in HTML responses (other content types are skipped); removed when off, kept across updates |
| `node-app`, `mern`, `pern`, `python-app`, `django` | the owner: the site page shows how (turn on, add the line, release) |

- The site's analytics page (`/sites/<name>/analytics`) shows 24 hours, 7, 30 or 90 days: five tiles with the change on the previous period, a visitors and pageviews chart, top pages, referrers, countries, devices, browsers and events. Until the first visit it shows the setup (automatic sites: nothing to do; apps: the line to add). Numbers are cached for one hour. Umami's own UI is not exposed.

<img src="docs/screenshots/analytics.png" alt="A site's analytics for 7 days: visitors right now, five tiles, visitors and pageviews per day, top pages, sources and countries" width="100%">
- Nothing runs until a site turns analytics on. When the last one turns it off the service stops; the data is kept.
- Visit data is kept forever by default. Installers can keep a number of months instead (`retention.analyticsMonths`, Settings, Retention): a daily clean-up (03:40) in the webhost container then deletes older visits.
- Memory is the resource that matters: Umami and PostgreSQL run in the webhost container, whose memory limit is 2 GB at the default deployment size (a limit, not a reservation; see Sizing in INSTALL.md).

## Security

Three layers keep sites patched and their releases known:

- **Operating system and runtimes.** Sites install Debian packages, security updates included, from a dated snapshot. Each night a newer snapshot is tried on a canary (a stopped test site on the heaviest template in use for its runtime) and promoted only if its tests pass; sites then take it in their own update. A security fix typically reaches sites within a day or two, and only after a test site ran it. A failed canary keeps the old snapshot and raises an alert. See Package updates and canaries.
- **Every new release.** Inspected before it can go live: a dependency with a known critical vulnerability (CVSS 9 or higher, OSV-Scanner over the lockfiles) blocks it, as do web shells, leaked secrets and server code in a static site. A browser library with a known vulnerability (old jQuery, Bootstrap…) only warns.
- **Every live release, on a schedule.** Each live release's dependencies and browser libraries are scanned again against current vulnerability data: daily at 05:30 by default, or every 6 or 12 hours, or weekly (Settings, Vulnerability scan). A newly known critical vulnerability does not stop the site: it shows on the site's page, under Needs a person and on Administration, Security, and raises an alert (`vulnerability-found`). Owners update the dependency and release again, or accept the advisory with `inspection.accept`.

**Browser libraries** are checked in every site, static ones included, with RetireJS's open database of library signatures and their advisories: in the release's own `.js` files by their version signature, and in the scripts its pages load from a CDN (`<script src>`) by their address. Libraries bundled into a site's own scripts without a version signature are not recognised.

**Dependencies without a lockfile** are found too, since plain PHP apps rarely have one: Composer's `vendor/composer/installed.json`, libraries copied into the code by their version constant (PHPMailer, TCPDF, Smarty, HTML Purifier, Twig), npm's `node_modules/.package-lock.json` and Python's `*.dist-info`. They are checked against OSV like a lockfile, and so are the npm packages a page loads from a CDN that RetireJS does not know.

Each live release has an SBOM (CycloneDX 1.5) listing everything it uses: lockfile and unlisted dependencies, browser libraries, CDN packages, scripts named by their own banner, and outside scripts without a version (by address), each with how it was found. The site page lists the same under "What the release uses", and the SBOM downloads from there. It does not list the container's operating system packages; those follow the runtime's snapshot, whose age Health and Security show. WordPress, which updates its own code, plugins and themes, is not scanned.

**What leaves your cluster.** To look up advisories, the webhost container sends the names and versions of the packages it finds to the public OSV service (osv.dev). No code, addresses or site names are sent. The RetireJS database is downloaded and matched locally.

**Platform settings.** Every 6 hours each running site is checked against what webhost sets up for its template, read back from the container: no SSH server, only port 80 open, outbound traffic filtered, the security headers, capped local logs; for PHP hidden errors and version, no URL includes, and session cookies that are HttpOnly, Secure and SameSite with strict mode; databases on loopback with users limited to their own database (no superuser in PostgreSQL, a login in MongoDB); apps not running as root. The site page shows the checklist, and Security which settings are off. The next update of the site puts them back.

**Administration, Security** puts it together for installers: a summary line (anything critical, else how many lower findings), every live release with a pill per severity and its SBOM, the findings grouped per library or package version with each advisory's severity, summary and ids and where the version is used, and what is and is not covered, with each runtime's snapshot age.

<img src="docs/screenshots/security.png" alt="Administration, Security: a summary line, every live release with its findings grouped per library version, its SBOM, and what is covered" width="100%">

## Package updates and canaries

A package update can break a site, and leaving packages alone leaves sites unpatched. webhost does neither blindly: every night's packages are first tried on a test site that is built like yours, and reach real sites only when that test passes.

```mermaid
flowchart TD
    A["Tonight's candidate:<br>a newer Debian snapshot and<br>the latest pinned components"] --> B["The runtime's canary is started<br>and updated to the candidate"]
    B --> C{"The canary's<br>tests pass?"}
    C -- no --> E["The old packages stay for every site<br>alert: canary-failed"]
    C -- yes --> D["The candidate becomes<br>the runtime's lock"]
    D --> F["Sites upgrade to the lock,<br>one after another, in their own update"]
    F --> G{"A site fails<br>to upgrade?"}
    G -- no --> H["Every site of the runtime<br>runs the tested packages"]
    G -- yes --> I["The sites after it keep the old packages<br>alert: update-wave-halted"]
```

- **What a canary is.** A site of webhost's own, one for each runtime in use: `canary-static`, `canary-php`, `canary-node`, `canary-python`. It serves the module's test content, is not open to the internet and stays stopped except during its test.
- **How it is built.** By the same install as a real site, on the heaviest template in use for its runtime (WordPress before a plain PHP app, an app with a database before one without), so it has the packages, database and pinned components your sites have. The first update after a site of a runtime exists creates it, a heavier template in use rebuilds it, and it is removed when the last site of that runtime goes.
- **What is tested.** A candidate is the newest Debian snapshot (the archive and its security updates at one timestamp) with the latest WordPress, wp-cli and Percona Server for MongoDB where a site uses them. A new candidate is taken when the current packages are older than 20 hours (`snapshotRefresh`). The canary is updated to it and runs the same tests as a site: it answers, its services run, the database opens with the site's credentials, and the lockdown (only port 80, the outbound filter) still holds.
- **What sites get.** Only a candidate that passed, recorded as the runtime's lock. Sites upgrade to the lock in their own update; the first one that fails stops the rest from taking that lock, and a newer lock that passes clears the halt.
- **How long a fix takes.** A Debian security fix reaches sites within about one to two days. No passing candidate for two days raises `snapshot-stale`.
- **What it costs.** The disk of one stopped container for each runtime in use, and its CPU and memory during the test. Canaries are rebuilt from their config and are not backed up.
- **Its limit.** A defect that the canary's tests do not exercise can still reach sites; the halt after the first failing site is the second line.

## Crawlers

- Every site's access log names the known crawlers that visit, in a `crawler` field (`<id>:verified`, `claimed` or `unverified`). Crawlers do not run the analytics tracker, so they are not in the visitor numbers; the site page shows them for the last 7 days: each marked as verified, not who it claims to be, or not verifiable, with requests, refusals, top pages and whether it read `robots.txt`.
- **Verified**: the request came from addresses the operator publishes, fetched less than 7 days ago. A crawler that claims a known name from outside those addresses is refused (403), whatever the policy. Operators that publish no addresses cannot be verified and are never refused as impostors.
- `options.crawlers`, set in the portal or with `webhost-manager site modify <site> --set options.crawlers=no-training`:

| Policy | Refused | Let in |
|---|---|---|
| `allow` (default) | only impostors | everything else |
| `no-training` | AI training crawlers | search engines, AI crawlers that answer a reader's question |
| `no-ai` | AI training and AI answer crawlers | search engines |

- A policy that refuses anything also serves a `robots.txt` that starts with the policy's rules and continues with the site's own. `/robots.txt` is never refused. Google-Extended and Applebot-Extended are not seen in requests, so they are only in `robots.txt`.
- Changing the policy in the portal only reloads the site's web server (`site modify` applies it through the site's update). The address lists are read at each webhost install and update and kept when a fetch fails.
- Anyone can send a fake `User-Agent`: for an operator without published addresses, `robots.txt` and the refusal rely on the name alone. This is crawler control, not a firewall.

| Category | Verifiable (publishes addresses) | Not verifiable |
|---|---|---|
| AI training | GPTBot (OpenAI), CCBot (Common Crawl) | ClaudeBot, anthropic-ai (Anthropic), meta-externalagent (Meta), Bytespider (ByteDance), Amazonbot (Amazon), cohere-ai (Cohere), Diffbot, Google-Extended and Applebot-Extended (robots.txt only) |
| AI answers | OAI-SearchBot, ChatGPT-User (OpenAI), PerplexityBot, Perplexity-User (Perplexity), MistralAI-User (Mistral AI) | Claude-User, Claude-SearchBot (Anthropic), DuckAssistBot (DuckDuckGo) |
| Search | Googlebot (Google), bingbot (Microsoft), Applebot (Apple), DuckDuckBot (DuckDuckGo) | YandexBot (Yandex), Baiduspider (Baidu) |
| Other | none | facebookexternalhit (Meta) |

The list is `website/crawlers.json`.

## Database schema

- `options.dbInit` names a `.sql` file of the release (MongoDB: `.js`). It is loaded once, only while the database has no tables, by the site's own database user (MariaDB with `mysql`, PostgreSQL with `psql -1` and `ON_ERROR_STOP`, MongoDB with `mongosh`).
- The outcome is kept in `/srv/site/data/.db-init`: `loaded`, `not-empty`, `missing`, `refused` (file outside the release) or `failed`. It is not retried for the same file and release.
- Set it in the portal (Database card, or the New site form) or in the declaration.

## Backup and restore

- Sites are backed up nightly by the platform's backup job. Restore points are listed with `webhost-manager site backups <site> [--json]`.
- `webhost-manager site restore <site> [--backup ID]` restores a deployed site in place; changes after the backup are lost.
- A deleted site can be restored too: deleting archives it, so its backup goes back into its own container and it returns to the declaration from its saved record. Its private mirror and inspection result are kept for that, and its deploy token survives.
- The portal offers the same actions behind a confirm checkbox.

### Clean-up

- Nightly backups older than the retention period (Settings, Retention, for example `5w`) are deleted by a daily clean-up (04:15, a user timer on the mothership). The newest backup of a site always stays.
- The backups of a deleted site are kept for its restore window (30 days by default) and then purged.
- Installers can delete a single backup (not the newest) on the site's page, and turn the clean-up off under Settings, Retention. A deleted backup cannot be restored.
- `webhost-manager backups prune` shows what the clean-up would delete; `--apply` deletes it. With the clean-up off, `--apply` only previews.
- Canaries (webhost's own test sites, one per runtime in use) are rebuilt from their config, so they are not backed up; their backup policy says so, and the platform's health report shows it as a decision. They leave the nightly backup job (`backup-manager reconcile`, #972) and the clean-up removes their restore points.

## Keeping sites small

Sites and the webhost container keep little on their own disk:

- The local journal is a short buffer, since the full stream is in Loki: at most 64 MB on disk and 16 MB in memory, kept for `retention.siteLogDays` days (default 7; Settings, Retention).
- The site agent, the egress filter and the mirror log only events, so a run that changes nothing writes nothing.
- A site keeps no git clone: the agent asks the mirror whether there is a new commit, and clones to a temporary directory only for one.
- The apt package cache is not kept; the webhost container's cache holds the packages.

## What runs on your cluster

Only what your sites need. Everything else is added when the first site that needs it appears, and removed again when the last one goes.

| You host… | What runs |
|---|---|
| Only static sites | the webhost container (package cache, git mirror) and one small Caddy container per site; one stopped test site |
| …plus WordPress | those sites also have PHP and MariaDB; WordPress and wp-cli are fetched once and kept up to date |
| …plus visitor analytics | the webhost container also runs Umami and PostgreSQL, while a site has analytics on |
| …plus a Node.js or Python app | that site has Node.js or Python, and its database if its preset has one |

The runtimes of sites (PHP, Node.js, Python), their databases and WordPress exist only inside the sites that use them. The webhost container runs its own services only.

## What is not included

- **Building.** A site runs what you push; it does not build it. Push the finished files: the built output of a static site generator or a React/Vue app, and for an application its dependencies too (`node_modules`, or a Python `vendor/` directory). Build in CI or on your own machine.
- **Outbound internet from sites.** A site cannot open connections to the internet. WordPress is the exception: it may reach `wordpress.org` for its own updates.
- **SSH into sites.** Containers are reached only by the admin, through Proxmox.
- **Other runtimes** (Ruby, Go, Java) and containers inside a site.
- **Mail.** Sites cannot send mail.
- **Code review.** webhost checks a release's dependencies, its libraries and its platform settings, not the code you wrote. Review and scan your own code before you release it.

## Requirements

- A TAPPaaS installation with a `dmz` zone and the proxy; `logging` for central logs is optional.
- A domain for each site. In a `wildcard` environment, names under the environment's domain use its certificate; any other name gets its own certificate, which needs port 80 open from the internet.
- `mern` (MongoDB 8) needs a CPU with AVX on every node that can host the site.

## Dependencies

| Depends on | Purpose |
|------------|---------|
| `cluster:lxc` | the containers |
| `network:proxy` | each site's public name and TLS |
| `network:rules` | firewall rules |
| `identity:accessControl` | the Authentik login in front of the portal |
| `backup:vm` | daily backup of every site |
| `logging:logs` (optional) | site and webhost logs in Loki |

Sites also depend on this module's own `webhost:packages` service, which gives them their packages from the webhost container.

## Deploying from CI

Any CI (Forgejo Actions, Woodpecker, GitHub Actions) builds the site and pushes the built output to a release branch, e.g. `release`. The site's `source.ref` points at that branch; webhost picks it up within a minute, inspects and publishes it. Private repositories need a deploy token (below).

Minimal Woodpecker example, with a code check before the build:

```yaml
steps:
  check:
    image: semgrep/semgrep
    commands:
      - semgrep scan --config p/security-audit --error
  build:
    image: node:22
    commands:
      - npm ci && npm run build
  publish:
    image: alpine/git
    environment:
      TOKEN:
        from_secret: release_token
    commands:
      - cd dist && git init -q -b release && git add -A
      - git -c user.name=ci -c user.email=ci@localhost commit -qm "release $${CI_COMMIT_SHA}"
      - git push -f "https://ci:$${TOKEN}@$${CI_REPO_CLONE_URL#https://}" release
```

The `check` step scans your own code for common security mistakes and stops the pipeline on a finding, so nothing reaches the release branch until it is fixed or marked as a false positive. It fetches its rules from the Semgrep registry; [Opengrep](https://github.com/opengrep/opengrep) is an open-source alternative with the same command line. webhost itself does not scan your code (see What is not included).

### Private repositories

Give the site a read-only deploy token: in the portal (the site page, or when creating it), or

```bash
webhost-manager site token <site>     # prompts; empty input removes it
```

The token is `<token>` or `<user>:<token>` (a bare token is sent as user `x-access-token`, which Forgejo, Gitea and GitHub accept; GitLab deploy tokens need their user). It is kept in `~/.webhost-tokens/` on the mothership, readable only there, and given to the webhost container's mirror alone, as an `Authorization` header for the repository's host. Sites never see it, and the portal keeps no copy.

## License

webhost is licensed under the Mozilla Public License 2.0 ([LICENSE](./LICENSE)). The portal's world map uses country outlines from Natural Earth (public domain).

It installs other software from its own sources and does not ship it: Debian packages, Caddy (Apache-2.0), OSV-Scanner (Apache-2.0), RetireJS's vulnerability data (Apache-2.0), Umami (MIT), and for the sites that use them WordPress (GPL-2.0-or-later), wp-cli (MIT) and Percona Server for MongoDB (SSPL).

## Learn more

- Installation and first site: [INSTALL.md](./INSTALL.md)
- Managing sites: [manager/webhost-manager/README.md](./manager/webhost-manager/README.md)
- The declaration format: [website/declarations.schema.json](./website/declarations.schema.json), with [examples/](./examples/)
- The specification, with every default and range: [SPEC.md](./SPEC.md) (settings in sections 11.4 and 16.2); how it is built: [DESIGN.md](./DESIGN.md); what changed: [CHANGELOG.md](./CHANGELOG.md)
- Screenshots are of the portal's own pages rendered with sample data; [tests/portal/pages/](./tests/portal/pages/README.md) makes them again
