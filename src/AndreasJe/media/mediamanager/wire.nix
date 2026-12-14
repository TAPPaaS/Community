# The wiring script run by mediamanager-wire.service (a .nix file because
# update-os.sh ships only .nix siblings to the guest). Python, stdlib only.
# Idempotent: it adds what is missing, corrects what it owns and removes the
# links of apps that are no longer enabled. Nothing else is touched.
#
#   argv[1]                              static config from mediamanager.nix
#   <APP>__AUTH__APIKEY (env)            the keys mediamanager-keys generated
#   /etc/mediamanager/jellyfin.json      written by update.sh when Jellyfin is installed
#   /etc/secrets/jellyfin-api-key        the Jellyfin API key, if any
#   /var/lib/mediamanager/wire-state.json  fingerprints of the keys last written
''
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

CONF = json.load(open(sys.argv[1]))
APPS = CONF["apps"]
QBT_PORT = CONF["qbittorrent"]["port"]
SUFFIX = CONF.get("publicSuffix")
JF_FILE = os.environ.get("JF_FILE", "/etc/mediamanager/jellyfin.json")
JF_KEY_FILE = os.environ.get("JF_KEY_FILE", "/etc/secrets/jellyfin-api-key")
STATE_FILE = os.environ.get("WIRE_STATE", "/var/lib/mediamanager/wire-state.json")
SEERR_PUBLIC = os.environ.get("SEERR_PUBLIC", "/etc/mediamanager/seerr-public.conf")
SERVARR = {"sonarr": "Sonarr", "radarr": "Radarr", "lidarr": "Lidarr"}
SERVARR_PORTS = {"sonarr": 8989, "radarr": 7878, "lidarr": 8686}
problems = []

try:
    STATE = json.load(open(STATE_FILE))
except (OSError, ValueError):
    STATE = {}


def log(msg):
    print(msg, flush=True)


def warn(msg):
    problems.append(msg)
    print("WARN: " + msg, flush=True)


def key(app):
    return os.environ.get(app.upper() + "__AUTH__APIKEY", "")


def fp(secret):
    return hashlib.sha256(secret.encode()).hexdigest()[:16]


def secret_changed(tag, secret):
    # The apps return stored keys masked, so a key is compared by the
    # fingerprint of what was last written, not by what the app shows.
    return STATE.get(tag) != fp(secret)


def remember(tag, secret):
    STATE[tag] = fp(secret)


def call(method, url, apikey=None, body=None, form=None, header="X-Api-Key"):
    data, headers = None, {"Accept": "application/json"}
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    elif form is not None:
        data = urllib.parse.urlencode(form).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    if apikey:
        headers[header] = apikey
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=60) as resp:
        text = resp.read()
    try:
        return json.loads(text) if text.strip() else None
    except ValueError:
        return text.decode(errors="replace")


def wait_for(name, url, apikey=None, header="X-Api-Key", tries=24):
    for _ in range(tries):
        try:
            call("GET", url, apikey, header=header)
            return True
        except urllib.error.HTTPError as e:
            if e.code in (401, 403):
                warn(name + " rejects its API key (HTTP " + str(e.code) + ")")
                return False
            time.sleep(5)
        except (urllib.error.URLError, ConnectionError, TimeoutError, OSError):
            time.sleep(5)
    warn(name + " did not answer at " + url)
    return False


def field(item, name):
    for f in item.get("fields", []):
        if f["name"] == name:
            return f.get("value")
    return None


def set_fields(item, values):
    for f in item.get("fields", []):
        if f["name"] in values:
            f["value"] = values[f["name"]]
    return item


SECRET = ("apiKey", "password")


def differs(item, want, tag=None, secret=None):
    if tag and secret_changed(tag, secret):
        return True
    return any(field(item, n) != v for n, v in want.items() if n not in SECRET)


def from_schema(base, kind, implementation, apikey):
    for item in call("GET", base + "/" + kind + "/schema", apikey):
        if item.get("implementation") == implementation:
            return item
    raise RuntimeError("no " + implementation + " in " + kind + " schema")


