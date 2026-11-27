# webhost-manager

The operator's verbs for the sites of a webhost instance (ADR-035 manager). A bash manager, so there is nothing to build.

## Commands

`webhost-manager --help` lists them; `--help --json` gives `help.json`.

| Command | What it does |
|---|---|
| `site add <name> <site.json> [--environment ENV]` | add a site to the declaration and create it |
| `site list [--json]` | every declared and deployed site, with its state |
| `site show <name> [--json]` | a site's declaration and its deployment |
| `site modify <name> --set PATH=VALUE... [--unset PATH]...` | change a site's declaration, then apply it |
| `site delete <name> [--remove]` | take a site out of the declaration and archive it (`--remove`: drop the config too) |
| `site secret <name> [--key KEY]` | print the site's generated secrets |
| `site token <name>` | set the deploy token for a private repository, read from stdin; empty input removes it |
| `site backups <name> [--json]` | the restore points, newest first; also for a deleted site |
| `site restore <name> [--backup ID]` | restore a backup (see Backups and restore) |
| `site quarantine <name>` / `site release <name>` | suspend a site and stop its content, keeping its disk / undo it |
| `media sync <name> <dir>` | copy a local directory into the site's media |
| `template list` / `validate <template.json>` / `sync` | built-in and custom templates; check one against the preset rules; fetch `templateSources` at their commits |
| `analytics sync` | run visitor analytics while a site has it on |
| `portal sync` | take the site portal's requests |
| `portal checks` | crawler statistics and the platform checklist for the portal |
| `backups prune [--apply] [--json]` | backups past their retention |
| `snapshots list [--json]` / `snapshots build [--runtime R]` | each runtime's lock, previous lock and halted wave / test a new snapshot on the canaries now |
| `reconcile [--apply]` | compare the declaration with what is deployed |
| `validate` | check the declaration against its schema |

`template`, `runtime`, `environment` and `name` cannot change on a site; create a new site instead.

## Declaration

`config/declarations/<instance>/webhost-manager.json` (ADR-038), validated against `schema.json`:

| Key | Meaning |
|---|---|
| `sites` | One entry per site, keyed by `name`: the website declaration (`template`, `runtime`, `source`, `public`, `size`, `options`, `csp`, `environment`) plus `state` (`active` or `quarantined`). |
| `siteDefaults` | Merged under every site's own values: existing sites that set no value of their own follow a change. |
| `siteVmidRange` | VMIDs new sites take. |
| `runtimes` | Runtimes that get snapshots and a canary. |
| `snapshotRefresh` | Hours after which a lock is due for a new candidate. |
| `templateSources` | Git repositories of preset templates, each pinned to a commit. |
| `portal` | `siteLimit` (sites per owner, default 10) and `maxUploadMb` (largest upload, default 100) of the site portal. |
| `environments` | Per TAPPaaS environment, `groups`: the Authentik groups whose members may create sites in it from the portal (missing or empty: everyone with portal access; installers always). |
| `retention` | How long things are kept (below). |
| `security` | `scanEvery`: how often live releases are scanned again for known vulnerabilities (`6h`, `12h`, `daily` by default, `weekly`). |
| `archiveUnlisted` | Archive deployed sites that are no longer listed. Off: they are reported as orphaned. |

Installers change `portal`, `snapshotRefresh`, `archiveUnlisted`, `retention`, `environments` and the `siteDefaults` options `analytics` and `crawlers` on the portal's Settings page.

`retention`:

| Key | Meaning |
|---|---|
| `siteBackups` | Nightly backups older than this period (`5w`, `3m`, `1y`; m = 30 days, y = 365) are deleted; the newest always stays. Absent: each site's own backup policy. |
| `deletedSiteBackups` | Days a deleted site can be restored (default 30); then its backups are purged. |
| `analyticsMonths` | Visits older than this are deleted from analytics (default 0: kept forever). |
| `siteLogDays` | Days of logs kept in each site container (default 7). |
| `prune` | Backup clean-up on (default). Off: the nightly run only previews. |

On first use the copy is seeded from the release file (`webhost-manager.json`), and every deployed site is adopted. Keys a later release adds are merged in.

Per site, `owner` names the portal user who created it, `source.upload: true` marks a site whose content is uploaded packages, and `inspection.accept` lists findings accepted on purpose (a rule name such as `web-shell`, or an advisory id such as `CVE-…`).

