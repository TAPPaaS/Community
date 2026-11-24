"""Render every webhost portal page to static HTML with sample data.

Deterministic: time.time() is frozen at 2026-11-03 10:04 UTC, so two runs diff clean.
Page agents add states in scenarios/*.py (see scenarios/README.md), not here.
"""
import calendar, glob, importlib, importlib.util, json, os, re, shutil, sys, time, traceback, types
FROZEN = calendar.timegm((2026, 11, 3, 10, 4, 0))
time.time = lambda: float(FROZEN)
from urllib.parse import urlparse, parse_qs

SRC = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))
if len(sys.argv) < 2:
    print("usage: render.py <out-dir>", file=sys.stderr); sys.exit(2)
OUT = os.path.abspath(sys.argv[1])
WORK = OUT + "-data"
shutil.rmtree(WORK, ignore_errors=True); shutil.rmtree(OUT, ignore_errors=True)
for d in ("requests", "logs", "inspect"):
    os.makedirs(f"{WORK}/{d}", exist_ok=True)
os.makedirs(f"{OUT}/pages", exist_ok=True)
os.environ["WEBHOST_PORTAL_DATA"] = WORK
os.environ["WEBHOST_INSPECT"] = f"{WORK}/inspect"

spec = importlib.util.spec_from_file_location("portal", f"{SRC}/guest/webhost-portal.py")
P = importlib.util.module_from_spec(spec); spec.loader.exec_module(P)
import portal_core as C
C.ANALYTICS_MAP = f"{WORK}/analytics-sites.json"
C.COUNTRIES.update({"DK": "Denmark", "DE": "Germany", "SE": "Sweden", "US": "United States", "NO": "Norway", "GB": "United Kingdom"})

def wj(path, obj):
    with open(path, "w") as fh: json.dump(obj, fh)

# templates, as portal_settings hands them to the portal
tpls = []
for name in sorted(os.listdir(f"{SRC}/templates")):
    t = json.load(open(f"{SRC}/templates/{name}/template.json"))
    tpls.append({"name": t["template"], "runtime": t["runtime"], "summary": t.get("summary", ""), "group": t.get("group"),
                 "label": t.get("label"), "guide": t.get("guide", []), "database": t.get("database", "none"), "app": t.get("app")})
conf = {"base_domain": "example.org", "site_limit": 10, "templates": tpls}

sites = [
    {"name": "portfolio", "owner": "ann", "template": "static", "runtime": "static", "domain": "portfolio.example.org", "public": True,
     "source": {"repo": "https://codeberg.org/ann/portfolio.git", "ref": "main"}, "analytics": True, "state": "live"},
    {"name": "shop", "owner": "ann", "template": "lamp", "runtime": "php", "domain": "shop.example.org", "public": True,
     "source": {"repo": "https://codeberg.org/ann/shop.git", "ref": "main"}, "analytics": False, "dbInit": "db/schema.sql", "state": "live"},
    {"name": "blog", "owner": "ann", "template": "wordpress", "runtime": "php", "domain": "blog.example.org", "public": True,
     "source": {}, "analytics": False, "state": "live"},
    {"name": "api", "owner": "ann", "template": "node-app", "runtime": "node", "domain": "api.example.org", "public": False,
     "source": {"upload": True}, "analytics": False, "state": "live"},
    {"name": "docs", "owner": "ann", "template": "static", "runtime": "static", "domain": "docs.example.org", "public": False,
     "source": {"repo": "https://codeberg.org/ann/docs.git", "ref": "release"}, "analytics": True, "state": "live"},
]
sites[0]["crawlers"] = "no-training"; sites[1]["crawlers"] = "no-ai"
wj(f"{WORK}/sites.json", sites)
wj(C.ANALYTICS_MAP, {"portfolio": "00000000-0000-4000-8000-000000000001", "docs": "00000000-0000-4000-8000-000000000002"})
now = time.time()
wj(f"{WORK}/backups.json", {"sites": {s["name"]: [{"volid": f"tappaas_backup:backup/ct/63{i}/2026-11-0{d}T01:30:00Z", "time": now - d * 86400, "size": 1 << 30} for d in (1, 2, 3)]
                                      for i, s in enumerate(sites)},
                            "deleted": [{"name": "old-landing", "owner": "ann", "template": "static", "domain": "landing.example.org",
                                         "deleted": "2026-10-28T10:12:00Z", "backups": [{"volid": "tappaas_backup:backup/ct/6399/2026-10-28T01:30:00Z", "time": now - 6 * 86400}]}]})