def post_or_put(base, kind, item, apikey, label, force=False):
    q = "?forceSave=true" if force else ""
    try:
        if item.get("id"):
            call("PUT", base + "/" + kind + "/" + str(item["id"]) + q, apikey, item)
            log("  " + label + ": updated")
        else:
            call("POST", base + "/" + kind + q, apikey, item)
            log("  " + label + ": added")
        return True
    except urllib.error.HTTPError as e:
        warn(label + ": HTTP " + str(e.code) + " " + e.read().decode(errors="replace")[:300])
        return False


def ours(url):
    return str(url or "").startswith("http://127.0.0.1:")


# -- Sonarr / Radarr / Lidarr ---------------------------------------------------
def wire_servarr(name, a, jellyfin, qbt_up):
    base = "http://127.0.0.1:" + str(a["port"]) + "/api/" + a["api"]
    k = key(name)
    if not wait_for(name, base + "/system/status", k):
        return
    log(name + ":")

    if not any(r["path"].rstrip("/") == a["root"] for r in call("GET", base + "/rootfolder", k)):
        body = {"path": a["root"]}
        if name == "lidarr":
            body.update(
                name="Music",
                defaultQualityProfileId=call("GET", base + "/qualityprofile", k)[0]["id"],
                defaultMetadataProfileId=call("GET", base + "/metadataprofile", k)[0]["id"],
                defaultMonitorOption="all",
                defaultNewItemMonitorOption="all",
                defaultTags=[],
            )
        post_or_put(base, "rootfolder", body, k, "root folder " + a["root"])

    # Saved without a connection test while qBittorrent is down (no VPN config yet).
    want = {"host": "127.0.0.1", "port": QBT_PORT, "useSsl": False, "urlBase": "",
            "username": "", "password": "", a["categoryField"]: a["category"]}
    have = [d for d in call("GET", base + "/downloadclient", k) if d.get("implementation") == "QBittorrent"]
    if not have:
        item = from_schema(base, "downloadclient", "QBittorrent", k)
        item.update(name="qBittorrent", enable=True, priority=1)
        post_or_put(base, "downloadclient", set_fields(item, want), k, "download client qBittorrent", not qbt_up)
    elif differs(have[0], want):
        post_or_put(base, "downloadclient", set_fields(have[0], want), k, "download client qBittorrent", not qbt_up)

    if name in ("sonarr", "radarr"):
        ensure_quality(name, base, k)

    mm = call("GET", base + "/config/mediamanagement", k)
    changed = []
    if not mm.get("copyUsingHardlinks"):
        mm["copyUsingHardlinks"] = True
        changed.append("hardlinks: on")
    # Without a recycle bin every upgrade, rescan or delete removes files for good:
    # a Library Import over release folders once kept their 1-minute Sample/
    # clips and deleted the episodes. On /data, so a recycle is a rename. An
    # admin's own choice of folder is kept.
    if not mm.get("recycleBin"):
        bin_dir = "/data/recycle/" + name
        try:
            os.makedirs(bin_dir, exist_ok=True)
        except OSError as e:
            warn("  recycle bin " + bin_dir + ": " + str(e))
        try:
            shutil.chown(bin_dir, group="media")
            os.chmod(bin_dir, 0o2775)
        except (LookupError, OSError):
            pass  # an NFS share that maps owners (Synology: all to one user) refuses both
        if os.path.isdir(bin_dir):
            mm["recycleBin"] = bin_dir
            mm["recycleBinCleanupDays"] = 14
            changed.append("recycle bin: " + bin_dir + " (14 days)")
    if changed:
        call("PUT", base + "/config/mediamanagement/" + str(mm["id"]), k, mm)
        for c in changed:
            log("  " + c)

    notes = [n for n in call("GET", base + "/notification", k)
             if n.get("implementation") == "MediaBrowser" and n.get("name") == "Jellyfin"]
    if not jellyfin:
        for n in notes:
            call("DELETE", base + "/notification/" + str(n["id"]), k)
            log("  Jellyfin library refresh: removed (Jellyfin not wired)")
        return
    item = notes[0] if notes else from_schema(base, "notification", "MediaBrowser", k)
    want = {"host": jellyfin["host"], "port": jellyfin["port"], "useSsl": False,
            "apiKey": jellyfin["apiKey"], "updateLibrary": True,
            "mapFrom": jellyfin["mapFrom"], "mapTo": jellyfin["mapTo"]}
    tag = "jellyfin:" + name
    if not notes or differs(item, want, tag, jellyfin["apiKey"]):
        item["name"] = "Jellyfin"
        for flag in ("onDownload", "onUpgrade", "onImportComplete", "onRename",
                     "onSeriesDelete", "onEpisodeFileDelete", "onMovieDelete",
                     "onMovieFileDelete", "onArtistDelete", "onAlbumDelete", "onTrackRetag"):
            sup = "supports" + flag[0].upper() + flag[1:]
            if flag in item and item.get(sup, True):
                item[flag] = True
        if post_or_put(base, "notification", set_fields(item, want), k, "Jellyfin library refresh"):
            remember(tag, jellyfin["apiKey"])


