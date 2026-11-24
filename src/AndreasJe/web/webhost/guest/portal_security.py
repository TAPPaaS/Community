"""Security: what is known about each site's live release (the nightly scan, guest/webhost-rescan.sh) and its SBOM.
The installers' Security page, the Health card, the site page's Dependencies card, the SBOM download and the home page's rows."""
import os
import re
import time
from portal_core import DATA, INSPECT, LIVE_STATES, ago, attn_row, empty_state, esc, load, page, parse_ts, pill, plural

SCHEDULES = (("6h", "Every 6 hours", "At 05:30, 11:30, 17:30 and 23:30."),
             ("12h", "Every 12 hours", "At 05:30 and 17:30."),
             ("daily", "Daily", "At 05:30. The default."),
             ("weekly", "Weekly", "Mondays at 05:30."))
EVERY_HOURS = {"6h": 6, "12h": 12, "daily": 24, "weekly": 168}
WHEN = {"6h": "every 6 hours", "12h": "every 12 hours", "daily": "every night at 05:30", "weekly": "every Monday at 05:30"}


def schedule(conf):
    every = ((conf or {}).get("security") or {}).get("scan_every")
    return every if every in EVERY_HOURS else "daily"


def stale_after(conf):
    """Seconds after which a live release counts as not scanned: one interval plus 12 hours for a late run."""
    return (EVERY_HOURS[schedule(conf)] + 12) * 3600


REASONS = {"no-dependencies": "No dependencies found: the release has no lockfile and loads no browser library webhost recognises.",
           "static": "Scanned before browser libraries were checked; the next scan covers them.",
           "no-lockfile": "Scanned before browser libraries were checked; the next scan covers them.",
           "no-scanner": "The scanners are not installed yet; the next webhost update installs them.",
           "scan-failed": "The last scan did not finish; the next one tries again."}
RANK = {"critical": 4, "high": 3, "medium": 2, "low": 1}


def _severity(f):
    if f.get("severity") in RANK:
        return f["severity"]
    score = float(f.get("score") or 0)
    return "critical" if score >= 9 else "high" if score >= 7 else "medium" if score >= 4 else "low"


def _n(n, one, many):
    return f"{n} {one if n == 1 else many}"


def _age(x):
    return f" · {int(x['age_hours'])} h old" if x.get("age_hours") is not None and x.get("lock") else ""


def vulns(site):
    return load(os.path.join(INSPECT, f"{site}.vulns.json"), None)


def sbom_path(site):
    return os.path.join(INSPECT, f"{site}.sbom.json")


def scannable(s):
    """A live site whose content comes through the mirror (WordPress keeps its own code)."""
    return s.get("state") in LIVE_STATES and bool(s.get("source"))


def pills(v):
    if not v:
        return pill("waiting", "not scanned yet")
    if not v.get("scanned"):
        return pill("waiting", "not scanned")
    if not v.get("packages") and not v.get("findings"):
        return pill("done", "none found")
    out = ""
    if v.get("critical"):
        out += pill("blocked", f"{v['critical']} critical")
    if v.get("high"):
        out += pill("applying", f"{v['high']} high")
    if v.get("other"):
        out += pill("waiting", f"{v['other']} lower")
    if v.get("accepted"):
        out += pill("waiting", f"{v['accepted']} accepted")
    return out or pill("done", "none known")


ADVISORY_ID = re.compile(r"^(CVE|GHSA|PYSEC|GO|RUSTSEC|OSV)-")
SEV_PILL = {"critical": "blocked", "high": "applying", "medium": "waiting", "low": "waiting"}
FIND_CSS = ("<style>.vgrp{padding:10px 0;border-top:1px solid var(--div)}.vgrp:first-child{border-top:0;padding-top:4px}"
            ".vgrp ul{list-style:none;margin:6px 0 0;padding:0;display:flex;flex-direction:column;gap:6px}"
            ".vgrp ul li,.adm .vgrp ul li{display:flex;flex-direction:row;gap:8px;align-items:baseline;font-size:13px;padding:0;border:0}.vgrp li .pill{flex:none}"
            ".vgrp .ids{font-family:var(--mono,monospace);font-size:12px;color:var(--mute)}.vgrp .where{overflow-wrap:anywhere}</style>")


