"""Security: the installers' page, calm and with a critical finding; the site page's Dependencies card; the home row; the Health card."""
import json, time


def run(api):
    W = api.WORK
    path = f"{W}/inspect/api.vulns.json"
    calm = json.load(open(path))
    now = api.now
    api.wj(f"{W}/health.json", {"checked": now - 80, "slow_checked": now - 400, "refresh_hours": 20,
                                "snapshots": [{"runtime": rt, "lock": "20261103T080000Z", "age_hours": 2 + i, "previous": "20261102T060000Z", "halted": None,
                                               "canary": {"state": "promoted", "snapshot": "20261103T080000Z", "at": now - 7200}} for i, rt in enumerate(("static", "php", "node"))],
                                "mirror": {"timer": "active", "result": "success", "last_run": now - 14, "sources": 5, "blocked": 0},
                                "analytics": {"wanted": True, "service": "active", "heartbeat": True}, "crawlers": {"file_mtime": now - 86400 * 2, "operators": 9},
                                "portal": {"waiting": 0, "failed": 0, "waiting_oldest": None, "uploads_kb": 148480, "disk": {"total_kb": 8388608, "avail_kb": 5452595}}})
    api.render("7b-admin-security", "Administration: security, nothing critical", "admin_security", admin=True, path="/admin/security")
    api.render("7f-site-dependencies", "Site page: Dependencies card, one high finding", "detail", "shop")
    crit = dict(calm, critical=1, high=1, findings=[
        {"level": "block", "rule": "vulnerable-dependency", "file": "package-lock.json", "detail": "lodash 4.17.4: GHSA-jf85-cpcp-j695 (CVSS 9.1)",
         "ids": ["GHSA-jf85-cpcp-j695"], "package": "lodash", "version": "4.17.4", "score": 9.1},
        {"level": "warn", "rule": "vulnerable-dependency", "file": "package-lock.json", "detail": "express 4.17.1: GHSA-rv95-896h-c2vc (CVSS 7.5)",
         "ids": ["GHSA-rv95-896h-c2vc"], "package": "express", "version": "4.17.1", "score": 7.5}])
    api.wj(path, crit)
    api.render("7c-admin-security-critical", "Administration: security, a live release with a critical vulnerability", "admin_security", admin=True, path="/admin/security")
    api.render("7d-site-vulnerable", "Site page: a known critical vulnerability in the live release", "detail", "api")
    api.render("7e-home-vulnerable", "Sites dashboard: a vulnerable live release needs a person", "home")
    api.render("7g-admin-health-vulnerable", "Administration: health, a known critical vulnerability", "admin_health", admin=True, path="/admin/health")
    api.wj(path, dict(calm, checked=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(api.now - 3 * 86400))))
    api.render("7h-admin-health-scan-stale", "Administration: health, a scan older than 36 hours", "admin_health", admin=True, path="/admin/health")
    api.wj(path, calm)
