"""Sites dashboard states: analytics all / some / none, owner and installer, a site that needs a person, no sites, Umami down."""
import copy, json, urllib.error


def run(api):
    W, C, wj = api.WORK, api.C, api.wj
    sites0 = json.load(open(f"{W}/sites.json"))
    map0 = json.load(open(C.ANALYTICS_MAP))
    backups0 = json.load(open(f"{W}/backups.json"))
    cached0 = C.Umami.cached

    def setup(counting, extra=(), backups=None):
        sites = copy.deepcopy(sites0) + list(extra)
        for s in sites:
            s["analytics"] = s["name"] in counting
        wj(f"{W}/sites.json", sites)
        wj(C.ANALYTICS_MAP, {n: f"{i:08d}-aaaa-4bbb-8ccc-dddddddddddd" for i, n in enumerate(counting, 1)})
        wj(f"{W}/backups.json", backups or backups0)

    def page(name, title, counting, **kw):
        setup(counting, kw.pop("extra", ()), kw.pop("backups", None))
        return api.render(name, title, "home", *kw.pop("args", ()), **kw)

    every = ["portfolio", "shop", "blog", "api", "docs"]
    page("50-home-analytics-all", "Sites dashboard: every site counts (owner)", every)
    page("51-home-analytics-some", "Sites dashboard: one site counts (owner)", ["portfolio"])
    page("50b-home-map-europe", "Sites dashboard: map zoomed to Europe", every, args=({"map": ["europe"]},))
    page("52-home-analytics-two", "Sites dashboard: two of five count (owner)", ["portfolio", "shop"])
    page("53-home-analytics-none", "Sites dashboard: no site counts (owner)", [])
    page("54-home-analytics-all-installer", "Sites dashboard: every site counts (installer, Owner column)", every + ["notes"], admin=True,
         extra=[dict(sites0[0], name="notes", owner="bo", domain="notes.example.org", analytics=True)])
    page("55-home-analytics-some-installer", "Sites dashboard: one site counts (installer)", ["portfolio"], admin=True)
    page("56-home-analytics-none-installer", "Sites dashboard: no site counts (installer)", [], admin=True)
    # another owner's site: the owner must not see it, the installer does
    other = [dict(sites0[0], name="bo-site", owner="bo", domain="bo-site.example.org", analytics=False)]
    page("57-home-other-owner-hidden", "Sites dashboard: bo's site is not shown to ann", ["portfolio"], extra=other)
    # a site needing a person: blocked docs (base), a site without a recent backup, a failed request
    old = copy.deepcopy(backups0)
    old["sites"]["shop"] = [{"volid": "tappaas_backup:backup/ct/631/2026-10-31T01:30:00Z", "time": api.now - 3 * 86400, "size": 1 << 30}]
    old["sites"]["blog"] = []
    page("58-home-needs-a-person", "Sites dashboard: blocked release, no backup, failed request", ["portfolio", "docs"], backups=old)
    # Umami does not answer
    def down(path, ttl=3600):
        raise urllib.error.URLError("refused")
    C.Umami.cached = staticmethod(down)
    page("59-home-umami-down", "Sites dashboard: Umami does not answer", ["portfolio", "shop"])
    C.Umami.cached = cached0
    # first visit
    setup([])
    wj(f"{W}/sites.json", [])
    wj(f"{W}/backups.json", {"sites": {}, "deleted": []})
    api.render("5a-home-no-sites", "Sites, first visit (no sites, nothing deleted)", "home")
    api.render("5b-home-no-sites-installer", "Sites, first visit as installer", "home", admin=True)
    wj(f"{W}/sites.json", sites0)
    wj(C.ANALYTICS_MAP, map0)
    wj(f"{W}/backups.json", backups0)
