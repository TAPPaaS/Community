#!/usr/bin/env python3
"""webhost-inspect — inspect a release before any site may serve it.

Runs inside the webhost container on an exported tree (no .git). Prints one JSON
object: {"verdict": "pass"|"block", "findings": [{level, rule, file, detail}]}.
A finding of level "block" stops the release unless its rule or id is accepted
(the site declaration's inspection.accept). Exit 0 always; the verdict decides.

Usage: webhost-inspect.py <dir> <template> <runtime> [accepted,ids,...]
       webhost-inspect.py --vulns <dir> <runtime> <accepted,ids,...|-> <sbom-file>
The second form is the scheduled scan of a live release: its lockfile dependencies
(OSV-Scanner) and the browser libraries in its .js files (RetireJS's database), as
{"scanned", "reason", "packages", "findings", "critical", "high", "other", "accepted"},
and a CycloneDX SBOM of both written to <sbom-file> (removed when there is none).
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

MAX_FILE = 100 * 1024 * 1024          # one file
MAX_TOTAL = 2 * 1024 * 1024 * 1024    # the whole release
SERVER_CODE = re.compile(r"\.(php\d?|phtml|phar|cgi|pl|asp|aspx|jsp|shtml)$", re.I)
WEB_SHELL = [
    (re.compile(rb"eval\s*\(\s*(base64_decode|gzinflate|gzuncompress|str_rot13|gzdecode)\s*\(", re.I), "eval of an encoded payload"),
    (re.compile(rb"(assert|eval|system|exec|passthru|shell_exec|popen|proc_open)\s*\(\s*\$_(GET|POST|REQUEST|COOKIE|SERVER)", re.I), "request input passed to code execution"),
    (re.compile(rb"preg_replace\s*\(\s*['\"](.).*\1[a-z]*e[a-z]*['\"]", re.I), "preg_replace with /e"),
    (re.compile(rb"\$\{?\s*['\"]?_(GET|POST|REQUEST)['\"]?\s*\}?\s*\[[^\]]+\]\s*\(", re.I), "request input called as a function"),
]
SECRETS = [
    (re.compile(rb"-----BEGIN (RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY-----"), "private key"),
    (re.compile(rb"\bAKIA[0-9A-Z]{16}\b"), "AWS access key"),
    (re.compile(rb"\bgh[pousr]_[A-Za-z0-9]{36,}\b"), "GitHub token"),
    (re.compile(rb"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"), "Slack token"),
    (re.compile(rb"\bsk_live_[A-Za-z0-9]{20,}\b"), "Stripe secret key"),
]
TEXT_SCAN_LIMIT = 2 * 1024 * 1024     # only the first 2 MB of a file is read for patterns
SKIP_DIRS = {"node_modules", "vendor", ".git"}
OSV = os.environ.get("WEBHOST_OSV", "/usr/local/bin/osv-scanner")
RETIRE_DB = os.environ.get("WEBHOST_RETIRE_DB", "/var/lib/webhost/jsrepository.json")
VERSION_RX = r"[0-9][0-9.a-z_\-]+"   # RetireJS's §§version§§
BROWSER_BUDGET = 120                  # seconds for the browser library check of one release
SEVERITIES = ("low", "medium", "high", "critical")
PAGE_FILES = re.compile(r"\.(html?|php|twig|tpl)$", re.I)
NPM_CDN = re.compile(r"/(?:npm/)?((?:@[^/@]+/)?[^/@]+)@([0-9][0-9.a-z_\-]*)/")   # jsDelivr, unpkg: /npm/<package>@<version>/
SCRIPT_SRC = re.compile(r"<script\b[^>]*?\bsrc\s*=\s*[\"']([^\"'>\s]+)", re.I)


def finding(level, rule, path, detail):
    return {"level": level, "rule": rule, "file": path, "detail": detail}


def walk(root):
    for base, dirs, files in os.walk(root):
        for name in dirs + files:
            yield os.path.join(base, name)


def files_and_links(root, template, findings):
    total = 0
    rootreal = os.path.realpath(root)
    for path in walk(root):
        rel = os.path.relpath(path, root)
        if os.path.islink(path):
            target = os.path.realpath(path)
            if target != rootreal and not target.startswith(rootreal + os.sep):
                findings.append(finding("block", "symlink-outside", rel, f"points outside the release: {os.readlink(path)}"))
            continue
        if not os.path.isfile(path):
            continue
        size = os.path.getsize(path)
        total += size
        if size > MAX_FILE:
            findings.append(finding("block", "file-too-large", rel, f"{size // (1024 * 1024)} MB; the limit is {MAX_FILE // (1024 * 1024)} MB"))
        if template == "static" and SERVER_CODE.search(path):
            findings.append(finding("block", "server-code-in-static", rel, "a static site serves files as they are; this would be served as source"))
        if template == "static" and os.access(path, os.X_OK) and not rel.startswith("media" + os.sep):
            with open(path, "rb") as fh:
                if fh.read(4) == b"\x7fELF":
                    findings.append(finding("block", "executable-in-static", rel, "an ELF executable in a static site"))
    if total > MAX_TOTAL:
        findings.append(finding("block", "release-too-large", ".", f"{total // (1024 * 1024)} MB in total"))


def patterns(root, findings):
    for path in walk(root):
        rel = os.path.relpath(path, root)
        parts = set(rel.split(os.sep))
        if parts & SKIP_DIRS or os.path.islink(path) or not os.path.isfile(path):
            continue
        try:
            with open(path, "rb") as fh:
                data = fh.read(TEXT_SCAN_LIMIT)
        except OSError:
            continue
        if b"\x00" in data[:1024]:
            continue
        if re.search(r"\.(php\d?|phtml|inc)$", path, re.I):
            for rx, what in WEB_SHELL:
                if rx.search(data):
                    findings.append(finding("block", "web-shell", rel, what))
                    break
        for rx, what in SECRETS:
            if rx.search(data):
                findings.append(finding("block", "secret", rel, what))
                break
        if os.path.basename(path) in (".env", ".env.production", "wp-config.php"):
            findings.append(finding("warn", "config-file", rel, "a configuration file that may hold passwords; it is served if it lies under the web root"))


LOCKFILES = ("composer.lock", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml",
             "requirements.txt", "poetry.lock", "uv.lock", "Pipfile.lock")
ECO_PURL = {"npm": "npm", "Packagist": "composer", "PyPI": "pypi", "Go": "golang", "crates.io": "cargo", "RubyGems": "gem", "Maven": "maven", "NuGet": "nuget"}
EXACT = re.compile(r"\d+\.\d+\.\d+(?:[-+.][0-9A-Za-z.\-]+)?")
# Libraries copied into a PHP app, found by the version in one of their own files: (file name, pattern, Packagist name, path hint)
PHP_LIBS = (
    ("PHPMailer.php", re.compile(r"const\s+VERSION\s*=\s*'([0-9][0-9.]*)'"), "phpmailer/phpmailer", ""),
    ("class.phpmailer.php", re.compile(r"\$Version\s*=\s*'([0-9][0-9.]*)'"), "phpmailer/phpmailer", ""),
    ("tcpdf_static.php", re.compile(r"\$tcpdf_version\s*=\s*'([0-9][0-9.]*)'"), "tecnickcom/tcpdf", ""),
    ("Smarty.class.php", re.compile(r"SMARTY_VERSION\s*=\s*'([0-9][0-9.]*)'"), "smarty/smarty", ""),
    ("HTMLPurifier.php", re.compile(r"\$version\s*=\s*'([0-9][0-9.]*)'"), "ezyang/htmlpurifier", ""),
    ("Environment.php", re.compile(r"const\s+VERSION\s*=\s*'([0-9][0-9.]*)'"), "twig/twig", "twig"),
)
# A script's own banner: /*! Name v1.2.3 */, /*! Flickity PACKAGED v2.3.0 */
BANNER = re.compile(r"\A\s*/\*!?[\s*]*([A-Za-z][\w.\-]*(?: [A-Za-z][\w.\-]*){0,2}?)(?: PACKAGED)?,?\s+v?(\d+\.\d+(?:\.\d+)?(?:-[0-9A-Za-z.]+)?)\b")
CDN_LIBS = re.compile(r"/ajax/libs/([a-z0-9][\w.\-]*)/(\d[\w.\-]*)/")   # cdnjs, Google: /ajax/libs/<name>/<version>/


def has_lockfile(root):
    return any(os.path.basename(p) in LOCKFILES for p in walk(root) if "node_modules" not in p)


def osv_available():
    return bool(shutil.which(OSV)) or os.access(OSV, os.X_OK)


def osv_packages(root):
    """Every package OSV-Scanner reads in root's lockfiles, with its advisory groups: [{source, name, version, ecosystem, groups}];
    None when the scan failed."""
    try:
        out = subprocess.run([OSV, "scan", "source", "--recursive", "--all-packages", "--format", "json", root],
                             capture_output=True, text=True, timeout=300).stdout
        report = json.loads(out or "{}")
    except (subprocess.SubprocessError, ValueError, OSError):
        return None
    pkgs = []
    for result in report.get("results") or []:
        source = os.path.relpath((result.get("source") or {}).get("path", root), root)
        for pkg in result.get("packages") or []:
            p = pkg.get("package") or {}
            pkgs.append({"source": source, "name": p.get("name", "?"), "version": p.get("version", "?"),
                         "ecosystem": p.get("ecosystem"), "groups": pkg.get("groups") or [],
                         "labels": {v.get("id"): str((v.get("database_specific") or {}).get("severity") or "").upper()
                                    for v in pkg.get("vulnerabilities") or [] if v.get("id")}})
    return pkgs


# An advisory without a CVSS score: its database's own label (GitHub's), else counted as high, never as low.
LABEL_SCORE = {"CRITICAL": 9.0, "HIGH": 7.0, "MODERATE": 4.0, "MEDIUM": 4.0, "LOW": 0.1}
UNKNOWN_SCORE = 7.0


def group_score(group, labels):
    """(score, how): the group's CVSS, else the highest label of its advisories, else UNKNOWN_SCORE."""
    try:
        score = float(group.get("max_severity") or "")
        if score > 0:
            return score, "cvss"
    except ValueError:
        pass
    found = [LABEL_SCORE[labels[i]] for i in (group.get("ids") or []) if labels.get(i) in LABEL_SCORE]
    return (max(found), "label") if found else (UNKNOWN_SCORE, "unknown")