# -- Quality: prefer Dolby Vision/HDR, never cams ----------------------------------
# Created only when missing (by name): an operator's later changes are kept.
# Scores: DV with an HDR10 fallback first, then HDR10+, HDR, DV without fallback
# (wrong colours on players without DV), SDR; 3D and cam/telesync releases are
# never taken, even when mislabelled as WEB-DL.
DV = r"\b(dv|dovi|dolby[ ._-]?vision)\b"
HDR = r"\bhdr(?!ip)"
# 3D and cam tags count only after the year, the episode or the resolution, so a
# title such as "Piranha 3D" or "Cam" (2018) is still found. .NET regex, as the
# apps run it: variable-length lookbehind.
AFTER_TITLE = r"(?<=\b((19|20)\d{2}|s\d{1,2}(e\d{1,3})?|\d{3,4}p)\b.*)"
THREE_D = AFTER_TITLE + r"\b(3d|sbs|half[ ._-]?ou|half[ ._-]?sbs)\b"
CAM = AFTER_TITLE + r"\b(hd-?cam|cam(rip)?|hd-?ts|telesync|ts(rip)?|hd-?tc|telecine|tc|workprint|dvdscr|scr(eener)?)\b"
# What earlier versions of this module wrote: replaced by the current pattern,
# any other value is the operator's and stays.
OLD_PATTERNS = {
    r"\b(3d|sbs|half[ ._-]?ou|half[ ._-]?sbs)\b": THREE_D,
    r"\b(hd-?cam|cam(rip)?|hd-?ts|telesync|ts(rip)?|hd-?tc|telecine|tc|workprint|dvdscr|scr(eener)?)\b": CAM,
}
CUSTOM_FORMATS = [
    ("DV (HDR10 fallback)", 1500, [("DV", DV, False), ("HDR", HDR, False)]),
    ("DV (no fallback)", 100, [("DV", DV, False), ("not HDR", HDR, True)]),
    ("HDR10+", 600, [("HDR10+", r"\bhdr10(\+|plus|p\b)", False)]),
    ("HDR", 500, [("HDR", HDR, False)]),
    ("3D", -10000, [("3D", THREE_D, False)]),
    ("CAM/TS/TC", -10000, [("cam", CAM, False)]),
]
PROFILE = "UHD DV"
UHD = ["WEBRip-2160p", "WEBDL-2160p", "Bluray-2160p"]
FHD = ["WEBRip-1080p", "WEBDL-1080p", "Bluray-1080p"]


