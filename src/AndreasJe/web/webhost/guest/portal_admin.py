"""Administration pages for installers: Settings (a request, never a direct write) and Health (read-only); Security is in portal_security. Handler bodies; the Portal class delegates here."""
import os
import re
import time
import portal_security
from portal_core import DATA, esc, ago, empty_state, load, page, parse_ts, pill, plural, stamp
from portal_site import POLICIES

LIMITS = {"siteLimit": (1, 100), "maxUploadMb": (10, 2000), "snapshotRefresh": (1, 720), "deletedSiteBackups": (1, 365), "analyticsMonths": (1, 60), "siteLogDays": (1, 30)}
PERIOD_RE = re.compile(r"[0-9]{1,4}[dwmy]")
GROUP_RE = re.compile(r"[A-Za-z0-9_.-]{1,64}")
PERIOD_DAYS = {"d": 1, "w": 7, "m": 30, "y": 365}
FIELDS = (("siteLimit", "site_limit", "Sites per owner"), ("maxUploadMb", "max_upload_mb", "Largest upload"),
          ("snapshotRefresh", "snapshot_refresh", "Package snapshot refresh"))
DEFAULTS = {"site_limit": 10, "max_upload_mb": 100, "snapshot_refresh": 20, "archive_unlisted": False, "defaults": {"analytics": False, "crawlers": "allow"},
            "retention": {"siteBackups": "", "deletedSiteBackups": 30, "analyticsMonths": 0, "siteLogDays": 7, "prune": True},
            "security": {"scan_every": "daily"}}
STALE_BACKUP = 48 * 3600  # as the sites list
STALE_RANGES = 7 * 86400
STALE_CHECK = 600

CSS = """<style>
.adm .hdr h2{margin:0}.adm label.f input[type=number]{max-width:180px}.adm .opts{margin-top:2px}
.adm .opts label b{font-weight:600}.adm .opts label span.src{display:block}
.adm ul.plain li{display:flex;flex-direction:column;gap:2px;padding-top:10px;border-top:1px solid var(--div)}.adm ul.plain li:first-child{padding-top:0;border:0}
.adm .hdr{align-items:center;flex-wrap:nowrap;gap:8px}.adm .hdr h2{min-width:0}
.adm .envs{display:flex;flex-direction:column;gap:14px}.adm .env{display:flex;flex-direction:column;gap:6px;padding:14px;border-radius:12px;background:var(--soft);min-width:0}.adm .env .src{overflow-wrap:anywhere}
</style>"""


def _allowed(h, who):
    if who.get("admin"):
        return True
    h.fail(403, "Only an installer can open the administration pages.", who=who)
    return False


def current(conf):
    d = dict(DEFAULTS)
    d.update({k: conf[k] for k in ("site_limit", "max_upload_mb", "snapshot_refresh", "archive_unlisted") if k in conf})
    d["defaults"] = {**DEFAULTS["defaults"], **(conf.get("defaults") or {})}
    d["retention"] = {**DEFAULTS["retention"], **(conf.get("retention") or {})}
    d["security"] = {**DEFAULTS["security"], **(conf.get("security") or {})}
    d["environments"] = conf.get("environments") or []
    return d


def period_ok(v):
    """A backup period such as 5w, 3m or 1y, from one week to ten years."""
    return bool(PERIOD_RE.fullmatch(v)) and 7 <= int(v[:-1]) * PERIOD_DAYS[v[-1]] <= 3650


