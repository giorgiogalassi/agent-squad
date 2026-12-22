#!/usr/bin/env python3
"""squad-validate.py -- validate a JSON document against a contract schema.

Usage: squad-validate.py --schema issue-shape|readiness-result|draft|areas --file <path>

Schemas live in claude/core/schemas/<name>.schema.json. Python 3.8+ standard
library only; no jsonschema. Supported subset: type (string, integer, boolean,
object, array), required, properties, items, enum, and additionalProperties
as either false or a schema (the map form, e.g. {"type": "string"}).

Stdout (SCRIPT_CONTRACT.md): OUTCOME=valid|invalid and, when invalid,
ERROR_PATH=<path in $.a[0].b form> (a missing required key reports the path
of the missing key; a wrong type or enum value reports that value's path).
Exit 0 valid, 10 invalid, 2 usage, 20 unreadable schema or document. A schema
using an unsupported type exits 20 with REASON=unsupported-schema on stdout.
"""

import json
import os
import sys

SCHEMAS = ("issue-shape", "readiness-result", "draft", "areas")
TYPES = {
    "string": lambda v: isinstance(v, str),
    "integer": lambda v: isinstance(v, int) and not isinstance(v, bool),
    "boolean": lambda v: isinstance(v, bool),
    "object": lambda v: isinstance(v, dict),
    "array": lambda v: isinstance(v, list),
}


class UnsupportedSchema(Exception):
    """The schema uses a construct this validator does not implement."""


def check(value, schema, path):
    """-> the path of the first violation, or None when value conforms."""
    t = schema.get("type")
    if t is not None and (not isinstance(t, str) or t not in TYPES):
        raise UnsupportedSchema(repr(t))
    if t is not None and not TYPES[t](value):
        return path
    if "enum" in schema and value not in schema["enum"]:
        return path
    if isinstance(value, dict):
        for key in schema.get("required", []):
            if key not in value:
                return "%s.%s" % (path, key)
        props = schema.get("properties", {})
        extra = schema.get("additionalProperties")
        for key in value:
            if key in props:
                continue
            if extra is False:
                return "%s.%s" % (path, key)
            if isinstance(extra, dict):
                bad = check(value[key], extra, "%s.%s" % (path, key))
                if bad:
                    return bad
        for key, sub in props.items():
            if key in value:
                bad = check(value[key], sub, "%s.%s" % (path, key))
                if bad:
                    return bad
    if isinstance(value, list) and "items" in schema:
        for i, item in enumerate(value):
            bad = check(item, schema["items"], "%s[%d]" % (path, i))
            if bad:
                return bad
    return None


def usage(msg):
    sys.stderr.write("squad-validate: %s\n" % msg)
    sys.stderr.write("usage: squad-validate.py --schema issue-shape|readiness-result|draft|areas --file <path>\n")
    return 2


def main(argv):
    args = {}
    i = 0
    while i < len(argv):
        if argv[i] in ("--schema", "--file") and i + 1 < len(argv):
            args[argv[i][2:]] = argv[i + 1]
            i += 2
        else:
            return usage("unknown or incomplete argument: %s" % argv[i])
    if "schema" not in args or "file" not in args:
        return usage("--schema and --file are required")
    if args["schema"] not in SCHEMAS:
        return usage("unknown schema: %s" % args["schema"])
    schema_path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                               "..", "schemas", args["schema"] + ".schema.json")
    try:
        with open(schema_path, encoding="utf-8") as f:
            schema = json.load(f)
        with open(args["file"], encoding="utf-8") as f:
            doc = json.load(f)
    except (OSError, ValueError) as e:
        sys.stderr.write("squad-validate: cannot read input: %s\n" % e)
        return 20
    try:
        bad = check(doc, schema, "$")
    except UnsupportedSchema as e:
        print("REASON=unsupported-schema")
        sys.stderr.write("squad-validate: unsupported schema type: %s\n" % e)
        return 20
    if bad is None:
        print("OUTCOME=valid")
        return 0
    print("OUTCOME=invalid")
    print("ERROR_PATH=%s" % bad)
    sys.stderr.write("squad-validate: invalid at %s\n" % bad)
    return 10


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