def _summary(f):
    if f.get("summary"):
        return str(f["summary"])
    detail = str(f.get("detail") or "")
    return detail.split("): ", 1)[1] if "): " in detail else ""


def _findings(v):
    """The findings, one block per library or package version: its advisories, then where it is used."""
    fs = (v or {}).get("findings") or []
    if not fs:
        return ""
    groups = {}
    for f in fs:
        groups.setdefault((f.get("package", "?"), f.get("version", ""), f.get("rule"), f.get("file", "")), []).append(f)
    worst = lambda g: max(RANK[_severity(f)] for f in g)
    blocks = ""
    for (pkg, ver, rule, where), g in sorted(groups.items(), key=lambda kv: (-worst(kv[1]), kv[0][0])):
        kind = "browser library" if rule == "vulnerable-browser-library" else "dependency"
        items = ""
        for f in sorted(g, key=lambda f: (-RANK[_severity(f)], -float(f.get("score") or 0))):
            sev = _severity(f)
            ids = ", ".join(i for i in f.get("ids") or [] if ADVISORY_ID.match(i))
            text = _summary(f) or ("Known vulnerability" if not ids else "")
            score = f" · CVSS {esc(f['score'])}" if f.get("score") else ""
            acc = " · accepted" if f.get("level") == "accepted" else ""
            items += (f"<li>{pill(SEV_PILL[sev], sev)}<span>{esc(text)}{' ' if text and ids else ''}"
                      f"{f'<span class=ids>{esc(ids)}</span>' if ids else ''}{score}{acc}</span></li>")
        blocks += (f"<div class='vgrp'><div><b class='mono'>{esc(pkg)} {esc(ver)}</b> <span class='src'>{kind} · "
                   f"{_n(len(g), 'advisory', 'advisories')}</span></div><ul>{items}</ul>"
                   f"<p class='src where' style='margin-top:6px'>Used in {esc(where)}</p></div>")
    n = len(fs)
    return (f"{FIND_CSS}<details style='font-size:13px'><summary>Show {'the finding' if n == 1 else f'all {n} findings'}</summary>"
            f"<div style='margin-top:6px'>{blocks}</div></details>")


def _sbom_link(name, v):
    if not (v or {}).get("packages") or not os.path.exists(sbom_path(name)):
        return ""
    return f" · <a href='/sites/{esc(name)}/sbom'>SBOM</a> ({_n(int(v['packages']), 'component', 'components')})"


HOW = {"lockfile": "lockfile", "composer-installed": "Composer", "version-in-code": "copied into the code", "dist-info": "Python package",
       "npm-hidden-lockfile": "npm", "retirejs": "browser library", "cdn-address": "from a CDN", "banner": "script banner",
       "external-script": "outside script"}


def _uses(name):
    """What the live release uses, from its SBOM: one line per component with how it was found."""
    comps = (load(sbom_path(name), {}) or {}).get("components") or []
    if not comps:
        return ""
    how = lambda c: next((p.get("value") for p in c.get("properties") or [] if p.get("name") == "webhost:identified-by"), "")
    rows = "".join(f"<li><span class='mono'>{esc(c.get('name', '?'))}</span><span>{esc(c.get('version') or '')}"
                   f"{' · ' if c.get('version') else ''}{esc(HOW.get(how(c), how(c)))}</span></li>"
                   for c in sorted(comps, key=lambda c: (how(c) == "external-script", c.get("name", "").lower())))
    return (f"<details style='font-size:13px'><summary>What the release uses ({len(comps)})</summary>"
            f"<ul class='files' style='margin-top:6px'>{rows}</ul></details>")