def parse_form(fields, cur):
    """(settings to request, {field: error}); only values that differ from the current ones are requested."""
    errors, want = {}, {}
    for key, conf_key, label in FIELDS:
        lo, hi = LIMITS[key]
        raw = fields.get(conf_key, "")
        if not raw.isdigit() or not lo <= int(raw) <= hi:
            errors[conf_key] = f"{label} is a whole number from {lo} to {hi}."
        elif int(raw) != int(cur[conf_key]):
            want[key] = int(raw)
    analytics = fields.get("analytics")
    if analytics not in ("on", "off"):
        errors["analytics"] = "Choose on or off."
    elif (analytics == "on") != bool(cur["defaults"]["analytics"]):
        want["analytics"] = analytics == "on"
    crawlers = fields.get("crawlers")
    if crawlers not in {p[0] for p in POLICIES}:
        errors["crawlers"] = "Choose one of the crawler policies."
    elif crawlers != cur["defaults"]["crawlers"]:
        want["crawlers"] = crawlers
    ret = cur["retention"]
    sb = fields.get("site_backups", "").lower()
    if sb and not period_ok(sb):
        errors["site_backups"] = "Backups are kept for a period such as 5w, 3m or 1y, from 1w to 10y."
    elif sb != ret["siteBackups"]:
        want["siteBackups"] = sb
    for key, fid, label in (("deletedSiteBackups", "deleted_days", "Deleted sites stay restorable for"), ("siteLogDays", "site_log_days", "Site logs kept locally")):
        lo, hi = LIMITS[key]
        raw = fields.get(fid, "")
        if not raw.isdigit() or not lo <= int(raw) <= hi:
            errors[fid] = f"{label} is a whole number from {lo} to {hi}."
        elif int(raw) != int(ret[key]):
            want[key] = int(raw)
    if fields.get("analytics_mode") == "limit":
        lo, hi = LIMITS["analyticsMonths"]
        raw = fields.get("analytics_months", "")
        months = int(raw) if raw.isdigit() and lo <= int(raw) <= hi else None
        if months is None:
            errors["analytics_months"] = f"Analytics older than this are deleted: a whole number of months from {lo} to {hi}."
    elif fields.get("analytics_mode") == "forever":
        months = 0
    else:
        months, errors["analytics_mode"] = None, "Choose keep forever or a limit."
    if months is not None and months != int(ret["analyticsMonths"]):
        want["analyticsMonths"] = months
    envs = {}
    for e in cur["environments"]:
        raw = fields.get(f"env_groups_{e['name']}")
        if raw is None:
            continue
        groups = sorted({g for g in re.split(r"[,\s]+", raw.strip()) if g})
        if len(groups) > 50 or not all(GROUP_RE.fullmatch(g) for g in groups):
            errors[f"env_groups_{e['name']}"] = "Groups are names of letters, digits, dots, hyphens and underscores, separated by commas."
        elif groups != sorted(e.get("groups") or []):
            envs[e["name"]] = groups
    if envs:
        want["environments"] = envs
    scan = fields.get("scan_every")
    if scan not in {s[0] for s in portal_security.SCHEDULES}:
        errors["scan_every"] = "Choose how often live releases are scanned."
    elif scan != cur["security"]["scan_every"]:
        want["scanEvery"] = scan
    archive = bool(fields.get("archive_unlisted"))
    if archive != bool(cur["archive_unlisted"]):
        want["archiveUnlisted"] = archive
    backup_prune = bool(fields.get("backup_prune"))
    if backup_prune != bool(ret["prune"]):
        want["backupPrune"] = backup_prune
    return want, errors


def _num(fid, label, help_text, value, lo, hi, err):
    bad = ' aria-invalid="true"' if err else ""
    note = f'<small id="{fid}-msg" class="err">{esc(err)}</small>' if err else f'<small id="{fid}-msg">{help_text}</small>'
    return (f'<label class="f" for="{fid}">{esc(label)}<input id="{fid}" type="number" name="{fid}" value="{esc(value)}" min="{lo}" max="{hi}" step="1" '
            f'required inputmode="numeric" aria-describedby="{fid}-msg"{bad}>{note}</label>')


def _radios(name, rows, chosen):
    return "".join(f'<label><input type="radio" name="{name}" value="{esc(v)}"{" checked" if v == chosen else ""}>'
                   f'<span><b>{esc(t)}</b><span class="src">{esc(d)}</span></span></label>' for v, t, d in rows)