_cat = {"googlebot": {"name": "Googlebot", "operator": "Google", "category": "search", "verifiable": True},
        "gptbot": {"name": "GPTBot", "operator": "OpenAI", "category": "ai-training", "verifiable": True},
        "claudebot": {"name": "ClaudeBot", "operator": "Anthropic", "category": "ai-training", "verifiable": False},
        "perplexitybot": {"name": "PerplexityBot", "operator": "Perplexity", "category": "ai-answers", "verifiable": True}}
wj(f"{WORK}/crawlers.json", {"updated": now - 1500, "catalog": _cat, "sites": {
    "portfolio": {"window_days": 7, "crawlers": [
        {"id": "googlebot", "state": "verified", "requests": 412, "refused": 0, "robots": True, "last": now - 1800, "pages": [{"path": "/", "n": 120}, {"path": "/portfolio", "n": 88}, {"path": "/about", "n": 40}]},
        {"id": "gptbot", "state": "claimed", "requests": 37, "refused": 37, "robots": False, "last": now - 86400, "pages": [{"path": "/", "n": 20}, {"path": "/blog/spring", "n": 17}]},
        {"id": "claudebot", "state": "unverified", "requests": 9, "refused": 9, "robots": True, "last": now - 7200, "pages": [{"path": "/contact", "n": 9}]},
        {"id": "newbot", "state": "unverified", "requests": 2, "refused": 0, "robots": False, "last": now - 300, "pages": []}]},
    "shop": {"window_days": 7, "crawlers": []}}})
ok = {"rev": "8890f8fd3bcb87a3cfa23442bb97999ebf7e9b8b", "checked": "2026-11-03T08:40:00Z", "verdict": "pass", "findings": []}
block = {"rev": "fd435d7b4157aa", "checked": "2026-11-03T08:41:00Z", "verdict": "block", "findings": [
    {"level": "block", "rule": "server-code-in-static", "file": "sources/app/index.php", "detail": "a static site serves files as they are; this would be served as source"},
    {"level": "block", "rule": "secret", "file": "private/send-sms.php", "detail": "an API key"},
    {"level": "warn", "rule": "config-file", "file": ".env.example", "detail": "a configuration file"}]}
for s in ("portfolio", "shop", "api", "blog"): wj(f"{WORK}/inspect/{s}.json", ok)
wj(f"{WORK}/inspect/docs.json", block)
with open(f"{WORK}/inspect/portfolio.history.jsonl", "w") as fh:
    for n, (r, v) in enumerate((("4c32cab3b5a2", "pass"), ("fd435d7b4157", "block"), ("8890f8fd3bcb", "pass"))):
        fh.write(json.dumps({"rev": r, "verdict": v, "checked": "2026-11-03T0%d:12:00Z" % (6 + n)}) + "\n")
open(f"{WORK}/inspect/portfolio.fetched", "w").close()
# the platform settings read back from each site (portal_security.baseline)
_base = lambda *off: [{"id": i, "title": t, "ok": i not in off, "detail": d if i in off else ""} for i, t, d in (
    ("ssh", "No SSH server", ""), ("listen", "Only port 80 open, everything else on loopback", ""), ("egress", "Outbound traffic filtered", ""),
    ("headers", "Security headers on every response", ""), ("journal", "Local logs capped", "the journald limit is not in place"))]
wj(f"{WORK}/baseline.json", {"checked": now - 1800, "sites": {
    "portfolio": {"checked": now - 1800, "checks": _base()}, "docs": {"checked": now - 1800, "checks": _base()},
    "api": {"checked": now - 1800, "checks": _base() + [{"id": "app-user", "title": "The app runs as its own user, not root", "ok": True, "detail": ""}]},
    "shop": {"checked": now - 1800, "checks": _base("journal") + [
        {"id": "php-errors", "title": "PHP hides its version and errors, and includes no URLs", "ok": True, "detail": ""},
        {"id": "php-session", "title": "PHP session cookies: HttpOnly, Secure, SameSite, strict mode", "ok": True, "detail": ""},
        {"id": "db-listen", "title": "MariaDB on loopback only", "ok": True, "detail": ""},
        {"id": "db-rights", "title": "Database users have rights on their own database only", "ok": True, "detail": ""}]}}})
