#!/usr/bin/env python3
"""TAPPaaS Module: mailserver — load benchmark (docs/trust-scores.md).

  load.py smtp  --host H --to ADDR [--from ADDR] [-n 300] [-c 10] [--size 10]
      Deliver n messages of --size KB over c parallel SMTP sessions on port 25,
      as another mail server would. Prints accepted/refused and messages per second.

  load.py imap  --host H --user U --password-file F [-c 8] [--seconds 60]
      c clients loop login, select INBOX, search, fetch one message, logout over
      IMAPS for --seconds. Prints sessions per second and latency percentiles.

Every message carries "Subject: loadtest <run-id>", so the run can be expunged:
  doveadm expunge -u <user> mailbox INBOX header Subject "loadtest <run-id>"
"""
import argparse, imaplib, smtplib, ssl, statistics, sys, threading, time, uuid
from email.message import EmailMessage


def pct(values, p):
    if not values:
        return 0.0
    s = sorted(values)
    return s[min(len(s) - 1, int(len(s) * p / 100))]


def smtp_run(a):
    run = uuid.uuid4().hex[:8]
    body = ("The quick brown fox jumps over the lazy dog. " * 23 + "\n") * a.size  # ~1 KB a line
    lock = threading.Lock()
    todo = list(range(a.n))
    ok, refused, errors, lat = [0], {}, [0], []

    def worker():
        try:
            s = smtplib.SMTP(a.host, a.port, timeout=60)
            s.ehlo("loadtest.invalid")
        except Exception as e:  # noqa: BLE001
            with lock:
                errors[0] += 1
                refused[str(e)[:60]] = refused.get(str(e)[:60], 0) + 1
            return
        while True:
            with lock:
                if not todo:
                    break
                i = todo.pop()
            m = EmailMessage()
            m["From"] = getattr(a, "from")
            m["To"] = a.to
            m["Subject"] = f"loadtest {run} #{i}"
            m["Message-Id"] = f"<{run}.{i}@loadtest.invalid>"
            m.set_content(body)
            t = time.time()
            try:
                s.send_message(m)
                with lock:
                    ok[0] += 1
                    lat.append(time.time() - t)
            except smtplib.SMTPException as e:
                with lock:
                    k = str(e)[:70]
                    refused[k] = refused.get(k, 0) + 1
                try:
                    s.rset()
                except Exception:  # noqa: BLE001
                    break
        try:
            s.quit()
        except Exception:  # noqa: BLE001
            pass

    t0 = time.time()
    threads = [threading.Thread(target=worker) for _ in range(a.c)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    dt = time.time() - t0
    print(f"run-id {run}")
    print(f"smtp: {ok[0]}/{a.n} accepted in {dt:.1f}s = {ok[0] / dt:.1f} msg/s over {a.c} sessions, {a.size} KB each")
    print(f"smtp: per message p50 {pct(lat, 50) * 1000:.0f} ms, p95 {pct(lat, 95) * 1000:.0f} ms, max {max(lat or [0]) * 1000:.0f} ms")
    for k, v in refused.items():
        print(f"smtp: refused x{v}: {k}")


def imap_run(a):
    pw = open(a.password_file).read().strip()
    ctx = ssl.create_default_context()
    if a.insecure:
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
    lock = threading.Lock()
    login, session, fails = [], [], {}
    stop = time.time() + a.seconds

    def worker():
        while time.time() < stop:
            t = time.time()
            try:
                c = imaplib.IMAP4_SSL(a.host, a.port, ssl_context=ctx, timeout=60)
                c.login(a.user, pw)
                tl = time.time() - t
                c.select("INBOX", readonly=True)
                typ, data = c.search(None, "ALL")
                ids = data[0].split()
                if ids:
                    c.fetch(ids[-1], "(RFC822.HEADER)")
                c.logout()
                with lock:
                    login.append(tl)
                    session.append(time.time() - t)
            except Exception as e:  # noqa: BLE001
                with lock:
                    k = str(e)[:70]
                    fails[k] = fails.get(k, 0) + 1
                time.sleep(0.5)

    t0 = time.time()
    threads = [threading.Thread(target=worker) for _ in range(a.c)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    dt = time.time() - t0
    n = len(session)
    print(f"imap: {n} sessions in {dt:.0f}s = {n / dt:.1f} sessions/s with {a.c} clients")
    print(f"imap: login p50 {pct(login, 50) * 1000:.0f} ms, p95 {pct(login, 95) * 1000:.0f} ms; "
          f"whole session p50 {pct(session, 50) * 1000:.0f} ms, p95 {pct(session, 95) * 1000:.0f} ms")
    if login:
        print(f"imap: login mean {statistics.mean(login) * 1000:.0f} ms")
    for k, v in fails.items():
        print(f"imap: failed x{v}: {k}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("smtp")
    s.add_argument("--host", required=True); s.add_argument("--port", type=int, default=25)
    s.add_argument("--to", required=True); s.add_argument("--from", default="loadtest@loadtest.invalid")
    s.add_argument("-n", type=int, default=300); s.add_argument("-c", type=int, default=10)
    s.add_argument("--size", type=int, default=10)
    i = sub.add_parser("imap")
    i.add_argument("--host", required=True); i.add_argument("--port", type=int, default=993)
    i.add_argument("--user", required=True); i.add_argument("--password-file", required=True)
    i.add_argument("-c", type=int, default=8); i.add_argument("--seconds", type=int, default=60)
    i.add_argument("--insecure", action="store_true", help="do not verify the certificate (testing by address)")
    a = p.parse_args()
    (smtp_run if a.cmd == "smtp" else imap_run)(a)


if __name__ == "__main__":
    sys.exit(main())