def _readonly(conf):
    rng = conf.get("vmid_range") or {}
    tpl = conf.get("template_sources") or []
    srcs = ("<ul class='files'>" + "".join(f"<li>{esc(t.get('name'))}<span>{esc(str(t.get('commit', ''))[:12])}</span></li>" for t in tpl) + "</ul>") if tpl else "<span class='mute'>None</span>"
    join = lambda xs: ", ".join(f"<span class='mono'>{esc(x)}</span>" for x in xs) or "<span class='mute'>None</span>"
    return ("<section class='card' aria-labelledby='ro'><div><h2 id='ro'>Set elsewhere</h2>"
            "<p class='src' style='margin-top:2px'>These are not changed here. Groups come with the release; the others live in the manager&rsquo;s declaration, "
            "<span class='mono'>webhost-manager.json</span>, on the mothership.</p></div>"
            f"<dl class='kv'><dt>Portal groups</dt><dd>{join(conf.get('groups') or [])}</dd><dt>Administrator groups</dt><dd>{join(conf.get('admin_groups') or [])}</dd>"
            f"<dt>Site VMIDs</dt><dd>{esc(rng.get('min', '?'))} to {esc(rng.get('max', '?'))}</dd><dt>Runtimes</dt><dd>{join(conf.get('runtimes') or [])}</dd>"
            f"<dt>Template sources</dt><dd>{srcs}</dd></dl></section>")


def _environments(conf, v, at):
    """The Environments card: each environment's domains (read-only) and who may create sites in it."""
    cards = ""
    for e in conf.get("environments") or []:
        fid = f"env_groups_{e['name']}"
        doms = ", ".join(f"<span class='mono'>{esc(d)}</span>" for d in [e.get("primary")] + list(e.get("aliases") or []) if d)
        bad = ' aria-invalid="true"' if at.get(fid) else ""
        note = (f"<small id='{fid}-msg' class='err'>{esc(at[fid])}</small>" if at.get(fid)
                else f"<small id='{fid}-msg'>Group names separated by commas. Empty: everyone with portal access. Installers always may.</small>")
        cards += (f"<div class='env'><div class='hdr'><b>{esc(e.get('displayName') or e['name'])}</b>{pill('done', 'default') if e.get('default') else ''}</div>"
                  f"<p class='src'>{doms}</p><label class='f' for='{fid}'>Who may create sites here"
                  f"<input id='{fid}' type='text' name='{fid}' value='{esc(v.get(fid, ', '.join(e.get('groups') or [])))}' placeholder='everyone' autocomplete='off' "
                  f"maxlength='1000' aria-describedby='{fid}-msg'{bad}>{note}</label></div>")
    if not cards:
        return ""
    return ("<section class='card' aria-labelledby='envs'><div><h2 id='envs'>Environments</h2>"
            "<p class='src' style='margin-top:2px'>A new site is created in one environment, which decides its domains, certificates, backup retention and data residency. "
            "The environments themselves are managed by the platform (site-manager), not here. Changing who may create sites does not touch existing sites.</p></div>"
            f"<div class='envs'>{cards}</div></section>")


