"""README screenshots: a calm dashboard (nothing failed, fresh backups, every release passed), a site page and the new-site form."""
import json, os, shutil, time


def run(api):
    W, wj, now = api.WORK, api.wj, api.now
    backups0 = json.load(open(f"{W}/backups.json"))
    docs0 = json.load(open(f"{W}/inspect/docs.json"))
    map0 = json.load(open(api.C.ANALYTICS_MAP))
    sites0 = json.load(open(f"{W}/sites.json"))
    aside = f"{W}/requests-aside"
    os.makedirs(aside, exist_ok=True)
    for f in os.listdir(f"{W}/requests"):
        if f.endswith(".json") and json.load(open(f"{W}/requests/{f}")).get("status") in ("failed", "rejected"):
            shutil.move(f"{W}/requests/{f}", f"{aside}/{f}")

    stamp = lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))
    fresh = {s["name"]: [{"volid": f"tappaas_backup:backup/ct/63{i}/{stamp(now - 8 * 3600 - d * 86400)}", "time": now - 8 * 3600 - d * 86400, "size": 1 << 30}
                         for d in range(3)] for i, s in enumerate(sites0)}
    wj(f"{W}/backups.json", dict(backups0, sites=fresh))
    wj(f"{W}/inspect/docs.json", json.load(open(f"{W}/inspect/portfolio.json")))
    counting = ["portfolio", "shop", "blog", "docs"]
    wj(api.C.ANALYTICS_MAP, {n: f"00000000-0000-4000-8000-00000000000{i}" for i, n in enumerate(counting, 1)})
    wj(f"{W}/sites.json", [dict(s, analytics=s["name"] in counting) for s in sites0])

    api.render("90-readme-home", "README: sites dashboard", "home")
    api.render("91-readme-home-installer", "README: sites dashboard as installer", "home", admin=True)
    api.render("92-readme-site", "README: site page", "detail", "portfolio")
    api.render("93-readme-new-site", "README: new site", "new", "", {"template": "static", "name": "bakery"})
    api.render("94-readme-security", "README: security, findings open", "admin_security", admin=True, path="/admin/security")
    shot = f"{api.OUT}/pages/94-readme-security.html"
    html = open(shot).read().replace("<details style='font-size:13px'><summary>Show all", "<details open style='font-size:13px'><summary>Show all", 1)
    open(shot, "w").write(html)

    wj(f"{W}/sites.json", sites0)
    wj(api.C.ANALYTICS_MAP, map0)
    wj(f"{W}/inspect/docs.json", docs0)
    wj(f"{W}/backups.json", backups0)
    for f in os.listdir(aside):
        shutil.move(f"{aside}/{f}", f"{W}/requests/{f}")
    os.rmdir(aside)
