#!/usr/bin/env python3
"""patch-apply.py -- apply readiness patch ops to an issue-shape JSON (#539).

Usage: patch-apply.py --ticket <issue-shape file> --patch <result file> --out <file>

The patch is the `patch` array of a readiness-result file; ops apply in order.
Legal paths: `description`, `title`, `fields.<name>` (never `labels`).
  set       replaces the value at the path.
  append    only on `description`. A value holding a marked section
            (<!-- squad:readiness --> ... <!-- /squad:readiness -->) replaces the
            section already in the description, else is appended after a blank line.
  add_item  only on `fields.<name>`: appends the value as a new line; a missing
            field is created.
Stdout KEY=value: OUTCOME=applied and OPS=<n>; on exit 10 REASON= and OP=<index>.
Exit 0 applied; 2 usage; 10 illegal patch (unknown op, illegal path, op not legal
on that path), nothing written; 20 unreadable input or unwritable --out.
Python 3.8+ standard library only. Nothing is written unless every op is legal.
"""
import json
import os
import re
import sys

OPEN, CLOSE = "<!-- squad:readiness -->", "<!-- /squad:readiness -->"
FIELD_RE = re.compile(r"^fields\.[^\s.]+$")


def emit(key, val):
    sys.stdout.write("%s=%s\n" % (key, val))


def die(code, reason=None, op=None, msg=""):
    if reason:
        emit("REASON", reason)
    if op is not None:
        emit("OP", op)
    if msg:
        sys.stderr.write("patch-apply: %s\n" % msg)
    sys.exit(code)


def section_of(text):
    """The marked section inside text (markers included), or None."""
    a = text.find(OPEN)
    if a < 0:
        return None
    b = text.find(CLOSE, a + len(OPEN))
    if b < 0:
        return None
    return text[a:b + len(CLOSE)]


def do_append(desc, value):
    new = section_of(value)
    old = section_of(desc)
    if new is not None and old is not None:
        return desc.replace(old, new, 1)
    if not desc.strip():
        return value
    return desc.rstrip("\n") + "\n\n" + value


def apply_ops(ticket, ops):
    for i, op in enumerate(ops):
        if not isinstance(op, dict) or not all(isinstance(op.get(k), str) for k in ("op", "path", "value")):
            die(10, "illegal-op", i, "op %d is not an op/path/value object" % i)
        kind, path, value = op["op"], op["path"], op["value"]
        if kind not in ("set", "append", "add_item"):
            die(10, "illegal-op", i, "op %d: unknown op '%s'" % (i, kind))
        if path not in ("description", "title") and not FIELD_RE.match(path):
            die(10, "illegal-path", i, "op %d: illegal path '%s'" % (i, path))
        if kind == "append" and path != "description":
            die(10, "illegal-op", i, "op %d: append is legal on description only" % i)
        if kind == "add_item" and not path.startswith("fields."):
            die(10, "illegal-op", i, "op %d: add_item is legal on fields.<name> only" % i)
        if path.startswith("fields."):
            name = path[len("fields."):]
            fields = ticket.setdefault("fields", {})
            cur = fields.get(name, "")
            if kind == "set":
                fields[name] = value
            else:
                fields[name] = value if not cur else cur.rstrip("\n") + "\n" + value
        elif kind == "set":
            ticket[path] = value
        else:
            ticket["description"] = do_append(ticket.get("description", ""), value)
    return ticket


def main(argv):
    args = {}
    i = 0
    while i < len(argv):
        if argv[i] in ("--ticket", "--patch", "--out") and i + 1 < len(argv):
            args[argv[i]] = argv[i + 1]
            i += 2
        else:
            die(2, msg="usage: patch-apply.py --ticket <file> --patch <result file> --out <file>")
    if len(args) != 3:
        die(2, msg="usage: patch-apply.py --ticket <file> --patch <result file> --out <file>")
    try:
        with open(args["--ticket"], encoding="utf-8") as f:
            ticket = json.load(f)
        with open(args["--patch"], encoding="utf-8") as f:
            result = json.load(f)
    except (OSError, ValueError) as e:
        die(20, "unreadable-input", msg="cannot read input: %s" % e)
    ops = result.get("patch") if isinstance(result, dict) else None
    if not isinstance(ticket, dict) or not isinstance(ops, list):
        die(20, "unreadable-input", msg="ticket is not an object or the result has no patch array")
    ticket = apply_ops(ticket, ops)
    tmp = args["--out"] + ".tmp.%d" % os.getpid()
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(ticket, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.replace(tmp, args["--out"])
    except OSError as e:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        die(20, "write-failed", msg="cannot write %s: %s" % (args["--out"], e))
    emit("OUTCOME", "applied")
    emit("OPS", len(ops))


if __name__ == "__main__":
    main(sys.argv[1:])
