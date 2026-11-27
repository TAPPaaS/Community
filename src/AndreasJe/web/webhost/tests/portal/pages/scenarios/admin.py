"""Administration pages (installer only): settings, health in three states, the settings request (page files 70-79)."""
import os


def run(api):
    W, now, conf = api.WORK, api.now, api.conf
    conf.update({"site_limit": 10, "max_upload_mb": 100, "snapshot_refresh": 20, "archive_unlisted": False, "defaults": {"analytics": False, "crawlers": "allow"},
                 "groups": ["webhost", "installer"], "admin_groups": ["installer"], "vmid_range": {"min": 6300, "max": 6499},
                 "runtimes": ["static", "php", "node", "python"],
                 "retention": {"siteBackups": "5w", "deletedSiteBackups": 30, "analyticsMonths": 0, "siteLogDays": 7, "prune": True}, "retention_enforced": {"siteBackups": True},
                 "template_sources": [{"name": "acme", "commit": "0123456789abcdef0123456789abcdef01234567"}]})
    api.render("70-admin-settings", "Administration: settings", "admin_settings", admin=True, path="/admin/settings")
    api.render("71-admin-settings-error", "Administration: settings with errors", "admin_settings",
               {"site_limit": "Sites per owner is a whole number from 1 to 100.", "max_upload_mb": "Largest upload is a whole number from 10 to 2000.",
                "site_backups": "Backups are kept for a period such as 5w, 3m or 1y, from 1w to 10y.", "analytics_months": "Analytics older than this are deleted: a whole number of months from 1 to 60."},
               {"site_limit": "0", "max_upload_mb": "5000", "archive_unlisted": True, "site_backups": "forever", "analytics_mode": "limit", "analytics_months": "99"}, admin=True, path="/admin/settings")
    api.render("72-admin-forbidden", "Administration: a non-installer is refused", "admin_health", path="/admin/health")
    api.render("73-admin-health-missing", "Administration: health, not checked yet", "admin_health", admin=True, path="/admin/health")
    good = {"checked": now - 80, "slow_checked": now - 400, "refresh_hours": 20,
            "snapshots": [{"runtime": rt, "lock": "20261103T080000Z", "age_hours": 2 + i, "previous": "20261102T060000Z", "halted": None,
                           "canary": {"state": "promoted", "snapshot": "20261103T080000Z", "at": now - 7200}} for i, rt in enumerate(("static", "php", "node"))],
            "mirror": {"timer": "active", "result": "success", "last_run": now - 14, "sources": 5, "blocked": 0},
            "analytics": {"wanted": True, "service": "active", "heartbeat": True},
            "crawlers": {"file_mtime": now - 86400 * 2, "operators": 9},
            "portal": {"waiting": 0, "failed": 1, "waiting_oldest": None, "uploads_kb": 148480, "disk": {"total_kb": 8388608, "avail_kb": 5452595}},
            "prune": {"enabled": True, "checked": now - 3600, "backups": 14, "size": 19327352832, "sites": 3, "purges": 1}}
    api.wj(f"{W}/health.json", good)
    api.render("74-admin-health-ok", "Administration: health, all in order", "admin_health", admin=True, path="/admin/health")
    bad = dict(good, checked=now - 1500,
               snapshots=[good["snapshots"][0],
                          {"runtime": "php", "lock": "20261030T080000Z", "age_hours": 98, "previous": "20261029T080000Z",
                           "halted": {"snapshot": "20261031T080000Z", "site": "canary-php"}, "canary": {"state": "failed", "snapshot": "20261102T080000Z", "at": now - 3600}}],
               mirror={"timer": "active", "result": "failed", "last_run": now - 4000, "sources": 5, "blocked": 1},
               analytics={"wanted": True, "service": "failed", "heartbeat": False},
               crawlers={"file_mtime": now - 86400 * 9, "operators": 7},
               portal={"waiting": 2, "failed": 3, "waiting_oldest": now - 1400, "uploads_kb": 2411724, "disk": {"total_kb": 8388608, "avail_kb": 524288}})
    api.wj(f"{W}/health.json", bad)
    api.wj(f"{W}/backups.json", {"sites": {"portfolio": [{"volid": "s:backup/ct/1/2026-11-03T01:30:00Z", "time": now - 3600 * 8}], "docs": [{"volid": "s:backup/ct/2/x", "time": now - 86400 * 4}]}, "deleted": []})
    os.utime(f"{W}/backups.json", (now - 600, now - 600))
    api.render("75-admin-health-problems", "Administration: health, with problems", "admin_health", admin=True, path="/admin/health")
    conf["retention"]["prune"] = False; conf["retention_enforced"] = {"siteBackups": False}
    api.render("78-admin-settings-prune-off", "Administration: settings, deleting backups off", "admin_settings", admin=True, path="/admin/settings")
    api.wj(f"{W}/health.json", good)
    api.render("79-admin-health-prune-off", "Administration: health, deleting backups off", "admin_health", admin=True, path="/admin/health")
    conf["retention"]["prune"] = True; conf["retention_enforced"] = {"siteBackups": True}
    os.remove(f"{W}/health.json")
    api.req("20261103T095500Z-cccc01", kind="webhost-settings", user="akadmin", groups=["installer"], status="done",
            settings={"siteLimit": 20, "analytics": True, "crawlers": "no-ai"}, message="Saved: sites per owner 20, analytics default on, crawler default no-ai.",
            created="2026-11-03T09:55:00Z", updated="2026-11-03T09:55:40Z")
    api.render("76-admin-request-done", "Request: settings saved", "request_page", "20261103T095500Z-cccc01", admin=True)
    api.req("20261103T095600Z-cccc02", kind="webhost-settings", user="akadmin", groups=["installer"], status="rejected", settings={"maxUploadMb": 5},
            message="Largest upload must be a whole number from 10 to 2000.", created="2026-11-03T09:56:00Z", updated="2026-11-03T09:56:10Z")
    api.render("77-admin-request-refused", "Request: settings refused", "request_page", "20261103T095600Z-cccc02", admin=True)
    api.req("20261103T095700Z-cccc03", kind="backup-delete", site="portfolio", user="akadmin", groups=["installer"], status="done", volid="tappaas_backup:backup/ct/6300/2026-10-01T01:30:00Z",
            message="The backup is deleted.", created="2026-11-03T09:57:00Z", updated="2026-11-03T09:57:40Z")
    api.render("7a-admin-request-backup-delete", "Request: a backup deleted", "request_page", "20261103T095700Z-cccc03", admin=True)