def settings(h, who, error=None, values=None):
    """error: {field: message} from settings_save; values: what the person typed."""
    if not _allowed(h, who):
        return
    cur = current(h.server.conf)
    v = {"site_limit": cur["site_limit"], "max_upload_mb": cur["max_upload_mb"], "snapshot_refresh": cur["snapshot_refresh"], "scan_every": cur["security"]["scan_every"],
         "analytics": "on" if cur["defaults"]["analytics"] else "off", "crawlers": cur["defaults"]["crawlers"], "archive_unlisted": cur["archive_unlisted"]}
    v.update(values or {})
    at = error or {}
    if at.get("_"):
        top = f'<section class="errsum" role="alert"><h2>{esc(at["_"])}</h2></section>'
    elif at:
        items = "".join(f'<li><a href="#{esc(k)}">{esc(m)}</a></li>' for k, m in at.items())
        top = (f'<section class="errsum" role="alert" aria-labelledby="errh"><h2 id="errh">That did not work. {plural(len(at), "thing")} to fix.</h2><ul>{items}</ul></section>')
    else:
        top = ""
    limits = ("<section class='card' aria-labelledby='lim'><h2 id='lim'>Limits</h2><div class='fields'>"
              + _num("site_limit", "Sites per owner", "How many sites one person may create; installers have no limit. Sites that exist stay as they are, and nothing is interrupted.",
                     v["site_limit"], *LIMITS["siteLimit"], at.get("site_limit"))
              + _num("max_upload_mb", "Largest upload, MB", "The biggest package someone may upload. The next upload follows it; nothing is interrupted. Inspection still refuses single files over 100 MB.",
                     v["max_upload_mb"], *LIMITS["maxUploadMb"], at.get("max_upload_mb")) + "</div></section>")
    snaps = ("<section class='card' aria-labelledby='snap'><h2 id='snap'>Package snapshots</h2><div class='fields'>"
             + _num("snapshot_refresh", "Refresh after, hours", "How old a runtime&rsquo;s package snapshot may get before a new one is tried on its canary. Taken up at the next update; running sites are not touched.",
                    v["snapshot_refresh"], *LIMITS["snapshotRefresh"], at.get("snapshot_refresh")) + "</div></section>")
    defaults = ("<section class='card' aria-labelledby='def'><div><h2 id='def'>Defaults</h2>"
                "<p class='src' style='margin-top:2px'>For every site that does not set its own, new and existing alike. A site that chose for itself keeps its choice. "
                "Web servers reload gracefully and no visitor is interrupted.</p></div>"
                f"<fieldset id='analytics' style='border:0;padding:0;margin:0'><legend><b>Visitor analytics</b></legend><div class='opts'>"
                + _radios("analytics", (("on", "On", "Count visitors without cookies."), ("off", "Off", "Count nothing until a site turns it on.")), v["analytics"])
                + "</div></fieldset>"
                "<fieldset id='crawlers' style='border:0;padding:0;margin:0'><legend><b>Crawler policy</b></legend><div class='opts'>" + _radios("crawlers", POLICIES, v["crawlers"]) + "</div></fieldset></section>")
    ret = cur["retention"]
    months = int(v.get("analytics_months") or 13) if v.get("analytics_mode") == "limit" else (int(ret["analyticsMonths"]) or 13)
    mode = v.get("analytics_mode") or ("limit" if int(ret["analyticsMonths"]) else "forever")
    keep = (f"<fieldset id='analytics_mode' style='border:0;padding:0;margin:0'><legend><b>Keep visitor analytics</b></legend><div class='opts'>"
            f"<label><input type='radio' name='analytics_mode' value='forever'{' checked' if mode == 'forever' else ''}><span><b>Keep forever</b>"
            "<span class='src'>Nothing is deleted. Umami stores no IP addresses or cookies, so visits are anonymous; set a limit only if a site sends personal data in its own events.</span></span></label>"
            f"<label><input type='radio' name='analytics_mode' value='limit'{' checked' if mode == 'limit' else ''}><span><b>Delete visits older than a limit</b>"
            "<span class='src'>A daily job removes older visits for good; the numbers for those days disappear from the portal.</span></span></label></div></fieldset>")
    retention = ("<section class='card' aria-labelledby='ret'><div><h2 id='ret'>Retention</h2>"
                 "<p class='src' style='margin-top:2px'>How long things are kept. Changing a value interrupts nothing.</p></div>"
                 "<label class='f' for='site_backups'>Keep nightly backups for"
                 f"<input id='site_backups' type='text' name='site_backups' value='{esc(v.get('site_backups', ret['siteBackups']))}' placeholder='site default' pattern='[0-9]{{1,4}}[dwmyDWMY]' "
                 f"maxlength='5' autocomplete='off' aria-describedby='site_backups-msg'{' aria-invalid=\"true\"' if at.get('site_backups') else ''}>"
                 + (f"<small id='site_backups-msg' class='err'>{esc(at['site_backups'])}</small>" if at.get("site_backups") else
                    "<small id='site_backups-msg'>A period such as 5w, 3m or 1y (1 week to 10 years), put on every site. Leave it empty to leave each site as it is. "
                    "Older backups are deleted once \u201cDelete backups when they pass their retention\u201d below is on; the newest backup of a site always stays.</small>") + "</label>"
                 "<div class='fields'>"
                 + _num("deleted_days", "Deleted sites stay restorable for, days", "How long the portal offers a deleted site for restore. After this its backups are deleted, while deleting backups past their retention is on.",
                        v.get("deleted_days", ret["deletedSiteBackups"]), *LIMITS["deletedSiteBackups"], at.get("deleted_days"))
                 + _num("site_log_days", "Site logs kept locally, days", "All logs are also kept centrally. The next update of a site applies it.",
                        v.get("site_log_days", ret["siteLogDays"]), *LIMITS["siteLogDays"], at.get("site_log_days")) + "</div>"
                 + keep
                 + _num("analytics_months", "Months to keep when there is a limit", "Used only with a limit.", months, *LIMITS["analyticsMonths"], at.get("analytics_months"))
                 + "<label class='tick'><input type='checkbox' name='backup_prune' value='1'" + (" checked" if v.get("backup_prune", ret["prune"]) else "") + "><span><b>Delete backups when they pass their retention</b>"
                 "<span class='src' style='display:block'>A nightly job at 04:15 deletes the backups of webhost sites that are older than the period above, except the newest one of each site, "
                 "and the backups of deleted sites after their restore window. Off: the job only looks and reports.</span></span></label>"
                 "<div class='panel'><div class='acts'>" + pill("applying", "careful") + "<span class='small'>Deleted backups cannot be restored.</span></div></div>"
                 + "</section>")
    security = ("<section class='card' aria-labelledby='sec'><div><h2 id='sec'>Vulnerability scan</h2>"
                "<p class='src' style='margin-top:2px'>Every new release is scanned when it comes in. On top of that, every live release is scanned again on this schedule "
                "against the latest vulnerability data, and its SBOM is rewritten. Applied to the webhost container at once.</p></div>"
                "<fieldset id='scan_every' style='border:0;padding:0;margin:0'><legend><b>Scan live releases</b></legend><div class='opts'>"
                + _radios("scan_every", portal_security.SCHEDULES, v["scan_every"]) + "</div></fieldset></section>")
    prune = ("<section class='card attn' aria-labelledby='pr'><h2 id='pr'>Sites that are no longer listed</h2>"
             f"<label class='tick'><input type='checkbox' name='archive_unlisted' value='1'{' checked' if v['archive_unlisted'] else ''}><span><b>Archive sites that are no longer listed</b>"
             "<span class='src' style='display:block'>A deployed site that is missing from the declaration is archived at the next reconcile. Backups are kept.</span></span></label>"
             "<div class='panel'><div class='acts'>" + pill("applying", "careful") + "<span class='small'>Leave this off unless you edit the declaration by hand and want the list to be the whole truth.</span></div></div></section>")
    body = (CSS + '<div class="adm" style="display:contents"><div><h1><b>Settings.</b> What the portal and the platform follow.</h1>'
            '<p class="sub">Saving makes a request, like any other change. It is checked and applied within a minute, and you can follow it on the next page.</p></div>' + top
            + f'<div class="cols"><form class="wide" method="post" action="/admin/settings"><input type="hidden" name="csrf" value="{esc(who["csrf"])}">'
            + limits + _environments(h.server.conf, v, at) + snaps + security + defaults + retention + prune
            + '<div class="actions"><button class="btn" type="submit">Save settings</button></div></form>'
            + f'<aside class="aside">{_readonly(h.server.conf)}</aside></div></div>')
    h.send(400 if at else 200, page("Settings", who["user"], body, nav="settings", crumbs=[("Administration", "/admin/settings"), ("Settings", None)], admin=True))


