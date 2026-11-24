"""Environments: the new-site address choice, the sites list with its environment filter, and the Environments card in Settings."""
import copy, json

ENVS = [
    {"name": "main", "displayName": "Main", "primary": "example.com", "aliases": ["example.net"], "dnsMode": "wildcard", "groups": [], "default": True},
    {"name": "labs", "displayName": "Labs", "primary": "example.org", "aliases": [], "dnsMode": "per-service", "groups": ["webhost"], "default": False},
    {"name": "staff", "displayName": "Staff", "primary": "staff.example.com", "aliases": [], "dnsMode": "per-service", "groups": ["staff"], "default": False},
]


def run(api):
    W, conf = api.WORK, api.conf
    saved = {k: copy.deepcopy(conf.get(k)) for k in ("environments", "default_environment")}
    sites0 = json.load(open(f"{W}/sites.json"))

    def envs(*names):
        conf["environments"] = [e for e in ENVS if e["name"] in names]
        conf["default_environment"] = conf["environments"][0]["name"]

    envs("labs")
    api.render("80-new-site-one-environment", "New site: one environment, one domain (today's form)", "new")
    envs("main", "labs", "staff")
    api.render("81-new-site-two-environments", "New site: two environments the person may use (staff is hidden)", "new", "", {"template": "static", "name": "bakery"})
    api.render("82-new-site-own-domain", "New site: own domain chosen", "new", "", {"template": "static", "name": "bakery", "addr": "own", "domain": "www.my-shop.example", "environment": "labs"})
    api.render("83-new-site-own-domain-error", "New site: own domain refused", "new", [("domain", "Give the domain you own.")], {"template": "static", "name": "bakery", "addr": "own"})
    api.render("84-new-site-installer", "New site: an installer sees every environment", "new", admin=True)
    envs("main")
    api.render("85-new-site-one-environment-aliases", "New site: one environment with an alias domain", "new")

    envs("main", "labs")
    sites = copy.deepcopy(sites0)
    for i, s in enumerate(sites):
        s["environment"] = "labs" if i % 2 else "main"
        s["domain"] = s["name"] + (".example.org" if i % 2 else ".example.com")
    api.wj(f"{W}/sites.json", sites)
    api.render("86-home-environments", "Sites: environment shown, filter above the list", "home")
    api.render("87-home-environment-filter", "Sites: filtered to Labs", "home", {"env": ["labs"]})
    api.render("88-site-environment", "Site page: environment shown", "detail", "shop")
    api.wj(f"{W}/sites.json", sites0)

    conf["environments"] = copy.deepcopy(ENVS)
    conf["environments"][1]["groups"] = ["webhost", "staff"]
    api.render("89-admin-settings-environments", "Administration: settings with the Environments card", "admin_settings", admin=True, path="/admin/settings")
    for k, v in saved.items():
        if v is None:
            conf.pop(k, None)
        else:
            conf[k] = v
