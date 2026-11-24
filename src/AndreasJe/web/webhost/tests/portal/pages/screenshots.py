"""Take the README screenshots from rendered pages.

usage: screenshots.py <chromium-binary> <rendered-dir> [out-dir]   (out-dir defaults to docs/screenshots)
"""
import os, subprocess, sys

SHOTS = [  # (file, rendered page, width, height: the top of the page that is shown)
    ("dashboard", "91-readme-home-installer", 1440, 1290),
    ("dashboard-phone", "90-readme-home", 390, 844),
    ("site", "92-readme-site", 1440, 990),
    ("new-site", "93-readme-new-site", 1440, 1880),
    ("creating", "52-request-create-inspecting", 1440, 1112),
    ("analytics", "32-analytics-site-7d", 1440, 1300),
    ("health", "74-admin-health-ok", 1440, 1124),
    ("security", "94-readme-security", 1440, 1210),
    ("settings", "70-admin-settings", 1440, 1200),
]

chrome, root = sys.argv[1], os.path.abspath(sys.argv[2])
out = sys.argv[3] if len(sys.argv) > 3 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../../docs/screenshots")
os.makedirs(out, exist_ok=True)
flags = ["--headless=new", "--no-sandbox", "--disable-gpu", "--hide-scrollbars", "--virtual-time-budget=2000", "--force-device-scale-factor=1"]
for name, page, w, h in SHOTS:
    subprocess.run([chrome, *flags, f"--window-size={w},{h}", f"--screenshot={out}/{name}.png", f"file://{root}/pages/{page}.html"],
                   capture_output=True, timeout=60, check=True)
    print(f"{name}.png  {w}x{h}")
