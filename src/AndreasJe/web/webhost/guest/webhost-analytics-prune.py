#!/usr/bin/env python3
"""webhost-analytics-prune — delete Umami visits older than retention.analyticsMonths (0 keeps everything).

Daily, from tappaas-webhost-analytics-prune.timer, as the postgres user. One transaction; the counts go to the journal.
Usage: webhost-analytics-prune [--dry-run]    (dry run only counts what would go)
"""
import json
import os
import subprocess
import sys

CONF = os.environ.get("WEBHOST_PORTAL_CONF", "/etc/webhost/portal.json")
PSQL = ["psql", "-d", "umami", "-v", "ON_ERROR_STOP=1", "-qAt"]


def months_from(conf):
    """The configured months as an integer 0 to 60; anything else keeps everything."""
    m = (conf.get("retention") or {}).get("analyticsMonths", 0)
    return m if isinstance(m, int) and not isinstance(m, bool) and 0 < m <= 60 else 0


def statements(months):
    """[(table, where-clause SQL)] older than the cutoff; sessions only once none of their events is left."""
    if not (isinstance(months, int) and 0 < months <= 60):
        return []
    cut = f"created_at < now() - interval '{months} months'"
    gone = "NOT EXISTS (SELECT 1 FROM website_event e WHERE e.session_id = {t}.session_id)"
    return [("event_data", cut), ("revenue", cut), ("website_event", cut),
            ("session_data", f"{cut} AND {gone.format(t='session_data')}"), ("session", f"{cut} AND {gone.format(t='session')}")]


def delete_sql(months):
    """One transaction that deletes and prints '<table> <rows>' per table."""
    parts = [f"WITH d AS (DELETE FROM {t} WHERE {w} RETURNING 1) SELECT '{t} ' || count(*) FROM d;" for t, w in statements(months)]
    return "BEGIN;\n" + "\n".join(parts) + "\nCOMMIT;\n"


def count_sql(months):
    return "\n".join(f"SELECT '{t} ' || count(*) FROM {t} WHERE {w};" for t, w in statements(months)) + "\n"


def main(argv):
    try:
        conf = json.load(open(CONF))
    except (OSError, ValueError):
        conf = {}
    months = months_from(conf)
    if months == 0:
        print("analytics are kept forever; nothing to do")
        return 0
    dry = "--dry-run" in argv
    r = subprocess.run(PSQL, input=count_sql(months) if dry else delete_sql(months), capture_output=True, text=True)
    if r.returncode != 0:
        if 'database "umami" does not exist' in r.stderr:
            print("no analytics database yet; nothing to do")
            return 0
        print(r.stderr.strip(), file=sys.stderr)
        return 1
    print(f"{'would delete' if dry else 'deleted'} (older than {months} months): " + ", ".join(l for l in r.stdout.splitlines() if l.strip() and l not in ("BEGIN", "COMMIT")))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
