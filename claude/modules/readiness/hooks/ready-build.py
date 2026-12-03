#!/usr/bin/env python3
"""ready-build.py -- helper of ready.sh write (Readiness module, #538).

Usage:
  ready-build.py body --clarifications <file> --result <json> --out <file>
  ready-build.py assemble --result <json> --body <file> --lint <file> [--lint <file>]
                          --patch-md <file> [--challenge <file>]

body: checks the clarifications section the skill drafted and writes it, without
  the squad:readiness markers, to --out. A result with no blocker and no guess
  needs none: --out is then empty. Otherwise the text must hold the line
  `## Proposed clarifications` and at least one `- ` statement, else exit 10.
assemble: fills `patch` (one append op on description, the body wrapped in the
  markers; empty when --body is empty) and `ste_findings` (parsed from the
  ste-lint outputs) into the result JSON and renders --patch-md; --challenge text
  goes under `## Challenge`.
Python 3.8+ standard library only. Exit 0 ok, 10 bad clarifications, 2 usage, 20 I/O.
"""
import json
import re
import sys

OPEN, CLOSE = "<!-- squad:readiness -->", "<!-- /squad:readiness -->"
HEADING = "## Proposed clarifications"


def die(code, msg):
    sys.stderr.write(msg + "\n")
    sys.exit(code)


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except OSError as e:
        die(20, "cannot read %s: %s" % (path, e))


def write(path, text):
    try:
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
    except OSError as e:
        die(20, "cannot write %s: %s" % (path, e))


def parse_args(argv):
    opts = {}
    i = 0
    while i < len(argv):
        a = argv[i]
        if not a.startswith("--") or i + 1 >= len(argv):
            die(2, "bad argument: %s" % a)
        opts.setdefault(a, []).append(argv[i + 1])
        i += 2
    return opts


def one(opts, name):
    if name not in opts:
        die(2, "%s is required" % name)
    return opts[name][0]


def body(opts):
    doc = json.loads(read(one(opts, "--result")))
    counts = doc["counts"]
    text = read(one(opts, "--clarifications"))
    lines = [l for l in text.splitlines() if l.strip() not in (OPEN, CLOSE)]
    text = "\n".join(lines).strip("\n")
    if counts["blockers"] + counts["guesses"] == 0:
        write(one(opts, "--out"), "")
        return
    if HEADING not in [l.strip() for l in lines]:
        die(10, "clarifications lack the line '%s'" % HEADING)
    if not any(l.lstrip().startswith("- ") for l in lines):
        die(10, "clarifications hold no '- ' statement")
    write(one(opts, "--out"), text + "\n")


def unesc(value):
    return value.replace("\\\\", "\\")


def parse_findings(text):
    out = []
    for line in text.splitlines():
        if not line.startswith("FINDING="):
            continue
        rule, _, rest = line[len("FINDING="):].partition("|")
        num, _, rest = rest.partition("|")
        sentence, _, suggestion = rest.rpartition("|")
        try:
            n = int(num)
        except ValueError:
            continue
        out.append({"rule": rule, "line": n, "sentence": unesc(sentence), "suggestion": unesc(suggestion)})
    return out


def demote(text):
    """Push every Markdown heading one level down (max level 6); fenced code stays as it is."""
    out, fence = [], None
    for line in text.splitlines():
        stripped = line.lstrip()
        marker = stripped[:3] if stripped[:3] in ("```", "~~~") else None
        if marker and fence is None:
            fence = marker
        elif marker and marker == fence:
            fence = None
        elif fence is None and re.match(r"^ {0,3}#{1,5}(\s|$)", line):
            line = "#" + line.lstrip(" ")
        out.append(line)
    return "\n".join(out)


def assemble(opts):
    rpath = one(opts, "--result")
    doc = json.loads(read(rpath))
    text = read(one(opts, "--body")).strip("\n")
    value = "%s\n%s\n%s" % (OPEN, text, CLOSE) if text else ""
    doc["patch"] = [{"op": "append", "path": "description", "value": value}] if value else []
    findings = []
    for p in opts.get("--lint", []):
        findings.extend(parse_findings(read(p)))
    doc["ste_findings"] = findings
    write(rpath, json.dumps(doc, indent=2, ensure_ascii=False) + "\n")

    md = ["# Patch for %s" % doc["ticket_key"], "", "Verdict: %s" % doc["verdict"], ""]
    if value:
        md += ["op: append", "path: description", "", value]
    else:
        md += ["No patch: no blocker and no guess to clarify."]
    if "--challenge" in opts:
        md += ["", "## Challenge", "", demote(read(opts["--challenge"][0]).strip("\n"))]
    write(one(opts, "--patch-md"), "\n".join(md).rstrip("\n") + "\n")


def main(argv):
    if not argv or argv[0] not in ("body", "assemble"):
        die(2, "usage: ready-build.py body|assemble ... (see the header)")
    opts = parse_args(argv[1:])
    try:
        (body if argv[0] == "body" else assemble)(opts)
    except (ValueError, KeyError) as e:
        die(20, "bad input: %s" % e)


main(sys.argv[1:])