def settings_save(h, who, fields):
    if not _allowed(h, who):
        return
    want, errors = parse_form(fields, current(h.server.conf))
    if errors:
        return h.admin_settings(who, errors, dict(fields, archive_unlisted=bool(fields.get("archive_unlisted")), backup_prune=bool(fields.get("backup_prune"))))
    if not want:
        return h.admin_settings(who, {"_": "Nothing is different from what is set now."}, dict(fields, archive_unlisted=bool(fields.get("archive_unlisted")), backup_prune=bool(fields.get("backup_prune"))))
    rid = h.write_request({"kind": "webhost-settings", "user": who["user"], "groups": who["groups"], "settings": want})
    h.redirect(f"/requests/{rid}")


# ── health ───────────────────────────────────────────────────────────

def _size(kb):
    kb = float(kb or 0)
    for unit in ("KB", "MB", "GB", "TB"):
        if kb < 1024 or unit == "TB":
            return f"{kb:.0f} {unit}" if unit == "KB" else f"{kb:.1f} {unit}"
        kb /= 1024


def _card(title, ok, rows="", note="", checked=None, label=None):
    pl = (pill("waiting", label) if label else pill("done", "ok")) if ok else pill("applying", "needs attention")
    cls = "card" if ok else "card attn"
    when = f'<p class="src">Checked {ago(checked)}</p>' if checked is not None else ""
    return f'<section class="{cls}"><div class="hdr"><h2>{esc(title)}</h2>{pl}</div>{when}{note}{rows}</section>'


