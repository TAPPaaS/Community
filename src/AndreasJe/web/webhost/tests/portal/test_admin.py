#!/usr/bin/env python3
"""Administration pages: navigation, installer-only access, the settings request, the health page. Runnable alone: python3 tests/portal/test_admin.py"""
import calendar, importlib.util, json, os, re, sys, tempfile, time, types

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
NOW = calendar.timegm((2026, 11, 3, 10, 4, 0))
time.time = lambda: float(NOW)
WORK = tempfile.mkdtemp()
for d in ("requests", "inspect"):
    os.makedirs(f"{WORK}/{d}")
os.environ.update(WEBHOST_PORTAL_DATA=WORK, WEBHOST_INSPECT=f"{WORK}/inspect")
sys.path.insert(0, os.path.join(ROOT, "guest"))
spec = importlib.util.spec_from_file_location("portal", os.path.join(ROOT, "guest", "webhost-portal.py"))
P = importlib.util.module_from_spec(spec); spec.loader.exec_module(P)
import portal_core as C
import portal_admin as A

fails = []


def check(name, ok):
    print(f"{name} {'ok' if ok else 'FAIL'}")
    if not ok:
        fails.append(name)


def wj(path, obj):
    json.dump(obj, open(path, "w"))


def text(markup):
    markup = re.sub(r"<(style|svg)\b.*?</\1>", "", markup, flags=re.S)
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", markup))


CONF = {"base_domain": "x.dk", "templates": [], "site_limit": 12, "max_upload_mb": 250, "snapshot_refresh": 24, "archive_unlisted": True,
        "defaults": {"analytics": True, "crawlers": "no-training"}, "groups": ["webhost", "installer"], "admin_groups": ["installer"],
        "vmid_range": {"min": 6300, "max": 6499}, "runtimes": ["static", "php"], "template_sources": [{"name": "acme", "commit": "0123456789abcdef0123456789abcdef01234567"}]}
out = {}
h = P.Portal.__new__(P.Portal)
h.server = types.SimpleNamespace(conf=CONF)
h.send = lambda code, body, *a, **k: out.update(code=code, body=body)
h.redirect = lambda to: out.update(code=303, to=to)
h.write_request = lambda r, token=None: out.update(req=r) or "rid-1"
ann = {"user": "ann", "groups": ["webhost"], "admin": False, "csrf": "c"}
root = {"user": "root", "groups": ["installer"], "admin": True, "csrf": "c"}


def run(fn, *args):
    out.clear()
    fn(*args)
    return out


# navigation
page_admin = C.page("t", "root", "x", admin=True)
page_plain = C.page("t", "ann", "x")
check("nav-group-for-admin", page_admin.count('href="/admin/settings"') == 2 and page_admin.count('href="/admin/health"') == 2 and "Administration" in page_admin)
check("nav-group-not-for-others", "/admin/" not in page_plain and "Administration" not in page_plain)
check("nav-installer-flag-shows-it", 'href="/admin/health"' in C.page("t", "root", "x", installer=True))
check("nav-current-marked", 'href="/admin/health" aria-current="page"' in C.page("t", "root", "x", admin=True, nav="health")
      and 'href="/admin/settings" aria-current="page"' not in C.page("t", "root", "x", admin=True, nav="health"))
check("pages-pass-admin", all(f'href="/admin/health"' in run(fn, root)["body"] for fn in (h.admin_settings, h.admin_health)))
check("crumbs", "Administration" in run(h.admin_settings, root)["body"] and '<b aria-current="page">Settings</b>' in out["body"]
      and '<b aria-current="page">Health</b>' in run(h.admin_health, root)["body"])

# installer only
for name, fn, args in (("settings", h.admin_settings, (ann,)), ("health", h.admin_health, (ann,)), ("settings-post", h.admin_settings_save, (ann, {"csrf": "c", "site_limit": "5"}))):
    o = run(fn, *args)
    check(f"403-{name}", o["code"] == 403 and "cannot do that" in o["body"] and "/admin/" not in o["body"] and "req" not in o)