def ensure_quality(name, base, k):
    have = {c["name"]: c for c in call("GET", base + "/customformat", k)}
    spec_schema = [x for x in call("GET", base + "/customformat/schema", k)
                   if x.get("implementation") == "ReleaseTitleSpecification"][0]
    created = []
    for cf, _, specs in CUSTOM_FORMATS:
        if cf in have:
            old = have[cf]
            moved = False
            for sp in old.get("specifications", []):
                for f in sp.get("fields", []):
                    if f.get("name") == "value" and f.get("value") in OLD_PATTERNS:
                        f["value"] = OLD_PATTERNS[f["value"]]
                        moved = True
            if moved:
                post_or_put(base, "customformat", old, k, "custom format " + cf + " (pattern updated)")
            continue
        created.append(cf)
        body = {"name": cf, "includeCustomFormatWhenRenaming": False, "specifications": []}
        for sname, regex, negate in specs:
            sp = json.loads(json.dumps(spec_schema))
            sp.update(name=sname, negate=negate, required=True)
            set_fields(sp, {"value": regex})
            body["specifications"].append(sp)
        post_or_put(base, "customformat", body, k, "custom format " + cf)
    ids = {c["name"]: c["id"] for c in call("GET", base + "/customformat", k)}
    profiles = call("GET", base + "/qualityprofile", k)
    mine = [p for p in profiles if p["name"] == PROFILE]
    if mine:
        # A format new to this app gets its score in our profile; scores the
        # operator set stay as they are.
        p = mine[0]
        score = {cf: sc for cf, sc, _ in CUSTOM_FORMATS}
        changed = False
        for item in p.get("formatItems", []):
            if item.get("name") in created and item.get("score") != score[item["name"]]:
                item["score"] = score[item["name"]]
                changed = True
        if changed:
            post_or_put(base, "qualityprofile", p, k, "quality profile " + PROFILE + " (new formats scored)")
        return
    flat = {}

    def walk(items):
        for i in items:
            if i.get("quality"):
                flat[i["quality"]["name"]] = i["quality"]
            walk(i.get("items") or [])
    walk(profiles[0]["items"])
    if not all(q in flat for q in UHD + FHD):
        warn(name + ": unexpected quality names, profile " + PROFILE + " not created")
        return
    q = lambda n: {"quality": flat[n], "items": [], "allowed": True}
    body = {"name": PROFILE, "upgradeAllowed": True, "cutoff": 1100,
            "items": [{"quality": flat[n], "items": [], "allowed": False} for n in flat if n not in UHD + FHD]
            + [{"name": "1080p (WEB/BluRay)", "id": 1101, "allowed": True, "items": [q(n) for n in FHD]},
               {"name": "UHD (WEB/BluRay)", "id": 1100, "allowed": True, "items": [q(n) for n in UHD]}],
            "minFormatScore": 0, "cutoffFormatScore": 2000, "minUpgradeFormatScore": 1,
            # Every custom format of the app, or it refuses the profile ("All
            # Custom Formats and no extra ones need to be present"); others score 0.
            "formatItems": [{"format": i, "name": n, "score": next((sc for cf, sc, _ in CUSTOM_FORMATS if cf == n), 0)}
                            for n, i in ids.items()]}
    if "language" in profiles[0]:
        body["language"] = profiles[0]["language"]
    post_or_put(base, "qualityprofile", body, k, "quality profile " + PROFILE)


# -- Prowlarr: push indexers to every enabled *arr, drop the others ---------------
def wire_prowlarr(a):
    base = "http://127.0.0.1:" + str(a["port"]) + "/api/v1"
    k = key("prowlarr")
    if not wait_for("prowlarr", base + "/system/status", k):
        return
    log("prowlarr:")
    have = call("GET", base + "/applications", k)
    for name, impl in SERVARR.items():
        mine = [x for x in have if x.get("implementation") == impl and ours(field(x, "baseUrl"))]
        if name not in APPS:
            for x in mine:
                call("DELETE", base + "/applications/" + str(x["id"]), k)
                log("  sync to " + impl + ": removed (not enabled)")
            continue
        want = {"prowlarrUrl": "http://127.0.0.1:" + str(a["port"]),
                "baseUrl": "http://127.0.0.1:" + str(APPS[name]["port"]), "apiKey": key(name)}
        tag = "prowlarr:" + name
        if not mine:
            item = from_schema(base, "applications", impl, k)
            item.update(name=impl, syncLevel="fullSync")
            if post_or_put(base, "applications", set_fields(item, want), k, "sync to " + impl):
                remember(tag, key(name))
        elif differs(mine[0], want, tag, key(name)):
            if post_or_put(base, "applications", set_fields(mine[0], want), k, "sync to " + impl):
                remember(tag, key(name))

    # A grab from Prowlarr's own search goes straight to qBittorrent. Its indexer
    # category picks the qBittorrent category, so the download lands in the
    # folder of the app that imports it; anything unmapped goes to "prowlarr".
    want = {"host": "127.0.0.1", "port": QBT_PORT, "useSsl": False, "urlBase": "",
            "username": "", "password": "", "category": "prowlarr"}
    cats = [{"clientCategory": c, "categories": ids} for c, ids in PROWLARR_CATEGORIES]
    have = [d for d in call("GET", base + "/downloadclient", k)
            if d.get("implementation") == "QBittorrent" and field(d, "host") == "127.0.0.1"]
    if not have:
        item = from_schema(base, "downloadclient", "QBittorrent", k)
        item.update(name="qBittorrent", enable=True, priority=1, categories=cats)
        post_or_put(base, "downloadclient", set_fields(item, want), k, "download client qBittorrent", not QBT_UP)
    elif differs(have[0], want) or norm_cats(have[0].get("categories")) != norm_cats(cats):
        have[0]["categories"] = cats
        post_or_put(base, "downloadclient", set_fields(have[0], want), k, "download client qBittorrent", not QBT_UP)