# the nightly scan of live releases (portal_security): a static site, a PHP app with one high finding, a Node.js app with none
_ts = lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))
for _s, _v in {"portfolio": {"scanned": True, "reason": None, "packages": 3, "findings": [
                   {"level": "warn", "rule": "vulnerable-browser-library", "file": "about.html → https://cdnjs.example/ajax/libs/jquery/2.1.3/jquery.min.js and 6 more",
                    "detail": "jquery 2.1.3: CVE-2020-11022, GHSA-gxr4-xjj5-5px2 (medium): Regex in its jQuery.htmlPrefilter sometimes may introduce XSS", "ids": ["CVE-2020-11022", "GHSA-gxr4-xjj5-5px2"], "package": "jquery", "version": "2.1.3", "severity": "medium"},
                   {"level": "warn", "rule": "vulnerable-browser-library", "file": "about.html → https://cdnjs.example/ajax/libs/jquery/2.1.3/jquery.min.js and 6 more",
                    "detail": "jquery 2.1.3: jquery<2.999.999 (low): jQuery 1.x and 2.x are End-of-Life and no longer receiving security updates", "ids": ["jquery<2.999.999"], "package": "jquery", "version": "2.1.3", "severity": "low"}]},
               "docs": {"scanned": True, "reason": "no-dependencies", "packages": 0, "findings": []},
               "shop": {"scanned": True, "reason": None, "packages": 34, "findings": [
                   {"level": "warn", "rule": "vulnerable-dependency", "file": "composer.lock", "detail": "guzzlehttp/guzzle 7.4.0: GHSA-q559-8m2m-g699 (CVSS 7.5)",
                    "ids": ["GHSA-q559-8m2m-g699"], "package": "guzzlehttp/guzzle", "version": "7.4.0", "score": 7.5}]},
               "api": {"scanned": True, "reason": None, "packages": 87, "findings": []}}.items():
    _v.update(rev="8890f8fd3bcb87a3cfa23442bb97999ebf7e9b8b", checked=_ts(now - 5 * 3600), accepted=0,
              critical=sum(f["level"] == "block" for f in _v["findings"]), high=sum(f["level"] == "warn" and f.get("score", 0) >= 7 for f in _v["findings"]),
              other=sum(f["level"] == "warn" and f.get("score", 0) < 7 for f in _v["findings"]))
    wj(f"{WORK}/inspect/{_s}.vulns.json", _v)
    if _v["packages"]:
        wj(f"{WORK}/inspect/{_s}.sbom.json", {"bomFormat": "CycloneDX", "specVersion": "1.5", "components": []})

def req(rid, **r):
    r.setdefault("user", "ann"); r.setdefault("groups", ["webhost"]); r["id"] = rid
    wj(f"{WORK}/requests/{rid}.json", r)
    return rid

