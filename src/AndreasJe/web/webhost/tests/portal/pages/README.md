# Portal page tools

Developer tools for the webhost portal's pages; not tests.

- `render.py` renders every portal page to static HTML with invented sample data (time frozen, output stable between runs).
- `check.py` loads the rendered pages in headless Chromium with the portal's real CSP header and measures overflow at 390, 1100 and 1440 px.

    python3 tests/portal/pages/render.py /tmp/out
    python3 tests/portal/pages/check.py "$(nix build nixpkgs#chromium --no-link --print-out-paths)/bin/chromium" /tmp/out

`world_map.py --write` regenerates `guest/portal_geo.py` (the home page's map) from Natural Earth's countries; run it with `python3 -I`.

`check.py` needs Chromium and is not part of `tests/unit.sh` (which runs only `tests/portal/test_*.py`).
Each `scenarios/*.py` defines `run(api)` and adds extra sample states to its page area; see `scenarios/README.md`.
