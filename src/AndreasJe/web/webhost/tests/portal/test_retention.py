#!/usr/bin/env python3
"""Analytics clean-up (guest/webhost-analytics-prune.py): months, SQL builder, early exit. Runnable alone: python3 tests/portal/test_retention.py"""
import importlib.util, json, os, sys, tempfile

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
spec = importlib.util.spec_from_file_location("prune", os.path.join(ROOT, "guest", "webhost-analytics-prune.py"))
P = importlib.util.module_from_spec(spec); spec.loader.exec_module(P)
fails = []


def check(name, ok):
    print(f"{name} {'ok' if ok else 'FAIL'}")
    if not ok:
        fails.append(name)


check("zero-keeps-everything", P.statements(0) == [] and P.months_from({"retention": {"analyticsMonths": 0}}) == 0 and P.months_from({}) == 0)
check("junk-keeps-everything", all(P.months_from({"retention": {"analyticsMonths": v}}) == 0 for v in (-1, 61, "13", 1.5, True, None)))
check("months-read", P.months_from({"retention": {"analyticsMonths": 13}}) == 13)
check("no-statements-for-bad-months", all(P.statements(m) == [] for m in (-1, 0, 61, "1; DROP TABLE session", 2.5, None)))
sql = P.delete_sql(13)
check("one-transaction", sql.startswith("BEGIN;") and sql.rstrip().endswith("COMMIT;"))
check("every-table-with-cutoff", all(f"DELETE FROM {t} WHERE" in sql for t in ("event_data", "revenue", "website_event", "session_data", "session")) and sql.count("interval '13 months'") == 5)
check("sessions-kept-while-events-remain", sql.count("NOT EXISTS (SELECT 1 FROM website_event e WHERE e.session_id =") == 2)
check("counts-returned", sql.count("RETURNING 1") == 5 and "SELECT 'website_event ' || count(*) FROM d" in sql)
check("count-query-is-read-only", all(w not in P.count_sql(13).upper() for w in ("DELETE", "UPDATE", "INSERT", "DROP")) and P.count_sql(13).count("SELECT") >= 5)
d = tempfile.mkdtemp()
json.dump({"retention": {"analyticsMonths": 0}}, open(f"{d}/p.json", "w"))
P.CONF = f"{d}/p.json"
P.subprocess.run = lambda *a, **k: (_ for _ in ()).throw(AssertionError("psql must not run"))
check("zero-exits-before-the-database", P.main([]) == 0)
print(f"test_retention: {len(fails)} failed")
sys.exit(1 if fails else 0)