def _kv(pairs):
    return "<dl class='kv'>" + "".join(f"<dt>{esc(k)}</dt><dd>{v}</dd>" for k, v in pairs) + "</dl>"


def _snapshots(hl, conf):
    rows, bad = "", 0
    refresh = int(hl.get("refresh_hours") or conf.get("snapshot_refresh") or 20)
    limit = max(48, 2 * refresh)
    for s in hl.get("snapshots") or []:
        rt, lock, problems = s.get("runtime", "?"), s.get("lock") or "", []
        halt = s.get("halted")
        can = s.get("canary") or {}
        if not lock:
            problems.append("No snapshot has been promoted yet.")
        elif (s.get("age_hours") or 0) >= limit:
            problems.append(f"The lock is {int(s['age_hours'])} hours old; a new one is due after {refresh}.")
        if halt:
            problems.append(f"The rollout of {esc(halt.get('snapshot'))} is halted: site <span class='mono'>{esc(halt.get('site'))}</span> did not take it. No further sites follow until a newer snapshot is promoted.")
        if can.get("state") == "failed":
            problems.append(f"Candidate {esc(can.get('snapshot'))} failed on the canary, {ago(can.get('at'))}. The lock stays where it was.")
        bad += bool(problems)
        cand = {"failed": "failed on the canary", "promoted": "promoted"}.get(can.get("state"), "none in the last 7 days")
        lock_txt = f"lock <span class='mono'>{esc(lock)}</span>" if lock else "no lock"
        age = f" · {int(s['age_hours'])} h old" if s.get("age_hours") is not None and lock else ""
        prev = f" · previous <span class='mono'>{esc(s['previous'])}</span>" if s.get("previous") else ""
        why = "".join(f"<p class='small'>{p}</p>" for p in problems)
        rows += (f"<li><div class='hdr'><b class='mono'>{esc(rt)}</b>{pill('applying', 'needs attention') if problems else pill('done', 'ok')}</div>"
                 f"<p class='src'>{lock_txt}{age}{prev} · candidate: {cand}</p>{why}</li>")
    if not rows:
        return _card("Package snapshots", True, "<p class='small mute'>No runtime is in use yet.</p>", checked=hl.get("slow_checked") or hl.get("checked"))
    return _card("Package snapshots", not bad, f"<ul class='plain'>{rows}</ul>", checked=hl.get("slow_checked") or hl.get("checked"))