# Newznab categories (parent and standard subcategories) -> qBittorrent category.
PROWLARR_CATEGORIES = [
    ("movies", [2000, 2010, 2020, 2030, 2040, 2045, 2050, 2060, 2070, 2080]),
    ("tv", [5000, 5010, 5020, 5030, 5040, 5045, 5050, 5060, 5070, 5080, 5090]),
    ("music", [3000, 3010, 3020, 3040, 3050, 3060]),
    ("audiobooks", [3030]),
    ("games", [1000, 1010, 1020, 1030, 1040, 1050, 1060, 1070, 1080, 1090, 1110, 1120, 1130, 1140, 1180, 4050]),
]


def norm_cats(cats):
    return sorted((c.get("clientCategory"), sorted(c.get("categories") or [])) for c in cats or [])


# -- Bazarr: subtitles for what Sonarr/Radarr import ------------------------------
def wire_bazarr(a):
    base = "http://127.0.0.1:" + str(a["port"]) + "/api"
    k = key("bazarr")
    if not wait_for("bazarr", base + "/system/status", k, header="X-API-KEY"):
        return
    log("bazarr:")
    cur = call("GET", base + "/system/settings", k, header="X-API-KEY")
    form = {}
    for name in ("sonarr", "radarr"):
        used = bool(cur.get("general", {}).get("use_" + name))
        if name not in APPS:
            if used:
                form["settings-general-use_" + name] = "false"
            continue
        want = {"ip": "127.0.0.1", "port": str(APPS[name]["port"]), "apikey": key(name), "ssl": "false"}
        sect = cur.get(name, {})
        if not used or any(str(sect.get(n)).lower() != v.lower() for n, v in want.items()):
            form["settings-general-use_" + name] = "true"
            form["settings-" + name + "-base_url"] = "/"
            for n, v in want.items():
                form["settings-" + name + "-" + n] = v
    if form:
        try:
            call("POST", base + "/system/settings", k, form=form, header="X-API-KEY")
            log("  links: " + ", ".join(n + "=" + form[n] for n in sorted(form) if n.startswith("settings-general-use_")))
        except urllib.error.HTTPError as e:
            warn("bazarr settings: HTTP " + str(e.code))
    log("  pick subtitle languages in Bazarr itself (Settings > Languages)")


# -- Seerr: needs its own first sign-in (with Jellyfin), then gets Sonarr/Radarr --
def seerr_public(on):
    # nginx lets Seerr answer outside the site's networks only once it is set
    # up: before that, its setup wizard gives the owner account to anyone.
    if os.path.exists(SEERR_PUBLIC) == on:
        return
    def put(state):
        if state:
            with open(SEERR_PUBLIC, "w") as f:
                f.write("allow all;\n")
        else:
            os.remove(SEERR_PUBLIC)
    # The file says what nginx serves: if the reload fails, the file goes back,
    # so the next run sees the difference and tries again.
    put(on)
    if subprocess.run(["systemctl", "reload", "nginx.service"]).returncode != 0:
        put(not on)
        raise RuntimeError("nginx reload failed; Seerr's access is unchanged, the next run retries")
    log("  reachable from: " + ("anywhere the proxy accepts" if on else "the site's networks only"))


