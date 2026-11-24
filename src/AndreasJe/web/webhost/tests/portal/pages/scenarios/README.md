# Page scenarios

Each `*.py` here defines `run(api)`. `render.py` calls them in file-name order after the base sample pages, with the sample data in place.

`api` has:

- `render(fname, title, fn, *args, path, admin, user, groups)`, which returns `(code, html)`
- `WORK` (data dir), `OUT`, `SRC`, `FROZEN`, `now`
- `wj(path, obj)`, `conf`, `sites`, `reqs`, `req(...)`, `add_site(site)`
- `P` (the portal module), `C` (`portal_core`), `modules` (`core`, `home`, `site`, `new`, `request`, `analytics`)

Restore any sample data you change. Name page files `5x-...` so they sort apart from the base set.