def _mirror(hl, now):
    m = hl.get("mirror") or {}
    last = m.get("last_run")
    why = []
    if m.get("timer") != "active":
        why.append("The mirror timer is not running.")
    if m.get("result") not in (None, "success"):
        why.append(f"The last run ended with: {esc(m.get('result'))}.")
    if last is None or now - parse_ts(last) > 600:
        why.append("The mirror has not run in the last 10 minutes.")
    rows = _kv([("Last run", ago(last) if last is not None else "<span class='mute'>never</span>"), ("Result", esc(m.get("result") or "unknown")),
                ("Sources mirrored", esc(m.get("sources", 0))), ("Releases blocked at inspection", esc(m.get("blocked", 0)))])
    return _card("Git mirrors and inspection", not why, rows, "".join(f"<p class='small'>{w}</p>" for w in why), hl.get("checked"))


def _analytics(hl):
    a = hl.get("analytics") or {}
    if not a.get("wanted"):
        return _card("Visitor analytics", True, "<p class='small mute'>Off: no site counts visitors, so the service is stopped.</p>", checked=hl.get("checked"))
    ok = a.get("service") == "active" and a.get("heartbeat")
    rows = _kv([("Service", esc(a.get("service") or "unknown")), ("Answers", "yes" if a.get("heartbeat") else "no")])
    note = "" if ok else "<p class='small'>Sites are counting, but the analytics service does not answer.</p>"
    return _card("Visitor analytics", ok, rows, note, hl.get("checked"))


def _crawlers(hl, now):
    c = hl.get("crawlers") or {}
    mt = c.get("file_mtime")
    why = []
    if mt is None:
        why.append("The address ranges have not been fetched yet.")
    elif now - parse_ts(mt) > STALE_RANGES:
        why.append("The address ranges are more than 7 days old, so verified crawlers may be misjudged.")
    if mt is not None and not c.get("operators"):
        why.append("No operator has any ranges loaded.")
    rows = _kv([("Fetched", ago(mt) if mt is not None else "<span class='mute'>never</span>"), ("Operators with ranges", esc(c.get("operators", 0)))])
    return _card("Crawler address ranges", not why, rows, "".join(f"<p class='small'>{w}</p>" for w in why), hl.get("checked"))


def _portal(hl, now):
    p = hl.get("portal") or {}
    d = p.get("disk") or {}
    total, avail = float(d.get("total_kb") or 0), float(d.get("avail_kb") or 0)
    free_pct = 100 * avail / total if total else 100
    why = []
    if now - parse_ts(hl.get("checked")) > STALE_CHECK:
        why.append("The mothership has not reported for more than 10 minutes; the portal sync may not be running.")
    if p.get("waiting_oldest") is not None and now - parse_ts(p["waiting_oldest"]) > STALE_CHECK:
        why.append("A request has been waiting for more than 10 minutes.")
    if total and (free_pct < 15 or avail < 1024 * 1024):
        why.append("The webhost container is running low on disk.")
    rows = _kv([("Last sync", ago(hl.get("checked"))), ("Requests waiting", esc(p.get("waiting", 0))), ("Requests failed, last 7 days", esc(p.get("failed", 0))),
                ("Uploads on disk", esc(_size(p.get("uploads_kb")))), ("Container disk free", f"{esc(_size(avail))} of {esc(_size(total))} ({free_pct:.0f}%)" if total else "<span class='mute'>unknown</span>")])
    return _card("Portal", not why, rows, "".join(f"<p class='small'>{w}</p>" for w in why), hl.get("checked"))