def package_findings(pkgs, rule, level_for, where):
    """A finding per advisory group of each package; level_for(score) gives its level, where(package) the place it is used."""
    out = []
    for p in pkgs:
        for group in p["groups"]:
            score, how = group_score(group, p.get("labels") or {})
            ids = group.get("ids") or []
            note = {"cvss": f"CVSS {score}", "label": f"no CVSS; rated {severity(score)} by its advisory",
                    "unknown": "no CVSS or rating; counted as high"}[how]
            out.append(finding(level_for(score), rule, where(p), f"{p['name']} {p['version']}: {', '.join(ids)} ({note})")
                       | {"ids": ids, "package": p["name"], "version": p["version"], "score": score, "scored": how, "severity": severity(score)})
    return out


def _json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def unlisted(root):
    """Server-side packages of a release that no lockfile lists: {"php": [(name, version, place)], "python": [...], "node": hidden lockfile or None}."""
    names = {os.path.basename(p) for p in walk(root) if "node_modules" not in p}
    composer = "composer.lock" in names
    out = {"php": [], "python": [], "node": None}
    for path in walk(root):
        rel = os.path.relpath(path, root)
        parts = rel.split(os.sep)
        base = parts[-1]
        if ".git" in parts or os.path.islink(path) or not os.path.isfile(path):
            continue
        if base == "installed.json" and parts[-2:-1] == ["composer"] and not composer:
            data = _json(path)
            for p in (data.get("packages") if isinstance(data, dict) else data) or []:
                if isinstance(p, dict) and p.get("name") and p.get("version"):
                    out["php"].append((p["name"], str(p["version"]).lstrip("v"), rel))
            continue
        if base == ".package-lock.json" and parts[:-1] == ["node_modules"] and not names & {"package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml"}:
            out["node"] = path
            continue
        if base == "METADATA" and len(parts) > 1 and parts[-2].endswith(".dist-info") and not names & {"requirements.txt", "poetry.lock", "uv.lock", "Pipfile.lock"}:
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    head = fh.read(4096)
            except OSError:
                continue
            n, v = re.search(r"^Name:\s*(\S+)", head, re.M), re.search(r"^Version:\s*(\S+)", head, re.M)
            if n and v:
                out["python"].append((n.group(1), v.group(1), os.path.dirname(rel)))
            continue
        if "vendor" in parts and composer:
            continue
        for fname, rx, package, hint in PHP_LIBS:
            if base == fname and hint in rel.lower():
                try:
                    with open(path, "rb") as fh:
                        m = rx.search(fh.read(TEXT_SCAN_LIMIT).decode("latin-1"))
                except OSError:
                    m = None
                if m:
                    out["php"].append((package, m.group(1), rel))
    return out


