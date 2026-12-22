#!/usr/bin/env python3
"""chisel-areas.py -- the Chisel area-label taxonomy (chisel.areas in chisel-config.json).

Usage: chisel-areas.py check-config --config <chisel-config.json>
       chisel-areas.py check-drafts --config <file> --batch-dir <dir> [--out <dir>]

Verbs:
  check-config  validate the chisel.areas block of one config file.
  check-drafts  run the check-config checks, then validate the `Area:` line of every
                D*.json draft in the batch dir that created.json does not list, and write
                <Dn>.areas (one full label per line, empty for `none`) and labels.tsv
                (label TAB color TAB description) to --out (default: the batch dir).
                Grammar: `Area: <name>[, <name>]` or `Area: none` on the line right after
                `Kind:`; a name matches [a-z0-9][a-z0-9-]*, a full `area:<name>` is
                normalised; no duplicates, at most max_per_issue, `none` stands alone.
                A draft with no `Kind:` line needs no `Area:` line. Every draft is
                validated before any file is written. Emits OUTCOME=applied|unchanged,
                CHANGED=yes|no, DRAFTS_CHECKED, DRAFTS_NONE and LABELS (counts); exit 10
                names the draft key and the value. Areas off: exit 0, nothing written.

Stdout (SCRIPT_CONTRACT.md): KEY=value lines only. check-config emits
OUTCOME=unchanged, CHANGED=no, AREAS=<n> and MAX_PER_ISSUE=<n>.
Exit 0 valid (an absent block or empty items means the feature is off, AREAS=0),
10 refused (stderr: one line per refusal naming the field and the value),
2 usage, 20 environment (the config cannot be read or parsed).

Exit codes of check-drafts: 0 ok, 2 usage (missing batch dir), 10 refused, 20 environment.

Python 3.8+ standard library only. The reading and validation helpers
(load_config, areas_block, validate_areas) are plain functions so other verbs
of this script can reuse them.
"""

import argparse
import glob
import json
import os
import re
import sys

PREFIX = "area:"
DEFAULT_MAX_PER_ISSUE = 2
DESCRIPTION_MAX = 100
# Names that drive plugin version bumps (scripts/plugin-version-bump.sh): an
# area label must never equal one, so an area can never bump a version.
RESERVED_LABELS = {"bug", "enhancement", "breaking-change"}
AREAS_KEYS = {"max_per_issue", "items"}
AREA_ITEM_KEYS = {"label", "title", "description", "apply_when", "why", "color"}
REQUIRED_ITEM_KEYS = ("label", "title", "description", "apply_when")
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
KIND_RE = re.compile(r"^\s*Kind:", re.I)
AREA_RE = re.compile(r"^\s*Area:(.*)$", re.I)
DEFAULT_COLOR = "ededed"
COLOR_RE = re.compile(r"^[0-9a-fA-F]{6}$")


class ConfigError(Exception):
    """The config file cannot be read or is not JSON (exit 20)."""


