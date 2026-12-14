# Changelog

Versions of the specification; the module version follows it (0.24 is module 0.24.0).

- **v0.26 (2026-12-13)**: `public.aliases` — other host names (www, the bare domain, an old name) that redirect to the site's domain, through core's `proxyAliases` (9.4); removing one withdraws it; #897 remains open for wildcard routes only. A host name belongs to one site: an alias that is another site's domain or alias is refused, by the manager and the portal; a platform whose proxy has no `proxyAliases` refuses aliases with a clear message. Nodes are reached at the address core's node reader gives (a pvehost instance's own address, or `TAPPAAS_MGMT_DOMAIN`), not always `<node>.mgmt.internal`.
- **v0.25 (2026-12-13)**: the retired `configuration.json` is no longer read: the nodes come from core's node reader, the base domain from the environment's primary domain (the site's default environment when the webhost's own has none); a canary is installed in the environment its name comes from, and without any public domain the existing canary is kept.
- **v0.24 (2026-11-27)**: the mothership looks up who asks in Authentik instead of believing the request (11.1); the portal can no longer read deploy tokens; an advisory without a CVSS score is rated by its advisory or counted as high (8.2); sites believe a forwarded client address only from the platform proxy (9.3); OSV-Scanner is pinned (7.2); WordPress has its own section (7.5) and refuses code changes from wp-admin unless `options.wpFileMods` allows them; `prune` is now `archiveUnlisted`; crawler statistics and the checklist run on their own timer; two risks added (19).
- **v0.23 (2026-11-25)**: a canary's backup policy says why it is off, so the platform's health report tells it as a decision (#982); the acknowledgement stays only for a platform without that; the fallbacks closed upstream are retired (#982, #983); wording corrections.
- **v0.22 (2026-11-25)**: unused packages of the stock image are removed (wget, the DNS tools with lmdb); the module ships its CVE decisions for the platform's scan (18.4).
- **v0.21 (2026-11-25)**: canaries are acknowledged in the platform's health report; a failed fetch no longer fails the site agent; the SSH client is removed too.
- **v0.20 (2026-11-24)**: the scan after a publish is queued outside the mirror's loop; a browser library finding never counts as critical; what leaves the cluster and the scanners' trust are stated; corrections (publish time, Caddy's source, status).
- **v0.19 (2026-11-24)**: dependencies without a lockfile and every third-party script are found, checked and listed in the SBOM; a platform settings checklist per template; PHP session and error hardening (D30).
- **v0.18 (2026-11-24)**: browser libraries are scanned in every release, static ones included, and listed in the SBOM (D30); the portal shows a site's real state.
- **v0.17 (2026-11-24)**: the decision record is rewritten as this specification; the vulnerability scan's schedule is a setting (D30); module status Production.
- **v0.16**: nightly vulnerability scan, SBOMs and the Security page (D30).
- **v0.15**: documents tidied.
- **v0.14**: environments (D29).
- **v0.13**: backups deleted by retention; canaries not backed up (D28).
- **v0.12**: Administration pages (D28).
- **v0.11**: growth limits on sites (D11).
- **v0.10**: core's journal client (D11); crawlers built (D27).
- **v0.9**: fallbacks brought up to date with core.
- **v0.8**: crawlers (D27).
- **v0.7**: portal dashboard design (D24).
- **v0.6**: analytics insertion; first schema from the release (D25, D26).
- **v0.5**: visitor analytics (D25).
- **v0.4**: readable portal (D24).
- **v0.3**: data folders, PHP-FPM reload, deploy target (D21–D23).
- **v0.2**: site portal, release inspection (D17, D18).
- **v0.1**: first version.