def wire_seerr(a):
    base = "http://127.0.0.1:" + str(a["port"]) + "/api/v1"
    if not wait_for("seerr", base + "/status"):
        return
    log("seerr:")
    ready = bool(call("GET", base + "/settings/public").get("initialized"))
    seerr_public(ready)
    if not ready:
        where = ("https://seerr." + SUFFIX) if SUFFIX else "Seerr"
        log("  not set up yet: from home or NetBird, open " + where + " and sign in with a Jellyfin admin;"
            " after that it opens to the internet and gets Sonarr/Radarr by itself")
        return
    try:
        sk = json.load(open(CONF["seerrSettings"]))["main"]["apiKey"]
    except (OSError, KeyError, ValueError) as e:
        warn("seerr: cannot read its API key (" + str(e) + ")")
        return
    # Behind nginx: take the visitor's address from X-Forwarded-For, so Seerr's
    # log names who signed in (or failed to). Read at start, hence the restart.
    # (Seerr 3.x keeps it under "network"; "main" no longer has it.)
    try:
        net = call("GET", base + "/settings/network", sk)
        if not net.get("trustProxy"):
            net["trustProxy"] = True
            call("POST", base + "/settings/network", sk, net)
            subprocess.run(["systemctl", "restart", "seerr.service"], check=True)
            log("  trust proxy: on (restarted)")
            if not wait_for("seerr", base + "/status"):
                return
    except (urllib.error.HTTPError, subprocess.CalledProcessError) as e:
        warn("seerr trust proxy: " + str(e) + " -- its log shows 127.0.0.1 for every visitor")
    for name, extra in (("sonarr", {"activeDirectory": APPS.get("sonarr", {}).get("root"),
                                     "enableSeasonFolders": True, "seriesType": "standard",
                                     "animeSeriesType": "anime", "animeTags": []}),
                        ("radarr", {"activeDirectory": APPS.get("radarr", {}).get("root"),
                                     "minimumAvailability": "released"})):
        servers = [s for s in call("GET", base + "/settings/" + name, sk) if s.get("hostname") == "127.0.0.1"]
        if name not in APPS:
            for s in servers:
                call("DELETE", base + "/settings/" + name + "/" + str(s["id"]), sk)
                log("  " + name + ": removed (not enabled)")
            continue
        tag = "seerr:" + name
        if servers and not secret_changed(tag, key(name)):
            continue
        app_base = "http://127.0.0.1:" + str(APPS[name]["port"]) + "/api/v3"
        profiles = call("GET", app_base + "/qualityprofile", key(name))
        profile = next((p for p in profiles if p["name"] == PROFILE), profiles[0])
        body = {"name": name.capitalize(), "hostname": "127.0.0.1", "port": APPS[name]["port"],
                "apiKey": key(name), "useSsl": False, "baseUrl": "",
                "activeProfileId": profile["id"], "activeProfileName": profile["name"],
                "is4k": False, "isDefault": True, "syncEnabled": False, "preventSearch": False,
                "tags": [], "externalUrl": ("https://" + name + "." + SUFFIX) if SUFFIX else ""}
        body.update(extra)
        if servers:
            # Keep what the operator chose in Seerr (profile, folder, options);
            # only the connection is ours. Seerr refuses "id" in the body.
            keep = {k: v for k, v in servers[0].items() if k != "id"}
            keep.update({k: body[k] for k in ("name", "hostname", "port", "apiKey", "useSsl", "baseUrl")})
            body = keep
        try:
            if servers:
                call("PUT", base + "/settings/" + name + "/" + str(servers[0]["id"]), sk, body)
                log("  " + name + ": updated")
            else:
                call("POST", base + "/settings/" + name, sk, body)
                log("  " + name + ": added")
            remember(tag, key(name))
        except urllib.error.HTTPError as e:
            warn("seerr " + name + ": HTTP " + str(e.code) + " " + e.read().decode(errors="replace")[:300])


# -- Jellyfin: a library for every enabled importer ---------------------------------
JF_LIBRARIES = [("sonarr", "Shows", "tvshows"), ("radarr", "Movies", "movies"), ("lidarr", "Music", "music")]