def write_derived(tmp, server, cdn):
    """Lockfiles for OSV-Scanner of what the release lists nowhere; {(kind, name): places} for naming where each is used."""
    places = {}
    if server["php"]:
        os.makedirs(f"{tmp}/server", exist_ok=True)
        pk = {}
        for n, v, rel in server["php"]:
            pk.setdefault((n, v), []).append(rel)
            places.setdefault(("server", n), []).append(rel)
        with open(f"{tmp}/server/composer.lock", "w") as fh:
            json.dump({"packages": [{"name": n, "version": v} for (n, v) in pk], "packages-dev": []}, fh)
    if server["python"]:
        os.makedirs(f"{tmp}/server-py", exist_ok=True)
        with open(f"{tmp}/server-py/requirements.txt", "w") as fh:
            for n, v, rel in server["python"]:
                fh.write(f"{n}=={v}\n")
                places.setdefault(("server-py", n), []).append(rel)
    if server["node"]:
        os.makedirs(f"{tmp}/server-node", exist_ok=True)
        shutil.copy(server["node"], f"{tmp}/server-node/package-lock.json")
    exact = {(n, v): p for (n, v), p in cdn.items() if EXACT.fullmatch(v)}
    if exact:
        os.makedirs(f"{tmp}/browser", exist_ok=True)
        lock = {"name": "cdn", "lockfileVersion": 3, "packages": {"": {}}}
        for (n, v), p in exact.items():
            lock["packages"][f"node_modules/{n}"] = {"version": v}
            places[("browser", n)] = p
        with open(f"{tmp}/browser/package-lock.json", "w") as fh:
            json.dump(lock, fh)
    return places