Until `module-manager declaration validate` exists (ADR-038 D4), the module validates with `lib/declaration.jq`, an implementation of ADR-038 D1's schema subset.

## Reconcile

`reconcile --apply` runs at the end of every webhost install and update. For each site it reports one of:

| State | Meaning |
|---|---|
| `ok` | deployed and matches its entry |
| `created` / `modified` | applied in this run |
| `blocked: <reason>` | the entry does not validate; nothing is done, other sites go on |
| `refused: <field> is immutable` | `template`, `runtime` or `environment` changed; create a new site instead |
| `quarantined` | suspended, its content mirror removed, its disk kept |
| `orphaned` | deployed but not declared; archived only with `archiveUnlisted: true` |
| `failed: …` | the platform verb failed; for a modify the site's declaration is put back |

`site add <name> <site.json> [--environment ENV]` creates the site in a TAPPaaS environment (default: the default environment); the environment cannot be changed afterwards.

Changes to `public.domain`, `public.tls`, `public.zones` and `size` go through `module-manager modify`. Everything else is applied with the site's own update.

## Analytics

`webhost-manager analytics sync` starts visitor analytics in the webhost container while a site has `options.analytics: true` (Umami and PostgreSQL are installed, the sites registered) and stops the service otherwise, keeping the data. Install, update and analytics requests from the portal run it too.

## Backups and restore

- `site backups <name> [--json]` lists restore points (nightly, from the platform's backup job).
- `site restore <name> [--backup ID]`: a deployed site is restored in place, then updated. A deleted (archived) site gets its backup back in its own VMID and returns to the declaration from `~/config/webhost-deleted/<name>.json`. Changes after the backup are lost.
- Deleted sites keep their private mirror, inspection result and deploy token.

## Backup clean-up

`webhost-manager backups prune [--apply] [--json]` lists:

- restore points past their retention (`retention.siteBackups`, else the site's backup policy); the newest of each guest is never listed, and all of a canary's are, since canaries are not backed up
- deleted sites whose `deletedSiteBackups` window is over
- totals

Without `--apply` nothing is deleted. `--apply` deletes (`pvesm free` per restore point, `backup-manager purge <vmid> --yes` per deleted site) while `retention.prune` is true; when it is false `--apply` only previews. Only guests of the webhost VMID range that belong to a declared site, a canary or a deleted-site record are touched.

A user timer, `webhost-backups-prune.timer`, runs it with `--apply` daily at 04:15.

## Portal sync

`webhost-manager portal sync` serves the site portal. A user timer, `webhost-portal-sync.timer`, runs it every minute. It:

- writes the portal's settings (`/etc/webhost/portal.json`), the gate key (`/etc/webhost/portal-gate.json`, read from Authentik's API with `~/.authentik-credentials.txt`, refreshed hourly) and the site list (`/srv/webhost/portal/sites.json`)
- looks up each requester's groups in Authentik and ignores the groups the request states; a user Authentik does not know is rejected
- validates each create request: name free, domain unused, template exists, owner's limit, the environment exists and the requester's groups may use it, the domain fits the environment (or is an own domain under none)
- adds the site to the declaration with its `owner`, has its content inspected, and creates it only if the inspection passes; a blocked inspection rejects the request with the findings before any container exists
- pushes the log of a running create or restore to `/srv/webhost/portal/logs/<request>.log` every 10 s, with colour codes stripped and secrets hidden
- lists the restore points the portal shows (`backups.json`)
- writes `/srv/webhost/portal/health.json` for the Health page

`webhost-manager portal checks` (user timer `webhost-portal-checks.timer`, every 10 minutes) refreshes the crawler statistics the portal shows (`/srv/webhost/portal/crawlers.json`, at most every 30 minutes) and the platform settings checklist (`baseline.json`, at most every 6 hours).

Other request kinds:

| Kind | Who | What happens |
|---|---|---|
| `delete` | owner or installer | archives the site |
| `restore` | owner or installer | restores a backup, in place or for a deleted site |
| `token` | owner or installer | sets or removes a deploy token |
| `analytics` | owner or installer | analytics on or off; only the site's web server is reloaded, no update or restart |
| `crawlers` | owner or installer | sets `options.crawlers`; only the site's web server is reloaded |
| `dbinit` | owner or installer | sets `options.dbInit` and loads the schema |
| `webhost-settings` | installer | changes the Settings page's fields (rewrites the declaration through the manager's schema check) |
| `backup-delete` | installer | deletes one backup, never the newest |