def wire_jellyfin_libraries(jf):
    base = "http://" + jf["host"] + ":" + str(jf["port"])
    auth = 'MediaBrowser Token="' + jf["apiKey"] + '"'
    log("jellyfin libraries:")
    req = urllib.request.Request(base + "/Library/VirtualFolders", headers={"Authorization": auth, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        have = json.loads(resp.read())
    paths = {loc.rstrip("/") for f in have for loc in f.get("Locations", [])}
    names = {f["Name"] for f in have}
    for app, name, ctype in JF_LIBRARIES:
        if app not in APPS:
            continue
        root, src = APPS[app]["root"].rstrip("/"), jf["mapFrom"].rstrip("/")
        if not (root == src or root.startswith(src + "/")):
            warn("jellyfin library for " + app + ": " + root + " is outside what Jellyfin mounts (" + src + ")")
            continue
        path = jf["mapTo"].rstrip("/") + root[len(src):]
        if path in paths:
            continue
        if name in names:
            name = name + " (" + app + ")"
        q = urllib.parse.urlencode({"name": name, "collectionType": ctype, "refreshLibrary": "true"})
        body = json.dumps({"LibraryOptions": {"EnableRealtimeMonitor": True, "PathInfos": [{"Path": path}]}}).encode()
        req = urllib.request.Request(base + "/Library/VirtualFolders?" + q, data=body, method="POST",
                                     headers={"Authorization": auth, "Content-Type": "application/json"})
        try:
            urllib.request.urlopen(req, timeout=60).read()
            log("  " + name + " (" + path + "): added")
        except urllib.error.HTTPError as e:
            warn("jellyfin library " + name + ": HTTP " + str(e.code))


def jellyfin_target():
    try:
        jf = json.load(open(JF_FILE))
    except (OSError, ValueError):
        log("jellyfin: not installed on this site, or not on the same share -- library refresh not wired")
        return None
    # The path unit starts this as soon as the key file is created, which can be
    # before its content is written: give an empty file a few seconds.
    jf["apiKey"] = ""
    for _ in range(10):
        try:
            jf["apiKey"] = open(JF_KEY_FILE).read().strip()
        except OSError:
            break
        if jf["apiKey"]:
            break
        time.sleep(1)
    if not jf["apiKey"]:
        log("jellyfin: installed, but no API key in " + JF_KEY_FILE + " -- library refresh not wired")
        return None
    log("jellyfin: " + jf["host"] + ":" + str(jf["port"]) + " (" + jf["mapFrom"] + " -> " + jf["mapTo"] + ")")
    return jf


QBT_UP = False


def main():
    global QBT_UP
    QBT_UP = qbt_up = wait_for("qbittorrent", "http://127.0.0.1:" + str(QBT_PORT) + "/api/v2/app/version", tries=6)
    if not qbt_up:
        log("qbittorrent: not answering -- download clients are saved without a connection test")
    jellyfin = jellyfin_target()
    steps = [(n, lambda n=n: wire_servarr(n, APPS[n], jellyfin, qbt_up)) for n in SERVARR if n in APPS]
    if jellyfin:
        steps += [("jellyfin", lambda: wire_jellyfin_libraries(jellyfin))]
    steps += [(n, lambda n=n, f=f: f(APPS[n])) for n, f in
              (("prowlarr", wire_prowlarr), ("bazarr", wire_bazarr), ("seerr", wire_seerr)) if n in APPS]
    for name, step in steps:
        try:
            step()
        except Exception as e:  # one app's failure must not stop the others
            warn(name + ": " + type(e).__name__ + ": " + str(e))
    try:
        os.makedirs(os.path.dirname(STATE_FILE), mode=0o700, exist_ok=True)
        with open(STATE_FILE, "w") as f:
            json.dump(STATE, f)
    except OSError as e:
        warn("cannot save " + STATE_FILE + ": " + str(e))
    log("wired: " + (", ".join(sorted(APPS)) or "qBittorrent only"))
    try:
        with open(os.path.join(os.path.dirname(STATE_FILE), "wire-result"), "w") as f:
            f.write(time.strftime("%Y-%m-%dT%H:%M:%S") + " " + ("ok" if not problems else "problems=" + str(len(problems))) + "\n")
    except OSError:
        pass
    if problems:
        sys.exit(1)


main()
''
