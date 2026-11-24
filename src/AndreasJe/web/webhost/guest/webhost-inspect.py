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


def has_lockfile(root):
    return any(os.path.basename(p) in LOCKFILES for p in walk(root) if "node_modules" not in p)


def dependencies(root, findings):
    if not has_lockfile(root):
        return
    if not shutil.which(OSV) and not os.access(OSV, os.X_OK):
        findings.append(finding("warn", "dependency-scan-unavailable", ".", "osv-scanner is not installed"))
        return
    try:
        out = subprocess.run([OSV, "scan", "source", "--recursive", "--format", "json", root],
                             capture_output=True, text=True, timeout=300).stdout
        report = json.loads(out or "{}")
    except (subprocess.SubprocessError, ValueError, OSError) as err:
        findings.append(finding("warn", "dependency-scan-unavailable", ".", f"osv-scanner failed: {err}"))
        return
    for result in report.get("results") or []:
        source = os.path.relpath((result.get("source") or {}).get("path", root), root)
        for pkg in result.get("packages") or []:
            name = (pkg.get("package") or {}).get("name", "?")
            version = (pkg.get("package") or {}).get("version", "?")
            for group in pkg.get("groups") or []:
                try:
                    score = float(group.get("max_severity") or 0)
                except ValueError:
                    score = 0.0
                ids = group.get("ids") or []
                level = "block" if score >= 9.0 else "warn"
                findings.append(finding(level, "vulnerable-dependency", source,
                                        f"{name} {version}: {', '.join(ids)} (CVSS {score or 'unknown'})")
                                | {"ids": ids, "package": name, "version": version, "score": score, "severity": severity(score)})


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
    load from elsewhere (a CDN's <script src>, matched by its address); and whether the walk finished."""
    found, start = {}, time.monotonic()
    by_npm = {**{lib["name"]: lib for lib in libs}, **{lib["npm"]: lib for lib in libs if lib.get("npm")}}
    for path in walk(root):
        rel = os.path.relpath(path, root)
        js, page = path.endswith(".js"), PAGE_FILES.search(path)
        if set(rel.split(os.sep)) & SKIP_DIRS or not (js or page) or os.path.islink(path) or not os.path.isfile(path):
            continue
        if time.monotonic() - start > BROWSER_BUDGET:
            return found, False
        try:
            with open(path, "rb") as fh:
                data = fh.read(TEXT_SCAN_LIMIT)
        except OSError:
            continue
        text = data.decode("latin-1")
        if js:
            subjects = (("filename", os.path.basename(path)), ("uri", "/" + rel.replace(os.sep, "/")), ("content", text))
            digest = hashlib.sha1(data).hexdigest()
            for lib in libs:
                v = _match(lib, subjects, digest)
                if v and v[0].isdigit():
                    found[(lib["name"], v, rel)] = lib
            continue
        for url in sorted(set(SCRIPT_SRC.findall(text))):
            if not url.startswith(("http://", "https://", "//")):
                continue
            addr = url.split("?")[0].split("#")[0]
            subjects = (("uri", addr), ("filename", addr.rsplit("/", 1)[-1]))
            for lib in libs:
                v = _match(lib, subjects)
                if v and v[0].isdigit():
                    found[(lib["name"], v, f"{rel} → {addr}")] = lib
            m = NPM_CDN.search(addr)
            if m and m.group(1) in by_npm:
                lib = by_npm[m.group(1)]
                found[(lib["name"], m.group(2).rstrip(".-_"), f"{rel} → {addr}")] = lib
    return found, True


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


def browser(root, findings):
    """Release inspection: known vulnerabilities in browser libraries only warn; the site's owner decides."""
    libs = load_libraries()
    if libs is None:
        findings.append(finding("warn", "browser-scan-unavailable", ".", "the browser library database is not installed"))
        return
    found, complete = browser_libraries(root, libs)
    findings.extend(browser_findings(found, lambda sev: "warn"))
    if not complete:
        findings.append(finding("warn", "browser-scan-unavailable", ".", f"stopped after {BROWSER_BUDGET} s; the rest of the release was not checked"))


def accept(findings, accepted):
    for f in findings:
        if f["level"] == "block" and (f["rule"] in accepted or accepted & set(f.get("ids", []))):
            f["level"] = "accepted"


def sbom(root, out):
    """A CycloneDX SBOM of the release's lockfile dependencies; the number of components, 0 when there is none."""
    try:
        subprocess.run([OSV, "scan", "source", "--recursive", "--format", "cyclonedx-1-5", "--output-file", out, root],
                       capture_output=True, timeout=300)
        with open(out, encoding="utf-8") as fh:
            n = len(json.load(fh).get("components") or [])
    except (subprocess.SubprocessError, ValueError, OSError):
        n = 0
    if not n and os.path.exists(out):
        os.remove(out)
    return n


def sbom_add(out, found):
    """Add the browser libraries found to the SBOM, creating it when the release has no lockfile; the number added."""
    libs = {}
    for (name, version, rel), lib in found.items():
        libs.setdefault((name, version), {"npm": lib.get("npm"), "files": []})["files"].append(rel)
    if not libs:
        return 0
    try:
        with open(out, encoding="utf-8") as fh:
            bom = json.load(fh)
    except (OSError, ValueError):
        bom = {"bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
               "metadata": {"timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "tools": [{"name": "webhost-inspect"}]}}
    comps = bom.setdefault("components", [])
    for (name, version), info in sorted(libs.items()):
        c = {"type": "library", "name": info["npm"] or name, "version": version, "bom-ref": f"browser:{name}@{version}",
             "properties": [{"name": "webhost:found-in", "value": f} for f in sorted(info["files"])[:20]]}
        if info["npm"]:
            c["purl"] = f"pkg:npm/{info['npm']}@{version}"
        comps.append(c)
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(bom, fh)
    return len(libs)


def vulns(root, runtime, accepted, out):
    """The scheduled scan of a live release: known vulnerabilities in its lockfile dependencies and browser libraries, and its SBOM."""
    res = {"scanned": False, "reason": None, "packages": 0, "findings": []}
    findings, ran, failed = [], False, False
    libs = load_libraries()
    found = {}
    if libs is not None:
        found, complete = browser_libraries(root, libs)
        findings += browser_findings(found, lambda sev: "block" if sev == "critical" else "warn")
        ran, failed = True, not complete
    osv = shutil.which(OSV) or os.access(OSV, os.X_OK)
    lock = runtime != "static" and has_lockfile(root)
    if lock and osv:
        deps = []
        dependencies(root, deps)
        if any(f["rule"] == "dependency-scan-unavailable" for f in deps):
            failed = True
        else:
            ran = True
            findings += deps
    accept(findings, accepted)
    res["findings"] = findings
    res["scanned"] = ran
    n = sbom(root, out) if has_lockfile(root) and osv else 0
    if not n and os.path.exists(out):
        os.remove(out)
    res["packages"] = n + sbom_add(out, found)
    res["reason"] = "scan-failed" if failed else (None if ran and res["packages"] else "no-dependencies" if ran else "no-scanner")
    fs = [f for f in findings if f["level"] != "accepted"]
    rank = lambda f: f.get("severity") or severity(float(f.get("score") or 0))
    res["critical"] = sum(f["level"] == "block" for f in fs)
    res["accepted"] = sum(f["level"] == "accepted" for f in findings)
    res["high"] = sum(f["level"] == "warn" and rank(f) == "high" for f in fs)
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
    if runtime != "static":
        dependencies(root, findings)
    browser(root, findings)
    accept(findings, accepted)
    verdict = "block" if any(f["level"] == "block" for f in findings) else "pass"
    print(json.dumps({"verdict": verdict, "findings": findings}))


if __name__ == "__main__":
    main()
