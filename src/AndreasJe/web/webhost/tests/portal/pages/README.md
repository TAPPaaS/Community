# Portal page tools

Developer tools for the webhost portal's pages; not tests.

| Tool | What it does |
|---|---|
| `render.py` | renders every portal page to static HTML with invented sample data (time frozen, output stable between runs) |
| `check.py` | loads the rendered pages in headless Chromium with the portal's real CSP header and measures horizontal overflow at 390, 1100 and 1440 px |
| `screenshots.py` | takes the README's screenshots (`docs/screenshots/`) from the rendered pages; the calm sample states come from `scenarios/readme.py` |
| `world_map.py` | `--write` regenerates `guest/portal_geo.py` (the home page's map) from Natural Earth's countries; run it with `python3 -I` |
| `scenarios/*.py` | extra sample states for one page area each (admin, analytics, environments, home, new, readme, request, site); see `scenarios/README.md` |

    python3 tests/portal/pages/render.py /tmp/out
    python3 tests/portal/pages/check.py "$(nix build nixpkgs#chromium --no-link --print-out-paths)/bin/chromium" /tmp/out
    python3 tests/portal/pages/screenshots.py "$(nix build nixpkgs#chromium --no-link --print-out-paths)/bin/chromium" /tmp/out

`check.py` needs Chromium and is not part of `tests/unit.sh`, which runs only `tests/portal/test_*.py`.