def site_card(name, v):
    """The site page's Dependencies card."""
    if not v:
        body = "<p class='small mute'>Not scanned yet. The live release is scanned on a schedule and after each new release.</p>"
    elif not v.get("scanned"):
        body = f"<p class='small'>{esc(REASONS.get(v.get('reason'), 'Not scanned.'))}</p>"
    elif not v.get("packages") and not v.get("findings"):
        body = f"<p class='small'>{esc(REASONS['no-dependencies'])}</p>"
    elif v.get("critical"):
        body = (f"<p>{_n(v['critical'], 'known critical vulnerability', 'known critical vulnerabilities')} in the live release. The site keeps serving it. "
                "Update the dependency and release again: a new release that still has it is blocked at inspection.</p>")
    elif v.get("high") or v.get("other"):
        body = "<p>Known vulnerabilities below the critical level. Worth updating at the next release.</p>"
    else:
        body = "<p>No known vulnerabilities in the live release.</p>"
    when = f"<p class='src'>Checked {ago(v.get('checked'))}{_sbom_link(name, v)}</p>" if v else ""
    return (f"<section class='card' aria-labelledby='deps'><div class='row' style='align-items:center'><h2 id='deps'>Dependencies</h2>"
            f"<span class='acts'>{pills(v) if v and v.get('scanned') else ''}</span></div>{body}{when}{_findings(v)}{_uses(name)}</section>")


def baseline(site):
    """The platform checklist of a site, as the sync last read it from the container: {checked, checks: [{id, title, ok, detail}]}."""
    return ((load(os.path.join(DATA, "baseline.json"), {}) or {}).get("sites") or {}).get(site)


def baseline_card(name, b):
    """The site page's Platform settings card."""
    if not b:
        return ""
    checks = b.get("checks") or []
    off = [c for c in checks if not c.get("ok")]
    head = pill("done", "all in place") if not off else pill("applying", f"{len(off)} not in place")
    rows = "".join(f"<li><span>{'&#10003;' if c.get('ok') else '&#9888;'} {esc(c.get('title', ''))}</span>"
                   f"<span>{esc(c.get('detail') or '')}</span></li>" for c in sorted(checks, key=lambda c: bool(c.get("ok"))))
    note = ("<p class='small'>The next update of the site puts these back; if one stays off, ask an installer.</p>" if off else "")
    return (f"<section class='card' aria-labelledby='base'><div class='row' style='align-items:center'><h2 id='base'>Platform settings</h2>{head}</div>"
            "<p class='src'>What webhost sets up for this kind of site, read back from the running container.</p>"
            f"{note}<details style='font-size:13px'{' open' if off else ''}><summary>Show the {len(checks)} checks</summary>"
            f"<ul class='files' style='margin-top:6px'>{rows}</ul></details><p class='src'>Checked {ago(b.get('checked'))}</p></section>")


def needs(sites):
    """[(site, kind, html row)] for live releases with a known critical vulnerability."""
    out = []
    for s in sites:
        v = vulns(s["name"]) if scannable(s) else None
        if v and v.get("critical"):
            ids = sorted({i for f in v.get("findings") or [] if f.get("level") == "block" for i in f.get("ids") or []})
            text = (f"A known critical vulnerability was found in the live release ({esc(', '.join(ids[:3]))}{'…' if len(ids) > 3 else ''}). "
                    "The site keeps serving.")
            out.append((s["name"], "vulnerable", attn_row("blocked", s["name"], text, f"Found {ago(v.get('checked'))}",
                                                          f'<a class="btn" href="/sites/{esc(s["name"])}">See what to update</a>', label="vulnerable")))
    return out


def sbom(h, who, name):
    """GET /sites/<name>/sbom: the live release's CycloneDX SBOM, for its owner and installers."""
    if not h.site(who, name):
        return h.fail(404, "No such site, or not yours.")
    try:
        with open(sbom_path(name), "rb") as fh:
            data = fh.read()
    except OSError:
        return h.fail(404, "This site has no SBOM: its release has no dependencies that are known.", who=who, home=f"/sites/{name}")
    rev = str((vulns(name) or {}).get("rev") or "")[:12]
    h.send(200, data, "application/vnd.cyclonedx+json", headers={"Content-Disposition": f'attachment; filename="{name}{"-" + rev if rev else ""}.cdx.json"'})


def _sites(h):
    return [s for s in load(os.path.join(DATA, "sites.json"), []) if scannable(s)]