def _where(places):
    return places[0] + (f" and {len(places) - 1} more" if len(places) > 1 else "") if places else "."


def component(name, version, eco, how, places):
    c = {"type": "library", "name": name, "bom-ref": f"{how}:{eco or ''}:{name}@{version or ''}",
         "properties": [{"name": "webhost:identified-by", "value": how}] + [{"name": "webhost:found-in", "value": p} for p in sorted(set(places))[:20]]}
    if version:
        c["version"] = version
    if eco in ECO_PURL and version:
        c["purl"] = f"pkg:{ECO_PURL[eco]}/{name.replace('@', '%40', 1) if name.startswith('@') else name}@{version}"
    return c


def assess(root, runtime, scan):
    """Known vulnerabilities in a release's dependencies and browser libraries, and the components for its SBOM.
    scan=False is the inspection of a new release; scan=True the scheduled scan of a live one.
    Returns (findings, components, ran, failed)."""
    findings, comps, ran, failed = [], [], False, False
    server_level = lambda score: "block" if score >= 9.0 else "warn"
    browser_level = lambda score: "warn"   # the owner decides, at intake and in the scan alike
    libs = load_libraries()
    found, extra = {}, {"cdn": {}, "banner": {}, "external": {}}
    if libs is not None:
        found, extra, complete = browser_libraries(root, libs)
        findings += browser_findings(found, lambda sev: "warn")
        ran, failed = True, failed or not complete
        if not complete and not scan:
            findings.append(finding("warn", "browser-scan-unavailable", ".", f"stopped after {BROWSER_BUDGET} s; the rest of the release was not checked"))
    elif not scan:
        findings.append(finding("warn", "browser-scan-unavailable", ".", "the browser library database is not installed"))
    where = {}
    for (name, version, rel), lib in found.items():
        where.setdefault((lib.get("npm") or name, version, lib.get("npm") and "npm"), []).append(rel)
    comps += [component(n, v, eco, "retirejs", p) for (n, v, eco), p in sorted(where.items())]
    known = {n for (n, v, eco) in where}
    cdn = {k: p for k, p in extra["cdn"].items() if k[0] not in known}
    comps += [component(n, v, "npm", "cdn-address", p) for (n, v), p in sorted(cdn.items())]
    comps += [component(n, v, None, "banner", p) for (n, v), p in sorted(extra["banner"].items())]
    comps += [component(a, None, None, "external-script", p) for a, p in sorted(extra["external"].items())]
    server = unlisted(root) if runtime != "static" else {"php": [], "python": [], "node": None}
    comps += [component(n, v, "Packagist", "version-in-code" if not rel.endswith("installed.json") else "composer-installed", [rel]) for n, v, rel in server["php"]]
    comps += [component(n, v, "PyPI", "dist-info", [rel]) for n, v, rel in server["python"]]
    if not osv_available():
        if not scan and (has_lockfile(root) or server["php"] or server["python"] or server["node"] or cdn):
            findings.append(finding("warn", "dependency-scan-unavailable", ".", "osv-scanner is not installed"))
        return findings, comps, ran, failed
    if runtime != "static" and has_lockfile(root):
        pkgs = osv_packages(root)
        if pkgs is None:
            failed = True
            if not scan:
                findings.append(finding("warn", "dependency-scan-unavailable", ".", "osv-scanner failed"))
        else:
            ran = True
            findings += package_findings(pkgs, "vulnerable-dependency", server_level, lambda p: p["source"])
            comps += [component(p["name"], p["version"], p["ecosystem"], "lockfile", [p["source"]]) for p in pkgs]
    tmp = tempfile.mkdtemp(prefix="webhost-derived-")
    try:
        places = write_derived(tmp, server, cdn)
        if places or server["node"]:
            pkgs = osv_packages(tmp)
            if pkgs is None:
                failed = True
            else:
                ran = True
                for kind, rule, level in (("server", "vulnerable-dependency", server_level), ("server-py", "vulnerable-dependency", server_level),
                                          ("server-node", "vulnerable-dependency", server_level), ("browser", "vulnerable-browser-library", browser_level)):
                    mine = [p for p in pkgs if p["source"].split(os.sep)[0] == kind]
                    label = (lambda p: "node_modules/.package-lock.json") if kind == "server-node" else (lambda p, k=kind: _where(places.get((k, p["name"]), [])))
                    findings += package_findings(mine, rule, level, label)
                    if kind == "server-node":
                        comps += [component(p["name"], p["version"], p["ecosystem"], "npm-hidden-lockfile", ["node_modules/.package-lock.json"]) for p in mine]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return findings, comps, ran, failed


