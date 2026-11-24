"""Check rendered portal pages in headless Chromium.

usage: check.py <chromium-binary> <rendered-dir> [page-glob]

- CSP: each page is served with the portal's real Content-Security-Policy header and loaded;
  any CSP violation in the console is reported.
- Width: each page is served without CSP and with a measuring script appended (local check
  only), at 390, 1100 and 1440 px; it reports horizontal page overflow and the widest offenders.
- Screenshots of every page at both widths go to <rendered-dir>/shots/.
"""
import glob, http.server, json, os, re, subprocess, sys, threading

CSP = "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
MEASURE = """<script>
addEventListener('load',()=>{const w=innerWidth,d=document.documentElement;const bad=[];
for(const e of document.querySelectorAll('body *')){if(e.ownerSVGElement)continue;const r=e.getBoundingClientRect();
 if(r.right>w+1&&r.width>0){bad.push((e.className||e.tagName)+':'+Math.round(r.right));}
 if(e.scrollWidth>e.clientWidth+1&&getComputedStyle(e).overflowX.match(/auto|scroll/)){bad.push('SCROLLS:'+(e.className||e.tagName));}}
const o=document.createElement('pre');o.id='__m';o.textContent=JSON.stringify({w,sw:d.scrollWidth,bad:[...new Set(bad)].slice(0,8)});
(parent!==window?parent.document.body:document.body).appendChild(o);});</script>"""

chrome, root = sys.argv[1], os.path.abspath(sys.argv[2])
pat = sys.argv[3] if len(sys.argv) > 3 else "*.html"
pages = sorted(glob.glob(os.path.join(root, "pages", pat)))
os.makedirs(os.path.join(root, "shots"), exist_ok=True)

class H(http.server.SimpleHTTPRequestHandler):
    def __init__(s, *a, **k): super().__init__(*a, directory=root, **k)
    def log_message(s, *a): pass
    def end_headers(s):
        if not s.path.startswith(("/m/", "/w/")):
            s.send_header("Content-Security-Policy", CSP)
        super().end_headers()
    def do_GET(s):
        if s.path.startswith("/w/"):
            _, _, w, kind, rel = s.path.split("/", 4)
            src = ("/m/" if kind == "m" else "/") + rel
            body = (f'<!doctype html><html><body style="margin:0"><iframe src="{src}" style="border:0;width:{w}px;height:3000px"></iframe></body></html>').encode()
            s.send_response(200); s.send_header("Content-Type", "text/html"); s.end_headers(); s.wfile.write(body); return
        if s.path.startswith("/m/"):
            body = open(os.path.join(root, s.path[3:].split("?")[0]), "rb").read().replace(b"</body>", MEASURE.encode() + b"</body>")
            s.send_response(200); s.send_header("Content-Type", "text/html; charset=utf-8"); s.end_headers(); s.wfile.write(body)
        else:
            super().do_GET()

srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{srv.server_address[1]}"
flags = ["--headless=new", "--no-sandbox", "--disable-gpu", "--hide-scrollbars", "--virtual-time-budget=3000"]
problems = 0
for p in pages:
    rel = os.path.relpath(p, root); name = os.path.basename(p)[:-5]
    # CSP violations, with the real header
    r = subprocess.run([chrome, *flags, "--enable-logging=stderr", "--v=0", "--window-size=390,900",
                        "--dump-dom", f"{base}/{rel}"], capture_output=True, text=True, timeout=60)
    csp = sorted({m.strip()[:160] for m in re.findall(r"(Refused to [^\n]*|violates the following Content Security Policy[^\n]*)", r.stderr)})
    line = []
    for w in (390, 1100, 1440):
        r = subprocess.run([chrome, *flags, f"--window-size={max(w, 520)},1200", "--dump-dom", f"{base}/w/{w}/m/{rel}"], capture_output=True, text=True, timeout=60)
        m = re.search(r'<pre id="__m">(.*?)</pre>', r.stdout, re.S)
        info = json.loads(m.group(1).replace("&quot;", '"')) if m else {"sw": "?", "bad": ["no measurement"]}
        if info.get("sw") != w or info.get("bad"):
            line.append(f"{w}px scrollWidth={info.get('sw')} {info.get('bad')}")
        subprocess.run([chrome, *flags, f"--window-size={max(w, 520)},{2200 if w == 390 else 1100}",
                        f"--screenshot={root}/shots/{name}-{w}.png", f"{base}/w/{w}/m/{rel}" if w < 520 else f"{base}/{rel}"], capture_output=True, timeout=60)
    if csp or line:
        problems += 1
        print(f"{name}: " + "; ".join(([f"CSP: {c}" for c in csp]) + line))
    else:
        print(f"{name}: ok")
print(f"\n{len(pages)} pages, {problems} with problems; screenshots in {root}/shots/")