def health_card(h, now):
    """The Health page's Vulnerabilities card."""
    from portal_admin import _card, _kv
    sites = _sites(h)
    if not sites:
        return _card("Vulnerabilities", True, "<p class='small mute'>No live site gets its content through webhost yet.</p>")
    vs = {s["name"]: vulns(s["name"]) for s in sites}
    done = [v for v in vs.values() if v]
    if not done:
        return _card("Vulnerabilities", True, f"<p class='small mute'>The first scan has not run yet. It runs {WHEN[schedule(h.server.conf)]} and after each new release.</p>",
                     label="not scanned yet")
    limit = stale_after(h.server.conf)
    stale = [n for n, v in vs.items() if not v or now - (parse_ts(v.get("checked")) or 0) > limit]
    crit = [n for n, v in vs.items() if v and v.get("critical")]
    last = max(parse_ts(v.get("checked")) or 0 for v in done)
    why = []
    if crit:
        why.append(f"{plural(len(crit), 'live site')} with a known critical vulnerability: {', '.join(esc(n) for n in crit)}.")
    if stale:
        why.append(f"{plural(len(stale), 'site')} not scanned in the last {limit // 3600} hours: {', '.join(esc(n) for n in stale)}.")
    rows = _kv([("Live releases checked", f"{len(done)} of {len(sites)}"), ("With dependencies scanned", esc(sum(1 for v in done if v.get("scanned")))),
                ("Known critical", esc(sum(int(v.get("critical") or 0) for v in done))), ("High", esc(sum(int(v.get("high") or 0) for v in done))),
                ("Last scan", ago(last)), ("Schedule", esc(WHEN[schedule(h.server.conf)]))])
    note = "".join(f"<p class='small'>{w}</p>" for w in why) + "<p class='small'><a href='/admin/security'>See Security</a></p>"
    return _card("Vulnerabilities", not why, rows, note)