def severity(score):
    return "critical" if score >= 9.0 else "high" if score >= 7.0 else "medium" if score >= 4.0 else "low"


# ── browser libraries: RetireJS's database of library signatures and their known vulnerabilities ──

def _comparable(part):
    return int(part) if part.isdigit() else (part or 0)


def at_or_above(a, b):
    """RetireJS's version order: parts split on . and -, numbers compared as numbers, a number ranks above a word."""
    pa, pb = re.split(r"[.\-]", a), re.split(r"[.\-]", b)
    for i in range(max(len(pa), len(pb))):
        x = _comparable(pa[i] if i < len(pa) else "")
        y = _comparable(pb[i] if i < len(pb) else "")
        if type(x) is not type(y):
            return isinstance(x, int)
        if x != y:
            return x > y
    return True


def load_libraries():
    """The compiled signatures of every library in the database, or None when it is not there."""
    try:
        with open(RETIRE_DB, encoding="utf-8") as fh:
            db = json.load(fh)
    except (OSError, ValueError):
        return None
    libs = []
    for name, lib in db.items():
        if name == "retire-example" or not isinstance(lib, dict):
            continue
        ex = lib.get("extractors") or {}

        def compiled(key):
            out = []
            for rx in ex.get(key) or []:
                try:
                    out.append(re.compile(rx.replace("§§version§§", VERSION_RX)))
                except (re.error, AttributeError):
                    pass
            return out
        libs.append({"name": name, "npm": lib.get("npmname"), "filename": compiled("filename"), "uri": compiled("uri"),
                     "content": compiled("filecontent"), "hashes": ex.get("hashes") or {}, "vulns": lib.get("vulnerabilities") or []})
    return libs