# settings form
body = run(h.admin_settings, root)["body"]
check("form-shows-current-values", all(x in body for x in ('name="site_limit" value="12"', 'name="max_upload_mb" value="250"', 'name="snapshot_refresh" value="24"')))
check("form-shows-defaults", re.search(r'name="analytics" value="on" checked', body) and re.search(r'name="crawlers" value="no-training" checked', body) and re.search(r"name='archive_unlisted' value='1' checked", body))
check("form-has-csrf-and-action", 'action="/admin/settings"' in body and 'name="csrf" value="c"' in body)
check("form-says-nothing-interrupted", body.count("interrupted") >= 3 or text(body).count("nothing is interrupted") >= 2)
check("readonly-info", all(x in body for x in ("Portal groups", "6300 to 6499", "acme", "0123456789ab")) and "0123456789abcdef0123456789abcdef01234567" not in body)

# saving
same = {"site_backups": "", "deleted_days": "30", "site_log_days": "7", "analytics_mode": "forever", "csrf": "c", "site_limit": "12", "max_upload_mb": "250", "snapshot_refresh": "24", "analytics": "on", "crawlers": "no-training", "archive_unlisted": "1", "backup_prune": "1", "scan_every": "daily"}
o = run(h.admin_settings_save, root, dict(same, site_limit="20", archive_unlisted="", analytics="off", crawlers="no-ai", evil="x", max_upload_mb="250"))
check("post-requests-only-changes", o["req"] == {"kind": "webhost-settings", "user": "root", "groups": ["installer"],
                                               "settings": {"siteLimit": 20, "analytics": False, "crawlers": "no-ai", "archiveUnlisted": False}} and o["to"] == "/requests/rid-1")
o = run(h.admin_settings_save, root, dict(same, max_upload_mb="500", snapshot_refresh="48"))
check("post-numbers", o["req"]["settings"] == {"maxUploadMb": 500, "snapshotRefresh": 48})
for name, bad in (("site-limit-0", {"site_limit": "0"}), ("site-limit-101", {"site_limit": "101"}), ("upload-9", {"max_upload_mb": "9"}), ("upload-2001", {"max_upload_mb": "2001"}),
                  ("refresh-721", {"snapshot_refresh": "721"}), ("text", {"site_limit": "ten"}), ("negative", {"site_limit": "-3"}), ("empty", {"snapshot_refresh": ""}),
                  ("crawler-policy", {"crawlers": "everything"}), ("analytics-value", {"analytics": "maybe"})):
    o = run(h.admin_settings_save, root, dict(same, **bad))
    check(f"refused-{name}", o["code"] == 400 and "req" not in o and "thing" in text(o["body"]) and 'aria-invalid="true"' in o["body"] or ("crawler" in name or "analytics" in name) and o["code"] == 400 and "req" not in o)
o = run(h.admin_settings_save, root, same)
check("nothing-changed-makes-no-request", "req" not in o and "Nothing is different" in o["body"])
o = run(h.admin_settings_save, root, dict(same, site_limit="7", max_upload_mb="x"))
check("error-keeps-typed-values", 'value="7"' in o["body"] and 'value="x"' in o["body"])
check("routes", all(x in open(os.path.join(ROOT, "guest", "webhost-portal.py")).read() for x in ('"/admin/settings"', '"/admin/health"', "admin_settings_save")))

ret = dict(same, site_backups="5W", deleted_days="14", site_log_days="3", analytics_mode="limit", analytics_months="13")
o = run(h.admin_settings_save, root, ret)
check("post-retention", o["req"]["settings"] == {"siteBackups": "5w", "deletedSiteBackups": 14, "siteLogDays": 3, "analyticsMonths": 13})
for name, bad in (("period-3d", {"site_backups": "3d"}), ("period-11y", {"site_backups": "11y"}), ("period-word", {"site_backups": "forever"}), ("deleted-0", {"deleted_days": "0"}),
                  ("deleted-366", {"deleted_days": "366"}), ("logs-31", {"site_log_days": "31"}), ("months-61", {"analytics_mode": "limit", "analytics_months": "61"}), ("mode", {"analytics_mode": "x"})):
    o = run(h.admin_settings_save, root, dict(same, **bad))
    check(f"refused-retention-{name}", o["code"] == 400 and "req" not in o)
o = run(h.admin_settings_save, root, dict(same, analytics_mode="limit", analytics_months="6"))
check("limit-needs-change", o["req"]["settings"] == {"analyticsMonths": 6})
CONF["retention"] = {"siteBackups": "5w", "deletedSiteBackups": 14, "analyticsMonths": 0, "siteLogDays": 3}
body = run(h.admin_settings, root)["body"]
check("retention-card", "Retention" in body and "name='site_backups' value='5w'" in body and re.search(r'name=.analytics_mode. value=.forever. checked', body) and "Keep forever" in body
      and "Site logs kept locally" in body and "newest backup of a site always stays" in body and 'name="deleted_days" value="14"' in body)