def security(h, who):
    """GET /admin/security, installers only."""
    from portal_admin import CSS, _allowed
    if not _allowed(h, who):
        return
    now = time.time()
    sites = _sites(h)
    owners = len({s.get("owner") for s in sites}) > 1
    head = ('<div><h1><b>Security.</b> What is known about what your sites run.</h1>'
            f'<p class="sub">Read-only. Every new release is inspected before it goes live, and every live release is scanned again {WHEN[schedule(h.server.conf)]} '
            'against current vulnerability data: OSV for lockfile dependencies, RetireJS for browser libraries.</p></div>')
    rows, crit, lower, lower_n = "", 0, 0, 0
    for s in sorted(sites, key=lambda s: (-int((vulns(s["name"]) or {}).get("critical") or 0), s["name"])):
        name, v = s["name"], vulns(s["name"])
        crit += bool(v and v.get("critical"))
        n = int((v or {}).get("high") or 0) + int((v or {}).get("other") or 0)
        lower += bool(n)
        lower_n += n
        who_line = f" · {esc(s['owner'])}" if owners and s.get("owner") else ""
        if v and v.get("scanned") and not v.get("packages") and not v.get("findings"):
            line = f"{esc(REASONS['no-dependencies'])} Checked {ago(v.get('checked'))}."
        elif v and v.get("scanned"):
            line = f"revision <span class='mono'>{esc(str(v.get('rev') or '')[:12])}</span> · checked {ago(v.get('checked'))}{_sbom_link(name, v)}"
        elif v:
            line = esc(REASONS.get(v.get("reason"), "Not scanned.")) + _sbom_link(name, v)
        else:
            line = "Not scanned yet."
        b = baseline(name)
        off = [c for c in (b or {}).get("checks") or [] if not c.get("ok")]
        settings = (pill("applying", f"{len(off)} setting{'s' if len(off) != 1 else ''} off") if off else "")
        line += (f" · platform settings: {'all ' + str(len(b.get('checks') or [])) + ' in place' if not off else ', '.join(esc(c.get('title', '')) for c in off) + ' not in place'}"
                 if b else "")
        rows += (f"<li><div class='hdr'><a class='mono' href='/sites/{esc(name)}'>{esc(name)}</a><span class='acts'>{settings}{pills(v)}</span></div>"
                 f"<p class='src'>{esc(s.get('template') or '')}{who_line} · {line}</p>{_findings(v)}{_uses(name)}</li>")
    if not sites:
        body_list = empty_state("No live releases", "Sites whose content comes from git or an upload show up here once they are live.")
    else:
        body_list = f"<ul class='plain'>{rows}</ul>"
    if crit:
        call = (f'<div class="call note"><h2>{plural(crit, "site")} run{"s" if crit == 1 else ""} a release with a known critical vulnerability.</h2>'
                '<p>The sites keep serving. Their owners update the dependency and release again, or accept the advisory in the site&rsquo;s declaration.</p></div>')
    elif lower:
        call = (f'<div class="call calm"><h2>Nothing critical. {plural(lower, "site")} ha{"s" if lower == 1 else "ve"} '
                f'{_n(lower_n, "lower finding", "lower findings")}.</h2>'
                '<p>Worth updating at the next release; nothing needs doing now.</p></div>')
    else:
        call = '<div class="call calm"><h2>No known vulnerabilities in any live release.</h2></div>'
    hl = load(os.path.join(DATA, "health.json"), {}) or {}
    locks = "".join(f"<dt class='mono'>{esc(x.get('runtime'))}</dt><dd>{esc(x.get('lock') or 'no lock')}"
                    f"{_age(x)}</dd>" for x in hl.get("snapshots") or [])
    covered = ("<section class='card' aria-labelledby='cov'><h2 id='cov'>What is covered</h2><ul class='plain'>"
               "<li><b>Dependencies of each release</b><span class='src'>From its lockfiles (composer.lock, package-lock.json, yarn.lock, requirements.txt, poetry.lock…), "
               "for sites that run code on the server. "
               f"Scanned when a release comes in and {WHEN[schedule(h.server.conf)]} (Settings).</span></li>"
               "<li><b>Browser libraries</b><span class='src'>jQuery, Bootstrap, Angular and many more, in every site, static ones included: found in the release&rsquo;s "
               ".js files by their version signatures, and in the scripts its pages load from a CDN by their address.</span></li>"
               "<li><b>New releases</b><span class='src'>A dependency with CVSS 9 or higher blocks the release at inspection; the site keeps its last good one. "
               "A vulnerable browser library only warns: the owner decides.</span></li>"
               "<li><b>Live releases</b><span class='src'>A critical vulnerability published later does not stop the site. It shows here, on the site&rsquo;s page and under Needs a person, and raises an alert.</span></li>"
               "<li><b>Operating system and runtimes</b><span class='src'>Debian packages, security updates included, come from a daily snapshot that is tried on a canary before any site gets it."
               + (f"</span><dl class='kv' style='margin-top:6px'>{locks}</dl></li>" if locks else "</span></li>")
               + "<li><b>SBOM</b><span class='src'>CycloneDX 1.5, one per live release, listing its dependencies and browser libraries. It does not list the container&rsquo;s operating system packages.</span></li>"
               "<li><b>Platform settings</b><span class='src'>What webhost sets up for each template, read back from every running site every 6 hours: "
               "no SSH, only port 80 open, outbound traffic filtered, security headers, capped logs; for PHP hidden errors and secure session cookies; "
               "databases on loopback with users limited to their own database; apps not running as root.</span></li>"
               "<li><b>Not covered</b><span class='src'>WordPress, which updates its own code, plugins and themes; libraries bundled into a site&rsquo;s own scripts without a version signature; "
               "scripts added by a page at run time.</span></li></ul></section>")
    body = (CSS + f'<div class="adm" style="display:contents">{head}{call}<div class="cols"><section class="card wide" aria-labelledby="live"><h2 id="live">Live releases</h2>{body_list}</section>'
            f'<aside class="aside">{covered}</aside></div></div>')
    h.send(200, page("Security", who["user"], body, nav="security", crumbs=[("Administration", "/admin/settings"), ("Security", None)], admin=True))