def _version(m):
    v = next((g for g in m.groups() if g), "") if m else ""
    return v.rstrip(".-_")


def _match(lib, subjects, digest=None):
    v = lib["hashes"].get(digest, "") if digest else ""
    for key, subject in subjects:
        for rx in lib[key]:
            if v:
                return v
            v = _version(rx.search(subject))
    return v


def browser_libraries(root, libs):
    """{(name, version, file): library} for the known libraries in the release's .js files and in the scripts its pages
    load from elsewhere (a CDN's <script src>, matched by its address); the other third-party scripts
    ({"cdn": {(npm name, version): places}, "banner": {(name, version): files}, "external": {address: places}});
    and whether the walk finished."""
    found, start = {}, time.monotonic()
    extra = {"cdn": {}, "banner": {}, "external": {}}
    by_npm = {**{lib["name"]: lib for lib in libs}, **{lib["npm"]: lib for lib in libs if lib.get("npm")}}
    for path in walk(root):
        rel = os.path.relpath(path, root)
        js, page = path.endswith(".js"), PAGE_FILES.search(path)
        if set(rel.split(os.sep)) & SKIP_DIRS or not (js or page) or os.path.islink(path) or not os.path.isfile(path):
            continue
        if time.monotonic() - start > BROWSER_BUDGET:
            return found, extra, False
        try:
            with open(path, "rb") as fh:
                data = fh.read(TEXT_SCAN_LIMIT)
        except OSError:
            continue
        text = data.decode("latin-1")
        if js:
            subjects = (("filename", os.path.basename(path)), ("uri", "/" + rel.replace(os.sep, "/")), ("content", text))
            digest = hashlib.sha1(data).hexdigest()
            hit = False
            for lib in libs:
                v = _match(lib, subjects, digest)
                if v and v[0].isdigit():
                    found[(lib["name"], v, rel)] = lib
                    hit = True
            m = None if hit else BANNER.match(text[:600])
            if m and m.group(1).lower() not in ("copyright", "license", "licensed", "version"):
                extra["banner"].setdefault((m.group(1).strip(), m.group(2)), []).append(rel)
            continue
        for url in sorted(set(SCRIPT_SRC.findall(text))):
            if not url.startswith(("http://", "https://", "//")):
                continue
            addr = url.split("?")[0].split("#")[0]
            subjects = (("uri", addr), ("filename", addr.rsplit("/", 1)[-1]))
            place, hit = f"{rel} → {addr}", False
            for lib in libs:
                v = _match(lib, subjects)
                if v and v[0].isdigit():
                    found[(lib["name"], v, place)] = lib
                    hit = True
            m = NPM_CDN.search(addr)
            if m and m.group(1) in by_npm:
                found[(by_npm[m.group(1)]["name"], m.group(2).rstrip(".-_"), place)] = by_npm[m.group(1)]
            elif m and not hit:
                extra["cdn"].setdefault((m.group(1), m.group(2).rstrip(".-_")), []).append(place)
            elif not hit and CDN_LIBS.search(addr):
                c = CDN_LIBS.search(addr)
                extra["cdn"].setdefault((c.group(1), c.group(2).rstrip(".-_")), []).append(place)
            elif not hit:
                extra["external"].setdefault(addr, []).append(rel)
    return found, extra, True