o = run(h.admin_settings_save, root, dict(same, site_backups="5w", deleted_days="14", site_log_days="3"))
check("retention-unchanged-is-no-request", "req" not in o)
check("prune-checkbox-defaults-on", "name='backup_prune' value='1' checked" in body and "Delete backups when they pass their retention" in body and "Deleted backups cannot be restored." in body)
o = run(h.admin_settings_save, root, {k: v for k, v in dict(same, site_backups="5w", deleted_days="14", site_log_days="3").items() if k != "backup_prune"})
check("prune-off-is-requested", o["req"]["settings"] == {"backupPrune": False})
CONF["retention"]["prune"] = False
check("prune-checkbox-off", "name='backup_prune' value='1' checked" not in run(h.admin_settings, root)["body"])
CONF.pop("retention")

# the request page
rq = {"id": "20261103T100000Z-aaaaaa", "kind": "webhost-settings", "user": "root", "groups": ["installer"], "settings": {"siteLimit": 20, "analytics": True},
      "status": "done", "message": "Saved: sites per owner 20.", "created": "2026-11-03T10:00:00Z", "updated": "2026-11-03T10:00:40Z"}
wj(f"{WORK}/requests/{rq['id']}.json", rq)
body = run(h.request_page, root, rq["id"])["body"]
check("request-page-done", "The settings are saved." in body and "Sites per owner" in body and "Saved: sites per owner 20." in body and 'href="/admin/settings"' in body)
wj(f"{WORK}/requests/{rq['id']}.json", dict(rq, status="rejected", message="Only an installer may change the settings."))
check("request-page-refused", "The settings are unchanged." in run(h.request_page, root, rq["id"])["body"])

# health
check("health-missing", "Not checked yet" in run(h.admin_health, root)["body"])
HL = {"checked": NOW - 120, "slow_checked": NOW - 300, "refresh_hours": 20,
      "snapshots": [{"runtime": "static", "lock": "20261103T080000Z", "age_hours": 2, "previous": "20261102T060000Z", "halted": None, "canary": {"state": "promoted", "snapshot": "20261103T080000Z", "at": NOW - 7200}},
                    {"runtime": "php", "lock": "20261030T080000Z", "age_hours": 90, "previous": "", "halted": {"snapshot": "20261031T080000Z", "site": "canary-php"}, "canary": {"state": "failed", "snapshot": "20261102T080000Z", "at": NOW - 3600}}],
      "mirror": {"timer": "active", "result": "success", "last_run": NOW - 20, "sources": 5, "blocked": 1},
      "analytics": {"wanted": True, "service": "active", "heartbeat": True},
      "crawlers": {"file_mtime": NOW - 86400, "operators": 8},
      "portal": {"waiting": 0, "failed": 2, "waiting_oldest": None, "uploads_kb": 51200, "disk": {"total_kb": 8388608, "avail_kb": 5242880}}}
