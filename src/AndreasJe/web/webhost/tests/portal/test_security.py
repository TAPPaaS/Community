#!/usr/bin/env python3
"""Security: the installers' page, the Health card, the site page, the home row and the SBOM download. Runnable alone: python3 tests/portal/test_security.py"""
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
import portal_security as S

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


def ts(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def vuln(critical=0, high=0, scanned=True, reason=None, packages=12, checked=NOW - 3600):
    fs = ([{"level": "block", "rule": "vulnerable-dependency", "file": "package-lock.json", "detail": "lodash 4.17.4", "ids": ["GHSA-crit-0001"],
            "package": "lodash", "version": "4.17.4", "score": 9.8}] * critical
          + [{"level": "warn", "rule": "vulnerable-dependency", "file": "package-lock.json", "detail": "express 4.0.0", "ids": ["GHSA-high-0002"],
              "package": "express", "version": "4.0.0", "score": 7.5}] * high)
    return {"rev": "0123456789abcdef0123456789abcdef01234567", "checked": ts(checked), "scanned": scanned, "reason": reason, "packages": packages,
            "findings": fs, "critical": critical, "high": high, "other": 0, "accepted": 0}


CONF = {"base_domain": "x.dk", "templates": [], "groups": ["webhost", "installer"], "admin_groups": ["installer"]}
SITES = [{"name": "app", "owner": "ann", "template": "node-app", "runtime": "node", "domain": "app.x.dk", "state": "live", "source": {"repo": "https://e.invalid/a.git", "ref": "main"}},
         {"name": "page", "owner": "ann", "template": "static", "runtime": "static", "domain": "page.x.dk", "state": "live", "source": {"repo": "https://e.invalid/p.git", "ref": "main"}},
         {"name": "wp", "owner": "bo", "template": "wordpress", "runtime": "php", "domain": "wp.x.dk", "state": "live", "source": {}}]
wj(f"{WORK}/sites.json", SITES)
out = {}
h = P.Portal.__new__(P.Portal)
h.server = types.SimpleNamespace(conf=CONF)
h.send = lambda code, body, *a, **k: out.update(code=code, body=body, ctype=a[0] if a else k.get("ctype"), headers=k.get("headers") or (a[1] if len(a) > 1 else {}))
h.redirect = lambda to: out.update(code=303, to=to)
ann = {"user": "ann", "groups": ["webhost"], "admin": False, "csrf": "c"}
bo = {"user": "bo", "groups": ["webhost"], "admin": False, "csrf": "c"}
root = {"user": "root", "groups": ["installer"], "admin": True, "csrf": "c"}


def run(fn, *args):
    out.clear()
    fn(*args)
    return out


# navigation and access
check("nav-has-security", 'href="/admin/security"' in C.page("t", "root", "x", admin=True) and "/admin/security" not in C.page("t", "ann", "x"))
check("security-installer-only", run(h.admin_security, ann)["code"] == 403)

# not scanned yet
body = text(run(h.admin_security, root)["body"])
check("security-not-scanned-yet", "app" in body and "Not scanned yet" in body and "wp" not in body.split("What is covered")[0])
card = S.health_card(h, NOW)
check("health-first-scan-pending", "not scanned yet" in card and "card attn" not in card)

# calm: a scanned app and a static page
wj(f"{WORK}/inspect/app.vulns.json", vuln(high=1))
wj(f"{WORK}/inspect/app.sbom.json", {"bomFormat": "CycloneDX", "components": []})
wj(f"{WORK}/inspect/page.vulns.json", vuln(reason="no-dependencies", packages=0))
body = text(run(h.admin_security, root)["body"])
check("security-calm", "Nothing critical. 1 site has 1 lower finding." in body and "1 high" in body and "No dependencies found" in body and "none found" in body and "Browser libraries" in body)
check("security-sbom-link", "href='/sites/app/sbom'" in out["body"] and "/sites/page/sbom" not in out["body"])
card = S.health_card(h, NOW)
check("health-calm", "card attn" not in card and "With dependencies scanned" in text(card) and "/admin/security" in card)
wj(f"{WORK}/health.json", {"checked": NOW - 60})
check("health-page-has-card", "Vulnerabilities" in text(run(h.admin_health, root)["body"]))

# critical
wj(f"{WORK}/inspect/app.vulns.json", vuln(critical=1, high=1))
body = text(run(h.admin_security, root)["body"])
check("security-critical-call", "1 site runs a release with a known critical vulnerability" in body and "1 critical" in body and "GHSA-crit-0001" in body)
check("health-critical-attn", "card attn" in S.health_card(h, NOW) and "app" in text(S.health_card(h, NOW)))
rows = S.needs(SITES)
check("home-row-vulnerable", len(rows) == 1 and rows[0][0] == "app" and rows[0][1] == "vulnerable" and "GHSA-crit-0001" in rows[0][2])
run(h.detail, ann, "app")
check("site-status-says-vulnerable", "known critical vulnerability" in text(out["body"]).split("Dependencies")[0] and "Nothing needs doing" not in out["body"])
check("site-dependencies-card", "Dependencies" in out["body"] and "1 critical" in out["body"] and "/sites/app/sbom" in out["body"])
run(h.detail, ann, "page")
check("static-site-card-explains", "No dependencies found" in text(out["body"]))
lib = {"level": "warn", "rule": "vulnerable-browser-library", "file": "index.html → https://cdn.example/jquery/2.1.3/jquery.min.js", "detail": "jquery 2.1.3",
       "ids": ["CVE-2020-11022"], "package": "jquery", "version": "2.1.3", "severity": "medium"}
wj(f"{WORK}/inspect/page.vulns.json", dict(vuln(packages=1), findings=[lib], other=1))
run(h.detail, ann, "page")
check("browser-library-shown", "jquery 2.1.3" in text(out["body"]) and "browser library · 1 advisory" in text(out["body"]) and "1 lower" in text(out["body"])
      and "CVE-2020-11022" in text(out["body"]) and "Used in index.html → https://cdn.example/jquery/2.1.3/jquery.min.js" in text(out["body"]))
grouped = dict(vuln(packages=1), other=2, findings=[lib, dict(lib, ids=["jquery<2.999.999"], severity="low", detail="jquery 2.1.3: jquery<2.999.999 (low): End of life")])
wj(f"{WORK}/inspect/page.vulns.json", grouped)
body = text(run(h.admin_security, root)["body"])
check("findings-grouped-per-version", body.count("jquery 2.1.3") == 1 and "2 advisories" in body and "End of life" in body and "jquery<2.999.999" not in body)
check("no-empty-owner-field", " · · " not in body)
wj(f"{WORK}/inspect/page.vulns.json", vuln(reason="no-dependencies", packages=0))
wj(f"{WORK}/inspect/app.vulns.json", vuln())
check("security-nothing-known", "No known vulnerabilities in any live release" in text(run(h.admin_security, root)["body"]))

# stale scan
wj(f"{WORK}/inspect/app.vulns.json", vuln(checked=NOW - 3 * 86400))
check("health-stale-scan", "not scanned in the last 36 hours" in text(S.health_card(h, NOW)))

CONF["security"] = {"scan_every": "weekly"}
check("health-stale-follows-schedule", "card attn" not in S.health_card(h, NOW) and "every Monday" in text(S.health_card(h, NOW)))
wj(f"{WORK}/inspect/app.vulns.json", vuln(checked=NOW - 8 * 86400))
check("health-stale-weekly", "not scanned in the last 180 hours" in text(S.health_card(h, NOW)))
CONF.pop("security")

# a site started outside the platform's resume still carries the suspended mark
import portal_home as HM
marked = [dict(SITES[0], recorded_suspended=True)] + SITES[1:]
rows = HM.needs(h, root, marked, {x["name"]: {} for x in marked})
check("home-row-suspended-mark-installer", any(k == "suspended-mark" and "module-manager resume app" in r for _, k, r in rows))
rows = HM.needs(h, ann, marked, {x["name"]: {} for x in marked})
check("home-row-suspended-mark-not-for-owner", not any(k == "suspended-mark" for _, k, r in rows))

# what the release uses, from its SBOM
wj(f"{WORK}/inspect/app.sbom.json", {"bomFormat": "CycloneDX", "components": [
    {"name": "phpmailer/phpmailer", "version": "6.5.1", "properties": [{"name": "webhost:identified-by", "value": "version-in-code"}]},
    {"name": "https://www.googletagmanager.com/gtag/js", "properties": [{"name": "webhost:identified-by", "value": "external-script"}]}]})
wj(f"{WORK}/inspect/app.vulns.json", vuln(packages=2))
run(h.detail, ann, "app")
t = text(out["body"])
check("site-uses-list", "What the release uses (2)" in t and "phpmailer/phpmailer 6.5.1 · copied into the code" in t and "outside script" in t
      and t.index("phpmailer") < t.index("googletagmanager") and "SBOM (2 components)" in t)

# platform settings read back from the container
wj(f"{WORK}/baseline.json", {"checked": NOW - 600, "sites": {"app": {"checked": NOW - 600, "checks": [
    {"id": "ssh", "title": "No SSH server", "ok": True, "detail": ""},
    {"id": "php-session", "title": "PHP session cookies: HttpOnly, Secure, SameSite, strict mode", "ok": False, "detail": "not set: secure"}]}}})
run(h.detail, ann, "app")
t = text(out["body"])
check("site-platform-settings", "Platform settings" in t and "1 not in place" in t and "not set: secure" in t and "No SSH server" in t)
body = text(run(h.admin_security, root)["body"])
check("security-platform-settings", "1 setting off" in body and "PHP session cookies: HttpOnly, Secure, SameSite, strict mode not in place" in body)
wj(f"{WORK}/baseline.json", {"checked": NOW - 600, "sites": {"app": {"checked": NOW - 600, "checks": [{"id": "ssh", "title": "No SSH server", "ok": True, "detail": ""}]}}})
check("security-settings-all-in-place", "platform settings: all 1 in place" in text(run(h.admin_security, root)["body"]))

# SBOM download
o = run(S.sbom, h, ann, "app")
check("sbom-owner-downloads", o["code"] == 200 and o["ctype"] == "application/vnd.cyclonedx+json"
      and 'filename="app-0123456789ab.cdx.json"' in (o["headers"] or {}).get("Content-Disposition", ""))
check("sbom-other-owner-404", run(S.sbom, h, bo, "app")["code"] == 404)
check("sbom-installer-downloads", run(S.sbom, h, root, "app")["code"] == 200)
check("sbom-missing-404", run(S.sbom, h, ann, "page")["code"] == 404)

print(f"test_security: {len(fails)} failed")
sys.exit(1 if fails else 0)