def browser_findings(found, level_for):
    """One finding per known vulnerability of each library version found, with every place it is used; level_for(severity) gives its level."""
    out, where = [], {}
    for (name, version, rel), lib in sorted(found.items()):
        where.setdefault((name, version), (lib, []))[1].append(rel)
    for (name, version), (lib, places) in sorted(where.items()):
        rel = places[0] + (f" and {len(places) - 1} more" if len(places) > 1 else "")
        for vu in lib["vulns"]:
            if vu.get("atOrAbove") and not at_or_above(version, vu["atOrAbove"]):
                continue
            if vu.get("below") and at_or_above(version, vu["below"]):
                continue
            ident = vu.get("identifiers") or {}
            ids = list(ident.get("CVE") or []) + ([ident["githubID"]] if ident.get("githubID") else [])
            ids = ids or [f"{name}<{vu.get('below', '?')}"]
            sev = vu.get("severity") if vu.get("severity") in SEVERITIES else "medium"
            summary = str(ident.get("summary") or "").strip()
            detail = f"{name} {version}: {', '.join(ids)} ({sev})" + (f": {summary[:160]}" if summary else "")
            out.append(finding(level_for(sev), "vulnerable-browser-library", rel, detail)
                       | {"ids": ids, "package": name, "version": version, "severity": sev, "summary": summary[:300], "files": places[:20]})
    return out


def accept(findings, accepted):
    for f in findings:
        if f["level"] == "block" and (f["rule"] in accepted or accepted & set(f.get("ids", []))):
            f["level"] = "accepted"


def write_sbom(out, comps):
    """The release's CycloneDX 1.5 SBOM; the number of components (the file is removed when there are none)."""
    seen, unique = set(), []
    for c in comps:
        key = (c["name"], c.get("version"), c.get("purl"))
        if key not in seen:
            seen.add(key)
            unique.append(c)
    if not unique:
        if os.path.exists(out):
            os.remove(out)
        return 0
    bom = {"bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
           "metadata": {"timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "tools": [{"name": "webhost-inspect"}]},
           "components": unique}
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(bom, fh)
    return len(unique)


def vulns(root, runtime, accepted, out):
    """The scheduled scan of a live release: known vulnerabilities in its dependencies and browser libraries, and its SBOM."""
    findings, comps, ran, failed = assess(root, runtime, scan=True)
    accept(findings, accepted)
    res = {"scanned": ran, "findings": findings, "packages": write_sbom(out, comps)}
    res["reason"] = "scan-failed" if failed else (None if ran and res["packages"] else "no-dependencies" if ran else "no-scanner")
    fs = [f for f in findings if f["level"] != "accepted"]
    rank = lambda f: f.get("severity") or severity(float(f.get("score") or 0))
    res["critical"] = sum(f["level"] == "block" for f in fs)
    res["accepted"] = sum(f["level"] == "accepted" for f in findings)
    res["high"] = sum(f["level"] == "warn" and rank(f) in ("critical", "high") for f in fs)
    res["other"] = sum(f["level"] == "warn" and rank(f) in ("medium", "low") for f in fs)
    return res


def main():
    if len(sys.argv) == 6 and sys.argv[1] == "--vulns":
        accepted = {a for a in sys.argv[4].split(",") if a and a != "-"}
        print(json.dumps(vulns(sys.argv[2], sys.argv[3], accepted, sys.argv[5])))
        return
    if len(sys.argv) < 4:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    root, template, runtime = sys.argv[1], sys.argv[2], sys.argv[3]
    accepted = {a for a in (sys.argv[4] if len(sys.argv) > 4 else "").split(",") if a and a != "-"}
    findings = []
    files_and_links(root, template, findings)
    patterns(root, findings)
    findings += assess(root, runtime, scan=False)[0]
    accept(findings, accepted)
    verdict = "block" if any(f["level"] == "block" for f in findings) else "pass"
    print(json.dumps({"verdict": verdict, "findings": findings}))


if __name__ == "__main__":
    main()