def _backups(h, now):
    path = os.path.join(DATA, "backups.json")
    data = load(path, None)
    if data is None:
        return _card("Backups", True, "<p class='small mute'>No backup list yet.</p>", label="not checked yet")
    try:
        checked = os.stat(path).st_mtime
    except OSError:
        checked = None
    young = {r.get("site") for r in h.requests({"admin": True}) if r.get("kind") == "create" and now - (parse_ts(r.get("created")) or 0) < STALE_BACKUP}
    stale, total = [], 0
    for s in load(os.path.join(DATA, "sites.json"), []):
        if s.get("state") not in ("live", "active"):
            continue
        total += 1
        times = [t for t in (parse_ts(b.get("time")) for b in (data.get("sites") or {}).get(s["name"], [])) if t is not None]
        last = max(times) if times else None
        if last is None and s["name"] in young:
            continue
        if last is None or now - last > STALE_BACKUP:
            stale.append((s["name"], last))
    if not stale:
        return _card("Backups", True, f"<p class='small mute'>All {plural(total, 'live site')} have a restore point from the last 48 hours.</p>", checked=checked)
    rows = "<ul class='files'>" + "".join(f"<li><span class='mono' style='color:var(--ink)'>{esc(n)}</span><span>{stamp(t) if t else 'no backup yet'}</span></li>" for n, t in stale) + "</ul>"
    return _card("Backups", False, rows, f"<p class='small'>{plural(len(stale), 'site')} without a restore point from the last 48 hours.</p>", checked)


def _next_cleanup(pr):
    n, size, sites, purges = int(pr.get("backups") or 0), pr.get("size") or 0, int(pr.get("sites") or 0), int(pr.get("purges") or 0)
    if not n and not purges:
        return "Nothing is past its retention."
    gb = f"{size / 1073741824:.1f} GB"
    return f"{plural(n, 'backup')} ({gb}) from {plural(sites, 'site')}, {plural(purges, 'deleted site')} purged"


def _retention(conf, hl=None):
    r = current(conf)["retention"]
    enforced = (conf.get("retention_enforced") or {}).get("siteBackups", False)
    pr = (hl or {}).get("prune")
    months = int(r["analyticsMonths"])
    pairs = [("Nightly backups", esc(r["siteBackups"] or "each site's own setting")), ("Deleted sites restorable", f"{int(r['deletedSiteBackups'])} days"),
             ("Visitor analytics", f"{months} months" if months else "kept forever"), ("Site logs kept locally", f"{int(r['siteLogDays'])} days")]
    if enforced and isinstance(pr, dict):
        pairs.append(("Next clean-up", esc(_next_cleanup(pr))))
    rows = _kv(pairs)
    note = "" if enforced else ("<p class='small'>Deleting backups past their retention is off. The retention is recorded on each site, and the backup server's own prune job decides what is kept; "
                                "the nightly run only reports what it would delete.</p>")
    return _card("Retention", True, rows, note, label=None if enforced else "not enforced")


def health(h, who):
    if not _allowed(h, who):
        return
    hl = load(os.path.join(DATA, "health.json"), None)
    head = ('<div><h1><b>Health.</b> What the platform keeps going for you.</h1>'
            '<p class="sub">Read-only. The mothership checks these on every sync, about once a minute; the slower checks are kept for ten minutes.</p></div>')
    if not isinstance(hl, dict) or parse_ts(hl.get("checked")) is None:
        body = CSS + f'<div class="adm" style="display:contents">{head}<section class="card">' + empty_state(
            "Not checked yet", "The mothership has not written its health report yet. It does so on every sync; look again in a minute or two.") + "</section></div>"
        return h.send(200, page("Health", who["user"], body, nav="health", crumbs=[("Administration", "/admin/settings"), ("Health", None)], admin=True))
    now = time.time()
    cards = [_snapshots(hl, h.server.conf), _mirror(hl, now), portal_security.health_card(h, now), _analytics(hl), _crawlers(hl, now), _portal(hl, now),
             _backups(h, now), _retention(h.server.conf, hl)]
    bad = sum("card attn" in c for c in cards)
    call = ('<div class="call calm"><h2>Everything is in order.</h2></div>' if not bad else
            f'<div class="call note"><h2>{plural(bad, "area")} need{"s" if bad == 1 else ""} attention.</h2></div>')
    body = CSS + f'<div class="adm" style="display:contents">{head}{call}<div class="grid2">{"".join(cards)}</div></div>'
    h.send(200, page("Health", who["user"], body, nav="health", crumbs=[("Administration", "/admin/settings"), ("Health", None)], admin=True))
