"""Request page states beyond the base set: every kind and status the sync writes (page files 50-69)."""
SRC = {"repo": "https://codeberg.org/ann/shop.git", "ref": "main"}


def run(api):
    n = [0]

    def mk(kind, status, message, **kw):
        n[0] += 1
        kw.setdefault("site", "shop")
        kw.setdefault("created", "2026-11-03T09:55:00Z")
        kw.setdefault("updated", "2026-11-03T10:01:00Z")
        return api.req(f"20261103T0955{n[0]:02d}Z-bbbb{n[0]:02d}", kind=kind, status=status, message=message, **kw)

    create = dict(template="lamp", domain="shop.example.org", public=True, source=SRC)
    cases = [
        ("create-new", "Request: create, just saved", mk("create", "new", "", **create)),
        ("create-checking", "Request: create, checking", mk("create", "checking", "Checking the request.", **create)),
        ("create-inspecting", "Request: create, inspecting", mk("create", "inspecting", "Fetching and inspecting the content.", **create)),
        ("create-live-took", "Request: create live, took 6 minutes", mk("create", "live", "Your site is live.", site="portfolio", template="static", domain="portfolio.example.org",
                                                                          public=True, source=SRC, created="2026-11-03T09:50:00Z", updated="2026-11-03T09:56:00Z")),
        ("create-failed-unknown", "Request: create failed, message not understood", mk("create", "failed", "lxc-start: cgroup error", **create)),
        ("create-failed-token", "Request: create failed, token (no retry button)", mk("create", "failed", "lxc-start: cgroup error", token=True, **create)),
        ("create-fetch-failed", "Request: nothing could be fetched", mk("create", "rejected", "No content could be fetched from the source.", site="docs", template="static", domain="docs.example.org", source=SRC)),
        ("create-limit", "Request: site limit reached", mk("create", "rejected", "The limit of 10 sites is reached.", site="extra", template="static", domain="extra.example.org", source={})),
        ("restore-failed", "Request: restore failed", mk("restore", "failed", "pct restore failed", site="portfolio")),
        ("restore-refused", "Request: restore refused", mk("restore", "rejected", "Unknown backup.", site="portfolio")),
        ("delete-running", "Request: deleting", mk("delete", "deleting", "Deleting api.", site="api")),
        ("delete-failed", "Request: delete failed", mk("delete", "failed", "Deleting api failed; an administrator has been told.", site="api")),
        ("token-removed", "Request: token removed", mk("token", "done", "The access token is removed.", site="docs")),
        ("token-refused", "Request: token refused", mk("token", "rejected", "The token is not valid.", site="docs")),
        ("analytics-refused", "Request: analytics refused", mk("analytics", "rejected", "api is not running yet.", site="api", enabled=True)),
        ("dbinit-running", "Request: loading the schema", mk("dbinit", "applying", "Loading the database of shop.", file="db/schema.sql")),
        ("dbinit-not-empty", "Request: database already has tables", mk("dbinit", "done", "The database already has tables, so db/schema.sql was not loaded. Nothing was changed.", file="db/schema.sql")),
        ("dbinit-missing", "Request: schema file missing", mk("dbinit", "failed", "There is no db/schema.sql in the live release. Push or upload it, then set it again.", file="db/schema.sql")),
        ("dbinit-refused", "Request: schema outside the site", mk("dbinit", "rejected", "The file must be inside your site.", file="../x.sql")),
    ]
    for i, (key, title, rid) in enumerate(cases, start=50):
        api.render(f"{i}-request-{key}", title, "request_page", rid)