LOG = "[Info] Installing site 'shop' (VMID 6302)\n[Info] Step 2: Copy and validate module configuration\n[Info] php: provisioning 'shop'\n[Info] Step 4: Install\n"
reqs = {
    "create-creating": req("20261103T080000Z-aaaaa1", kind="create", site="shop", template="lamp", domain="shop.example.org", public=True,
                           source={"repo": "https://codeberg.org/ann/shop.git", "ref": "main"}, status="creating", message="Creating the site; this takes two to three minutes."),
    "create-live": req("20261103T080000Z-aaaaa2", kind="create", site="portfolio", template="static", domain="portfolio.example.org", public=True,
                       source={"repo": "https://codeberg.org/ann/portfolio.git", "ref": "main"}, status="live", message="Your site is live."),
    "create-failed": req("20261103T080000Z-aaaaa3", kind="create", site="shop", template="lamp", domain="shop.example.org", public=True,
                         source={"repo": "https://codeberg.org/ann/shop.git", "ref": "main"}, status="failed", message="Field memory: value 256 is below minimum 512"),
    "create-blocked": req("20261103T080000Z-aaaaa4", kind="create", site="docs", template="static", domain="docs.example.org", public=False,
                          source={"repo": "https://codeberg.org/ann/docs.git", "ref": "main"}, status="rejected", message="The inspection blocked the content: server-code-in-static (sources/app/index.php)."),
    "create-refused": req("20261103T080000Z-aaaaa5", kind="create", site="shop", template="lamp", domain="shop.example.org", source={}, status="rejected", message="A site named shop exists."),
    "restore-running": req("20261103T080000Z-aaaaa6", kind="restore", site="portfolio", backup="tappaas_backup:backup/ct/630/2026-11-02T01:30:00Z", status="restoring", message="Restoring portfolio; this takes a few minutes."),
    "restore-done": req("20261103T080000Z-aaaaa7", kind="restore", site="portfolio", status="live", message="portfolio is restored (2026-11-02T01:30:00Z)."),
    "delete-done": req("20261103T080000Z-aaaaa8", kind="delete", site="old-landing", status="done", message="old-landing is deleted. Its backups are kept: restore it under Deleted sites."),
    "token-done": req("20261103T080000Z-aaaaa9", kind="token", site="docs", status="done", message="The access token is saved; the next fetch uses it."),
    "analytics-applying": req("20261103T080000Z-aaaab1", kind="analytics", site="portfolio", enabled=True, domain="portfolio.example.org", status="applying", message="Turning analytics on for portfolio."),
    "analytics-on-auto": req("20261103T080000Z-aaaab2", kind="analytics", site="portfolio", enabled=True, domain="portfolio.example.org", status="done", message="Analytics are on. webhost adds the analytics line to your pages."),
    "analytics-on-manual": req("20261103T080000Z-aaaab3", kind="analytics", site="api", enabled=True, domain="api.example.org", status="done", message="Analytics are on."),
    "analytics-off": req("20261103T080000Z-aaaab4", kind="analytics", site="portfolio", enabled=False, domain="portfolio.example.org", status="done", message="Analytics are off. The numbers collected so far are kept."),
    "analytics-failed": req("20261103T080000Z-aaaab5", kind="analytics", site="portfolio", enabled=True, domain="portfolio.example.org", status="failed", message="Changing analytics for portfolio failed; nothing was changed."),
    "crawlers-applying": req("20261103T080000Z-aaaac1", kind="crawlers", site="portfolio", policy="no-training", status="applying", message="Changing the crawler policy of portfolio."),
    "crawlers-done": req("20261103T080000Z-aaaac2", kind="crawlers", site="portfolio", policy="no-ai", status="done", message="All AI crawlers are kept out; search engines still come in."),
    "crawlers-failed": req("20261103T080000Z-aaaac3", kind="crawlers", site="portfolio", policy="no-ai", status="failed", message="Changing the crawler policy of portfolio failed; nothing was changed."),
    "dbinit-done": req("20261103T080000Z-aaaab6", kind="dbinit", site="shop", file="db/schema.sql", status="done", message="Loaded db/schema.sql into the empty database."),
    "dbinit-failed": req("20261103T080000Z-aaaab7", kind="dbinit", site="shop", file="db/schema.sql", status="failed", message="The database refused db/schema.sql: ERROR 1064 (42000) at line 3: You have an error in your SQL syntax"),
}
with open(f"{WORK}/logs/{reqs['create-creating']}.log", "w") as fh: fh.write(LOG)
with open(f"{WORK}/logs/{reqs['create-failed']}.log", "w") as fh: fh.write(LOG + "[Error] Field memory: value 256 is below minimum 512\n")

# Umami answers, as the API shapes them
def series(days):
    unit = 3600 if days == 1 else 86400
    end = int(now // 3600 * 3600)
    pts = [time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(end - (n - 1) * unit)) for n in range(24 if days == 1 else days, 0, -1)]
    return {"pageviews": [{"x": p, "y": 500 + (i * 37) % 400} for i, p in enumerate(pts)],
            "sessions": [{"x": p, "y": 140 + (i * 19) % 90} for i, p in enumerate(pts)]}
METRICS = {"path": [{"x": "/", "y": 2110}, {"x": "/portfolio", "y": 840}, {"x": "/about", "y": 512}, {"x": "/contact", "y": 301}, {"x": "/blog/spring", "y": 188}],
           "referrer": [{"x": "", "y": 702}, {"x": "google.com", "y": 318}, {"x": "linkedin.com", "y": 141}, {"x": "github.com", "y": 77}, {"x": "duckduckgo.com", "y": 46}],
           "country": [{"x": "DK", "y": 783}, {"x": "DE", "y": 115}, {"x": "SE", "y": 90}, {"x": "US", "y": 77}, {"x": "NO", "y": 120}, {"x": "GB", "y": 99}],
           "device": [{"x": "desktop", "y": 745}, {"x": "mobile", "y": 488}, {"x": "tablet", "y": 51}],
           "browser": [{"x": "chrome", "y": 629}, {"x": "safari", "y": 347}, {"x": "firefox", "y": 167}, {"x": "edge", "y": 116}, {"x": "opera", "y": 25}],
           "event": [{"x": "cv-download", "y": 41}, {"x": "contact-form-sent", "y": 23}]}
