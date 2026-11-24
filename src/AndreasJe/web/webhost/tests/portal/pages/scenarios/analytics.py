"""Site analytics and setup states: Node app waiting, PHP site waiting, Umami down, no downloads or events."""
import copy, json


def run(api):
    C, W = api.C, api.WORK
    sites_path, original_sites, original_map = f"{W}/sites.json", json.load(open(f"{W}/sites.json")), dict(json.load(open(C.ANALYTICS_MAP)))
    fake = C.Umami.cached
    try:
        on = copy.deepcopy(original_sites)
        for s in on:
            if s["name"] in ("api", "shop"):
                s["analytics"] = True
        api.wj(sites_path, on)
        api.wj(C.ANALYTICS_MAP, {**original_map, "api": "00000000-0000-4000-8000-000000000003", "shop": "00000000-0000-4000-8000-000000000004"})
        api.render("60-analytics-waiting-node", "Analytics setup: Node.js app, on, no visits yet (three steps)", "site_analytics", "api", {})
        api.render("61-analytics-waiting-php", "Analytics setup: PHP site, on, no visits yet", "site_analytics", "shop", {})
        api.wj(sites_path, original_sites)
        api.wj(C.ANALYTICS_MAP, original_map)

        def down(path, ttl=3600):
            raise OSError("umami down")
        C.Umami.cached = staticmethod(down)
        api.render("62-analytics-umami-down", "Site analytics: Umami does not answer", "site_analytics", "portfolio", {"period": ["30d"]})

        def quiet(path, ttl=3600):
            if "type=event" in path:
                return (api.now, [])
            if "/event-data/values" in path:
                return (api.now, [])
            return fake(path, ttl)
        C.Umami.cached = staticmethod(quiet)
        api.render("63-analytics-no-downloads", "Site analytics: no downloads or events tagged yet", "site_analytics", "portfolio", {"period": ["7d"]})
    finally:
        C.Umami.cached = fake
        api.wj(sites_path, original_sites)
        api.wj(C.ANALYTICS_MAP, original_map)