def load_config(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as exc:
        raise ConfigError("cannot read config %s: %s" % (path, exc))


def areas_block(config):
    """-> the chisel.areas value, or None when the block is absent."""
    chisel = config.get("chisel") if isinstance(config, dict) else None
    if not isinstance(chisel, dict):
        return None
    return chisel.get("areas")


def configured_labels(config):
    """-> lower-cased review_label and state_labels values the config sets."""
    chisel = config.get("chisel") if isinstance(config, dict) else None
    if not isinstance(chisel, dict):
        return set()
    names = set()
    review = chisel.get("review_label")
    if isinstance(review, str) and review:
        names.add(review.lower())
    state = chisel.get("state_labels")
    if isinstance(state, dict):
        names.update(v.lower() for v in state.values() if isinstance(v, str) and v)
    return names


def max_per_issue(block):
    value = block.get("max_per_issue", DEFAULT_MAX_PER_ISSUE) if isinstance(block, dict) else DEFAULT_MAX_PER_ISSUE
    return value


def validate_areas(config):
    """-> list of refusal strings (field and value named); empty when valid."""
    block = areas_block(config)
    chisel = config.get("chisel") if isinstance(config, dict) else None
    if block is None and not (isinstance(chisel, dict) and "areas" in chisel):
        return []  # absent key: the feature is off
    errors = []
    if not isinstance(block, dict):
        return ["chisel.areas: expected an object, got %r" % (block,)]
    for key in block:
        if key not in AREAS_KEYS:
            errors.append("chisel.areas.%s: unknown key" % key)
    if "max_per_issue" in block:
        mpi = block["max_per_issue"]
        if isinstance(mpi, bool) or not isinstance(mpi, int) or mpi < 1:
            errors.append("chisel.areas.max_per_issue: expected an integer >= 1, got %r" % (mpi,))
    items = block.get("items", [])
    if not isinstance(items, list):
        errors.append("chisel.areas.items: expected an array, got %r" % (items,))
        return errors
    reserved = RESERVED_LABELS | configured_labels(config)
    seen = {}
    for i, item in enumerate(items):
        where = "chisel.areas.items[%d]" % i
        if not isinstance(item, dict):
            errors.append("%s: expected an object, got %r" % (where, item))
            continue
        for key in item:
            if key not in AREA_ITEM_KEYS:
                errors.append("%s.%s: unknown key" % (where, key))
        for key in REQUIRED_ITEM_KEYS:
            value = item.get(key)
            if not isinstance(value, str) or not value.strip():
                errors.append("%s.%s: missing or empty, got %r" % (where, key, value))
        for key in ("why", "color"):
            if key in item and not isinstance(item[key], str):
                errors.append("%s.%s: expected a string, got %r" % (where, key, item[key]))
        label = item.get("label")
        if isinstance(label, str) and label.strip():
            low = label.lower()
            if label != label.strip() or re.search(r"\s", label):
                errors.append("%s.label: must not contain whitespace, got %r" % (where, label))
            if not low.startswith(PREFIX) or len(low) == len(PREFIX):
                errors.append("%s.label: must start with '%s' and name an area, got %r" % (where, PREFIX, label))
            if low in reserved:
                errors.append("%s.label: reserved label name, got %r" % (where, label))
            if low in seen:
                errors.append("%s.label: duplicate of items[%d], got %r" % (where, seen[low], label))
            else:
                seen[low] = i
        color = item.get("color")
        if isinstance(color, str) and not COLOR_RE.match(color):
            errors.append("%s.color: expected 6 hex digits without '#', got %r" % (where, color))
        desc = item.get("description")
        if isinstance(desc, str) and len(desc) > DESCRIPTION_MAX:
            errors.append("%s.description: %d characters, limit %d, got %r" % (where, len(desc), DESCRIPTION_MAX, desc))
    return errors


def cmd_check_config(args):
    try:
        config = load_config(args.config)
    except ConfigError as exc:
        sys.stderr.write("chisel-areas: %s\n" % exc)
        return 20
    errors = validate_areas(config)
    if errors:
        for line in errors:
            sys.stderr.write("chisel-areas: %s\n" % line)
        return 10
    block = areas_block(config)
    items = block.get("items", []) if isinstance(block, dict) else []
    print("OUTCOME=unchanged")
    print("CHANGED=no")
    print("AREAS=%d" % len(items))
    print("MAX_PER_ISSUE=%d" % max_per_issue(block))
    return 0


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def parse_area_line(description, mpi, known):
    """-> (status, names, errors) for one draft description.

    status is 'skip' (no Kind: line, nothing to check) or 'checked'; names is the
    list of short names ([] for none); errors are refusal strings without the draft key.
    """
    lines = description.splitlines() if isinstance(description, str) else []
    kind = next((i for i, ln in enumerate(lines) if KIND_RE.match(ln)), None)
    if kind is None:
        return "skip", [], []
    m = AREA_RE.match(lines[kind + 1]) if kind + 1 < len(lines) else None
    if not m:
        return "checked", [], ["missing `Area:` line right after `Kind:` (Area: <name>[, <name>] or Area: none)"]
    raw = m.group(1).strip()
    parts = [p.strip() for p in raw.split(",")]
    names = []
    for p in parts:
        names.append(p[len(PREFIX):] if p.startswith(PREFIX) else p)
    errors = []
    bad = [n for n in names if not NAME_RE.match(n)]
    if bad:
        errors.append("invalid area name %r in `Area: %s` (lowercase [a-z0-9][a-z0-9-]*, comma-separated)" % (bad[0], raw))
        return "checked", [], errors
    if "none" in names:
        if len(names) > 1:
            errors.append("`none` must stand alone, got `Area: %s`" % raw)
        return "checked", [], errors
    dup = sorted({n for n in names if names.count(n) > 1})
    if dup:
        errors.append("duplicate area %r in `Area: %s`" % (dup[0], raw))
    unknown = [n for n in names if n not in known]
    if unknown:
        errors.append("unknown area %r in `Area: %s`" % (unknown[0], raw))
    if len(names) > mpi:
        errors.append("%d areas in `Area: %s`, max_per_issue is %d" % (len(names), raw, mpi))
    return "checked", names, errors


def cmd_check_drafts(args):
    try:
        config = load_config(args.config)
    except ConfigError as exc:
        sys.stderr.write("chisel-areas: %s\n" % exc)
        return 20
    errors = validate_areas(config)
    if errors:
        for line in errors:
            sys.stderr.write("chisel-areas: %s\n" % line)
        return 10
    block = areas_block(config)
    items = block.get("items", []) if isinstance(block, dict) else []

    def emit(checked, none, labels, applied):
        print("OUTCOME=%s" % ("applied" if applied else "unchanged"))
        print("CHANGED=%s" % ("yes" if applied else "no"))
        print("DRAFTS_CHECKED=%d" % checked)
        print("DRAFTS_NONE=%d" % none)
        print("LABELS=%d" % labels)

    if not items:
        emit(0, 0, 0, False)
        return 0
    if not os.path.isdir(args.batch_dir):
        sys.stderr.write("chisel-areas: batch dir not found: %s\n" % args.batch_dir)
        return 2
    created = {}
    cpath = os.path.join(args.batch_dir, "created.json")
    if os.path.exists(cpath):
        try:
            rec = read_json(cpath)
            created = rec.get("created", {}) if isinstance(rec, dict) else {}
        except (OSError, ValueError) as exc:
            sys.stderr.write("chisel-areas: cannot read %s: %s\n" % (cpath, exc))
            return 20
        if not isinstance(created, dict):
            created = {}
    mpi = max_per_issue(block)
    by_name = {}
    for item in items:
        by_name[item["label"].lower()[len(PREFIX):]] = item
    known = set(by_name)
    refusals = []
    results = []  # (stem, names)
    for path in sorted(glob.glob(os.path.join(args.batch_dir, "D*.json"))):
        stem = os.path.basename(path)[:-len(".json")]
        if stem.endswith(".readiness") or not re.match(r"^D[0-9]+$", stem):
            continue
        if stem in created:
            continue  # already created: an unreadable draft must not block a resume
        try:
            draft = read_json(path)
        except (OSError, ValueError) as exc:
            refusals.append("%s: cannot read draft: %s" % (stem, exc))
            continue
        key = draft.get("key", stem) if isinstance(draft, dict) else stem
        if stem in created or key in created:
            continue
        desc = draft.get("description") if isinstance(draft, dict) else None
        status, names, errs = parse_area_line(desc, mpi, known)
        if status == "skip":
            continue
        for e in errs:
            refusals.append("%s: %s" % (key, e))
        results.append((stem, names))
    if refusals:
        for line in refusals:
            sys.stderr.write("chisel-areas: %s\n" % line)
        return 10
    if not results:
        emit(0, 0, 0, False)
        return 0
    out = args.out or args.batch_dir
    used = set()
    none = 0
    try:
        os.makedirs(out, exist_ok=True)
        for stem, names in results:
            if not names:
                none += 1
            used.update(names)
            with open(os.path.join(out, stem + ".areas"), "w", encoding="utf-8") as f:
                f.write("".join("%s%s\n" % (PREFIX, n) for n in names))
        rows = []
        for item in items:
            name = item["label"].lower()[len(PREFIX):]
            if name in used:
                desc = " ".join(item["description"].split())
                rows.append("%s\t%s\t%s\n" % (item["label"].lower(), item.get("color") or DEFAULT_COLOR, desc))
        with open(os.path.join(out, "labels.tsv"), "w", encoding="utf-8") as f:
            f.write("".join(rows))
    except OSError as exc:
        sys.stderr.write("chisel-areas: cannot write output: %s\n" % exc)
        return 20
    emit(len(results), none, len(rows), True)
    return 0


def build_parser():
    parser = argparse.ArgumentParser(prog="chisel-areas.py")
    sub = parser.add_subparsers(dest="verb")
    check = sub.add_parser("check-config", help="validate chisel.areas in a config file")
    check.add_argument("--config", required=True)
    check.set_defaults(func=cmd_check_config)
    drafts = sub.add_parser("check-drafts", help="validate Area lines of the batch drafts and derive labels")
    drafts.add_argument("--config", required=True)
    drafts.add_argument("--batch-dir", required=True)
    drafts.add_argument("--out")
    drafts.set_defaults(func=cmd_check_drafts)
    return parser


def main(argv):
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return 0 if exc.code in (0, None) else 2
    if not getattr(args, "func", None):
        sys.stderr.write("chisel-areas: a verb is required (check-config, check-drafts)\n")
        return 2
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