def fake_cached(path, ttl=3600):
    wid = path.split("/")[2]
    if path.startswith("/realtime/"):
        return (now, {"urls": {"/": 4, "/portfolio": 3, "/about": 1}, "totals": {"visitors": 2}})
    if path.endswith("/active"):
        return (now, {"visitors": 0 if wid[-1] in "234" else 2})
    if "/event-data/values" in path:
        q = parse_qs(urlparse(path).query)
        return (now, [{"value": "cv.pdf", "total": 31}, {"value": "price-list.pdf", "total": 10}] if q.get("event") == ["download"] else [{"value": "Linen apron", "total": 12}])
    if wid[-1] in "234":  # docs: on, no visits yet
        return (now, {"pageviews": 0, "visitors": 0, "visits": 0, "bounces": 0, "totaltime": 0, "comparison": {}})
    if "/stats" in path:
        return (now, {"pageviews": 4930, "visitors": 1284, "visits": 1702, "bounces": 698, "totaltime": 228000,
                      "comparison": {"pageviews": 4523, "visitors": 1088, "visits": 1533, "bounces": 674, "totaltime": 185000}})
    if "/pageviews" in path:
        q = parse_qs(urlparse(path).query); days = round((int(q["endAt"][0]) - int(q["startAt"][0])) / 86400000)
        return (now, series(days))
    return (now, METRICS.get(parse_qs(urlparse(path).query)["type"][0], []))
C.Umami.cached = staticmethod(fake_cached)

# render
pages = []
def render(fname, title, fn, *args, path="/", admin=False, user=None, groups=None):
    """Call handler `fn` of the portal as a user (ann, or akadmin with admin=True) and save the page as pages/<fname>.html. Returns (status code, html)."""
    out = {"code": 200}
    h = P.Portal.__new__(P.Portal)
    h.server = types.SimpleNamespace(conf=conf)
    h.path = path
    h.send = lambda code, body, *a, **k: out.update(code=code, body=body)
    h.redirect = lambda to: out.update(body=f"redirect {to}")
    who = {"user": user or ("akadmin" if admin else "ann"), "groups": groups or (["installer"] if admin else ["webhost"]), "admin": admin, "csrf": "sample"}
    getattr(h, fn)(*args) if fn == "fail" else getattr(h, fn)(who, *args)
    body = re.sub(r'<meta http-equiv="refresh" content="\d+">', "", out["body"])
    with open(f"{OUT}/pages/{fname}.html", "w") as fh: fh.write(body)
    pages.append((fname, title))
    return out["code"], body

render("01-sites", "Sites (home)", "home")
render("02-sites-admin", "Sites, as an installer (sees every owner)", "home", admin=True)
render("03-new-site", "New site form", "new")
render("04-new-site-error", "New site form with an error", "new", "The name is lowercase letters, digits and hyphens, starting with a letter, at most 31 characters.", {"name": "My Site", "template": "lamp"})
render("05-site-static-analytics-on", "Site page: static, analytics on", "detail", "portfolio")
render("06-site-php-database", "Site page: PHP + MariaDB with Database card, analytics off", "detail", "shop")
render("07-site-wordpress", "Site page: WordPress", "detail", "blog")
render("08-site-node-upload", "Site page: Node.js, uploaded package, 'How to do it'", "detail", "api")
render("09-site-blocked", "Site page: newest release blocked at inspection", "detail", "docs")
for i, (k, t) in enumerate([("create-creating", "Request: creating (progress log)"), ("create-live", "Request: site is live (with guide)"),
                            ("create-failed", "Request: create failed"), ("create-blocked", "Request: first release blocked"),
                            ("create-refused", "Request: refused"), ("restore-running", "Request: restoring"),
                            ("restore-done", "Request: restored"), ("delete-done", "Request: deleted"), ("token-done", "Request: token saved"),
                            ("analytics-applying", "Request: turning analytics on"), ("analytics-on-auto", "Request: analytics on, automatic"),
                            ("analytics-on-manual", "Request: analytics on, app adds the line"), ("analytics-off", "Request: analytics off"),
                            ("analytics-failed", "Request: analytics failed"), ("dbinit-done", "Request: schema loaded"),
                            ("dbinit-failed", "Request: schema refused by the database"),
                            ("crawlers-applying", "Request: changing the crawler policy"), ("crawlers-done", "Request: crawler policy saved"),
                            ("crawlers-failed", "Request: crawler policy failed")], start=10):
    render(f"{i:02d}-request-{k}", t, "request_page", reqs[k])
