"""Site page states: real mirror history, restore points with their own times, package info, off/on analytics, other owner."""
import json, os


def run(api):
    W, now = api.WORK, api.now
    iso = lambda t: __import__("time").strftime("%Y-%m-%dT%H:%M:%SZ", __import__("time").gmtime(t))
    # history as webhost-mirror.sh writes it: {rev, checked, verdict, rules}, oldest first
    keep = {}
    for n in ("portfolio", "docs"):
        f = f"{W}/inspect/{n}.history.jsonl"; keep[f] = open(f).read() if os.path.exists(f) else None
    def history(site, rows):
        with open(f"{W}/inspect/{site}.history.jsonl", "w") as fh:
            for rev, checked, verdict, rules in rows:
                fh.write(json.dumps({"rev": rev, "checked": checked, "verdict": verdict, "rules": rules}) + "\n")
    history("portfolio", [("4c32cab3b5a2" + "0" * 28, "2026-11-01T09:15:00Z", "pass", []),
                          ("fd435d7b4157" + "0" * 28, "2026-11-02T17:30:00Z", "block", ["secret"]),
                          ("8890f8fd3bcb" + "0" * 28, "2026-11-03T08:40:00Z", "pass", [])])
    history("docs", [("a91e07c" + "0" * 33, "2026-10-29T14:20:00Z", "pass", []), ("4c32cab" + "0" * 33, "2026-11-01T09:15:00Z", "pass", []),
                     ("fd435d7b4157" + "0" * 28, "2026-11-03T08:41:00Z", "block", ["secret", "server-code-in-static"])])
    # restore points: the label must come from the volid's own time, which differs from the listed time
    pts = {s["name"]: [{"volid": f"tappaas_backup:backup/ct/63{i}/2026-11-0{d}T0{h}:{m}:00Z", "time": now - (d + 1) * 86400, "size": (900 + 40 * d) << 20}
                       for d, (h, m) in zip((3, 2, 1), ((1, "30"), (2, "12"), (1, "47")))] for i, s in enumerate(api.sites)}
    bk = json.load(open(f"{W}/backups.json")); saved = json.dumps(bk)
    bk["sites"] = pts; json.dump(bk, open(f"{W}/backups.json", "w"))
    os.makedirs(f"{W}/uploads/api", exist_ok=True)
    json.dump({"name": "api-1.8.2.tgz", "size": 14892032, "time": now - 20 * 3600}, open(f"{W}/uploads/api/package.json", "w"))
    r = api.render
    r("51-site-git-analytics-on", "Site page: static from git, real history, analytics on", "detail", "portfolio")
    r("52-site-blocked-history", "Site page: blocked newest release, with history", "detail", "docs")
    r("53-site-package", "Site page: uploaded package (name, size, when)", "detail", "api")
    r("54-site-wordpress", "Site page: WordPress", "detail", "blog")
    r("55-site-php-database", "Site page: PHP with database card, analytics not counted", "detail", "shop")
    r("56-site-installer", "Site page as an installer", "detail", "portfolio", admin=True)
    r("57-site-other-owner", "Site page of another owner: not found", "detail", "portfolio", user="bob", groups=["webhost"])
    r("59-site-crawlers-none-came", "Site page: Crawlers card, policy keeps all AI out, no crawler came", "detail", "shop")
    r("5a-site-crawlers-not-collected", "Site page: Crawlers card, not collected yet", "detail", "docs")
    api.add_site({"name": "notes", "owner": "ann", "template": "static", "runtime": "static", "domain": "notes.example.org", "public": True,
                  "source": {"repo": "https://codeberg.org/ann/notes.git", "ref": "main"}, "analytics": False, "state": "live"})
    r("58-site-static-analytics-off", "Site page: static, analytics not counted (setup link)", "detail", "notes")
    # leave the sample data as found
    sites = json.load(open(f"{W}/sites.json")); json.dump([s for s in sites if s["name"] != "notes"], open(f"{W}/sites.json", "w"))
    open(f"{W}/backups.json", "w").write(saved)
    for f, v in keep.items():
        if v is None: os.remove(f)
        else: open(f, "w").write(v)