wj(f"{WORK}/health.json", HL)
wj(f"{WORK}/sites.json", [{"name": "portfolio", "state": "live"}, {"name": "old", "state": "live"}])
wj(f"{WORK}/backups.json", {"sites": {"portfolio": [{"volid": "s:backup/ct/1/2026-11-03T01:30:00Z", "time": NOW - 3600 * 8}], "old": [{"volid": "s:backup/ct/2/x", "time": NOW - 86400 * 5}]}, "deleted": []})
body = run(h.admin_health, root)["body"]
t = text(body)
check("health-renders", out["code"] == 200 and all(x in t for x in ("Package snapshots", "Git mirrors and inspection", "Visitor analytics", "Crawler address ranges", "Portal", "Backups", "Retention")))
check("health-halt-and-canary", "halted" in t and "canary-php" in t and "failed on the canary" in t)
check("health-stale-backup-listed", "old" in t and "1 site without a restore point" in t)
check("health-pills", body.count('class="pill ok">ok<') >= 3 and "needs attention" in t and "Checked 2 minutes ago" in t)
check("health-summary", "areas need attention" in t or "area needs attention" in t)
check("health-sizes", "50.0 MB" in t and "5.0 GB of 8.0 GB (62%)" in t)
check("health-no-script", "<script" not in body)
wj(f"{WORK}/health.json", dict(HL, snapshots=[HL["snapshots"][0]], checked=NOW - 30, mirror=dict(HL["mirror"]), portal=dict(HL["portal"])))
wj(f"{WORK}/backups.json", {"sites": {"portfolio": [{"volid": "x", "time": NOW - 3600}], "old": [{"volid": "y", "time": NOW - 3600}]}, "deleted": []})
CONF["retention_enforced"] = {"siteBackups": True}
HP = {"enabled": True, "checked": NOW - 60, "backups": 12, "size": 3 * 1073741824, "sites": 2, "purges": 1}
wj(f"{WORK}/health.json", dict(HL, snapshots=[HL["snapshots"][0]], checked=NOW - 30, mirror=dict(HL["mirror"]), portal=dict(HL["portal"]), prune=HP))
t = text(run(h.admin_health, root)["body"])
check("health-next-cleanup", "Next clean-up" in t and "12 backups (3.0 GB) from 2 sites, 1 deleted site purged" in t and "not enforce" not in t)
CONF["retention_enforced"] = {"siteBackups": False}
t = text(run(h.admin_health, root)["body"])
check("health-prune-off-is-info", "Deleting backups past their retention is off" in t and "Next clean-up" not in t and "not enforced" in t)
CONF["retention_enforced"] = {"siteBackups": True}
wj(f"{WORK}/health.json", dict(HL, snapshots=[HL["snapshots"][0]], checked=NOW - 30, mirror=dict(HL["mirror"]), portal=dict(HL["portal"])))
check("health-all-good", "Everything is in order." in text(run(h.admin_health, root)["body"]))
wj(f"{WORK}/health.json", dict(HL, snapshots=[HL["snapshots"][0]], checked=NOW - 1800, crawlers={"file_mtime": NOW - 9 * 86400, "operators": 8},
                              mirror={"timer": "inactive", "result": "failed", "last_run": NOW - 3000, "sources": 5, "blocked": 0},
                              analytics={"wanted": True, "service": "failed", "heartbeat": False}))
t = text(run(h.admin_health, root)["body"])
check("health-problems-named", all(x in t for x in ("more than 7 days old", "timer is not running", "not run in the last 10 minutes", "does not answer", "not reported for more than 10 minutes")))
wj(f"{WORK}/health.json", dict(HL, analytics={"wanted": False, "service": "inactive", "heartbeat": False}))
check("health-analytics-off-is-fine", "no site counts visitors" in text(run(h.admin_health, root)["body"]))

# environments card and request
conf_env = h.server.conf
conf_env["environments"] = [{"name": "main", "displayName": "Main", "primary": "example.com", "aliases": ["example.net"], "groups": [], "default": True},
                            {"name": "labs", "displayName": "Labs", "primary": "example.org", "aliases": [], "groups": ["webhost", "staff"], "default": False}]
body = run(h.admin_settings, root)["body"]
check("env-card-shows-domains-and-groups", "Environments" in body and "example.com" in body and "example.net" in body and "name='env_groups_labs' value='webhost, staff'" in body
      and "name='env_groups_main' value=''" in body and "site-manager" in body)
o = run(h.admin_settings_save, root, dict(same, env_groups_main="staff, ops", env_groups_labs="webhost, staff"))
check("env-post-requests-only-changed", o["req"]["settings"] == {"environments": {"main": ["ops", "staff"]}})
o = run(h.admin_settings_save, root, dict(same, env_groups_labs=""))
check("env-post-empty-means-everyone", o["req"]["settings"] == {"environments": {"labs": []}})
o = run(h.admin_settings_save, root, dict(same, env_groups_labs="bad group!"))
check("env-post-bad-group-refused", o["code"] == 400 and "req" not in o and 'aria-invalid="true"' in o["body"] and 'href="#env_groups_labs"' in o["body"])
del conf_env["environments"]
check("env-card-absent-without-environments", "Who may create sites here" not in run(h.admin_settings, root)["body"])

# vulnerability scan schedule
body = run(h.admin_settings, root)["body"]
check("scan-card-default-daily", "Vulnerability scan" in body and re.search(r'name="scan_every" value="daily" checked', body))
o = run(h.admin_settings_save, root, dict(same, scan_every="6h"))
check("scan-post-requests-change", o["req"]["settings"] == {"scanEvery": "6h"})
o = run(h.admin_settings_save, root, dict(same, scan_every="hourly"))
check("scan-post-bad-value-refused", o["code"] == 400 and "req" not in o and 'href="#scan_every"' in o["body"])

print(f"test_admin: {len(fails)} failed")
sys.exit(1 if fails else 0)