render("30-analytics-overview", "Analytics overview (nav item)", "analytics", {}, path="/analytics")
for k, (period, t) in enumerate([("24h", "24 hours"), ("7d", "7 days"), ("30d", "30 days"), ("90d", "90 days")]):
    render(f"3{k + 1}-analytics-site-{period}", f"Site analytics dashboard, {t}", "site_analytics", "portfolio", {"period": [period]}, path=f"/sites/portfolio/analytics?period={period}")
render("35-analytics-setup-automatic", "Analytics setup: static site, waiting for the first visit", "site_analytics", "docs", {})
render("36-analytics-off-automatic", "Analytics off: PHP site (webhost adds the line)", "site_analytics", "shop", {})
render("37-analytics-howto-node", "Analytics 'How to do it': Node.js app", "site_analytics", "api", {})
render("38-not-found", "Error page", "fail", 404, "No such site, or not yours.")

# scenarios: every scenarios/*.py defines run(api); they run in file-name order while the sample data is in place
failed = []
def add_site(site):
    """Append a site to the sample sites (restore the file yourself if you change other data)."""
    data = json.load(open(f"{WORK}/sites.json")); data.append(site); wj(f"{WORK}/sites.json", data)
    return site
api = types.SimpleNamespace(render=render, WORK=WORK, OUT=OUT, SRC=SRC, wj=wj, conf=conf, P=P, C=C, now=now, FROZEN=FROZEN,
                            sites=sites, reqs=reqs, req=req, add_site=add_site, pages=pages,
                            modules={n: importlib.import_module(f"portal_{n}") for n in ("core", "home", "site", "new", "request", "analytics")})
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
for path in sorted(glob.glob(os.path.join(os.path.dirname(os.path.abspath(__file__)), "scenarios", "*.py"))):
    try:
        spec = importlib.util.spec_from_file_location("scenario_" + os.path.basename(path)[:-3], path)
        mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
        mod.run(api)
    except Exception:
        failed.append(path); traceback.print_exc()

# empty states
wj(f"{WORK}/sites.json", []); wj(f"{WORK}/backups.json", {"sites": {}, "deleted": []})
for f in os.listdir(f"{WORK}/requests"): os.remove(f"{WORK}/requests/{f}")
render("39-sites-empty", "Sites, first visit (no sites yet)", "home")
render("40-analytics-empty", "Analytics, no site counting yet", "analytics", {}, path="/analytics")

# shared stylesheet, the source, an index
with open(f"{OUT}/styles.css", "w") as fh: fh.write(C.STYLE.strip() + "\n")
shutil.copy(f"{SRC}/guest/webhost-portal.py", f"{OUT}/webhost-portal.py")
links = "".join(f"<li><a href='pages/{f}.html'>{t}</a> <code>{f}.html</code></li>" for f, t in pages)
with open(f"{OUT}/index.html", "w") as fh:
    fh.write(f"<!doctype html><html lang='en'><head><meta charset='utf-8'><title>webhost portal pages</title>"
             f"<style>body{{font:15px/1.5 system-ui;margin:40px;max-width:900px}}li{{margin:4px 0}}code{{color:#666;font-size:12px}}</style></head>"
             f"<body><h1>webhost portal: every page</h1><p>Static renders with sample data, produced by the portal's own code. "
             f"Each page carries its CSS inline, as the portal serves it; <code>styles.css</code> is the same stylesheet on its own.</p>"
             f"<ol>{links}</ol></body></html>")
print(len(pages), "pages")
if failed:
    print("scenarios failed:", ", ".join(failed)); sys.exit(1)
