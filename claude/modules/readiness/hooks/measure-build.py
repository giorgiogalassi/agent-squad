#!/usr/bin/env python3
"""measure-build.py -- helper of ready.sh measure-write (Readiness module, #540).

Usage: measure-build.py --key <key> --date <YYYY-MM-DD> --counts <file> --out <file>

--counts holds 6 lines `<variant> <guesses> <blockers> <inferred>`, three with
variant `raw` and three with `patched`, in run order. Writes the measure record:
schema_version 0, ticket_key, date, runs {raw, patched: [{guesses, blockers,
inferred}]}, median and range per variant for guesses, blockers and total
(guesses + blockers; range is [min, max]). A median of three values is the middle
one; an even count averages the two middle ones (an integer when whole).
Python 3.8+ standard library only. Exit 0 ok, 2 usage or bad counts, 20 I/O.
"""
import json
import sys

FIELDS = ("guesses", "blockers", "total")


def die(code, msg):
    sys.stderr.write("measure-build: %s\n" % msg)
    sys.exit(code)


def median(values):
    s = sorted(values)
    n = len(s)
    if n % 2:
        return s[n // 2]
    m = (s[n // 2 - 1] + s[n // 2]) / 2.0
    return int(m) if m == int(m) else m


def main(argv):
    opts = {}
    i = 0
    while i < len(argv):
        if argv[i] in ("--key", "--date", "--counts", "--out") and i + 1 < len(argv):
            opts[argv[i]] = argv[i + 1]
            i += 2
        else:
            die(2, "usage: measure-build.py --key <k> --date <d> --counts <f> --out <f>")
    if len(opts) != 4:
        die(2, "--key, --date, --counts and --out are required")
    runs = {"raw": [], "patched": []}
    try:
        with open(opts["--counts"], encoding="utf-8") as f:
            for line in f:
                parts = line.split()
                if not parts:
                    continue
                if len(parts) != 4 or parts[0] not in runs:
                    die(2, "bad counts line: %r" % line.strip())
                g, b, inf = (int(p) for p in parts[1:])
                runs[parts[0]].append({"guesses": g, "blockers": b, "inferred": inf})
    except (OSError, ValueError) as e:
        die(20, "cannot read counts: %s" % e)
    if len(runs["raw"]) != 3 or len(runs["patched"]) != 3:
        die(2, "need 3 raw and 3 patched runs")
    med, rng = {}, {}
    for variant, items in runs.items():
        series = {
            "guesses": [r["guesses"] for r in items],
            "blockers": [r["blockers"] for r in items],
            "total": [r["guesses"] + r["blockers"] for r in items],
        }
        med[variant] = {k: median(series[k]) for k in FIELDS}
        rng[variant] = {k: [min(series[k]), max(series[k])] for k in FIELDS}
    doc = {"schema_version": 0, "ticket_key": opts["--key"], "date": opts["--date"],
           "runs": runs, "median": med, "range": rng}
    try:
        with open(opts["--out"], "w", encoding="utf-8") as f:
            f.write(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
    except OSError as e:
        die(20, "cannot write %s: %s" % (opts["--out"], e))
    sys.stdout.write("%d %d\n" % (med["raw"]["total"], med["patched"]["total"]))


main(sys.argv[1:])
