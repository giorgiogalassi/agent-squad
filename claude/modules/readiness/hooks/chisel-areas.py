#!/usr/bin/env python3
"""chisel-areas.py -- the Chisel area-label taxonomy (chisel.areas in chisel-config.json).

Usage: chisel-areas.py check-config --config <chisel-config.json>

Verbs:
  check-config  validate the chisel.areas block of one config file.

Stdout (SCRIPT_CONTRACT.md): KEY=value lines only. check-config emits
OUTCOME=unchanged, CHANGED=no, AREAS=<n> and MAX_PER_ISSUE=<n>.
Exit 0 valid (an absent block or empty items means the feature is off, AREAS=0),
10 refused (stderr: one line per refusal naming the field and the value),
2 usage, 20 environment (the config cannot be read or parsed).

Python 3.8+ standard library only. The reading and validation helpers
(load_config, areas_block, validate_areas) are plain functions so other verbs
of this script can reuse them.
"""

import argparse
import json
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


def build_parser():
    parser = argparse.ArgumentParser(prog="chisel-areas.py")
    sub = parser.add_subparsers(dest="verb")
    check = sub.add_parser("check-config", help="validate chisel.areas in a config file")
    check.add_argument("--config", required=True)
    check.set_defaults(func=cmd_check_config)
    return parser


def main(argv):
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return 0 if exc.code in (0, None) else 2
    if not getattr(args, "func", None):
        sys.stderr.write("chisel-areas: a verb is required (check-config)\n")
        return 2
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
