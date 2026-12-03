#!/usr/bin/env python3
"""adf.py -- Atlassian Document Format to text, and Jira issue JSON to issue-shape.

Python 3.8+ standard library only. Used by trackers/jira/read-ticket.sh (#537).

  adf.py text                       ADF JSON on stdin -> plain text on stdout
  adf.py map <issue.json> <site> <custom-fields.json|-> <comments-page.json>...
                                    -> issue-shape JSON on stdout

ADF rules: paragraph, heading and codeBlock are blocks joined by a blank line;
bulletList items start `- `, orderedList items `1. `, `2. `, ...; a nested list
is indented two spaces; codeBlock is fenced with ``` (and the language);
hardBreak is a newline; mention is its display text; any other node gives the
text of its children, in order. A node with no text gives nothing.
Exit 0, 2 usage, 20 unreadable input.
"""
import json
import sys


def inline(node):
    """Text of a node's inline content (no block separators)."""
    if not isinstance(node, dict):
        return ""
    t = node.get("type")
    attrs = node.get("attrs") or {}
    if t == "text":
        return node.get("text") or ""
    if t == "hardBreak":
        return "\n"
    if t == "mention":
        return attrs.get("text") or ""
    if t in ("emoji",):
        return attrs.get("text") or attrs.get("shortName") or ""
    if t in ("inlineCard", "blockCard", "embedCard"):
        return attrs.get("url") or ""
    return "".join(inline(c) for c in node.get("content") or [])


def blocks(nodes):
    """Render a list of block nodes, separated by a blank line."""
    out = [render(n) for n in nodes or []]
    return "\n\n".join(o for o in out if o != "")


def list_text(node, ordered):
    lines = []
    start = (node.get("attrs") or {}).get("order") if ordered else None
    n = start if isinstance(start, int) else 1
    for item in node.get("content") or []:
        body = blocks_in_item(item)
        prefix = "%d. " % n if ordered else "- "
        n += 1
        parts = body.split("\n")
        lines.append(prefix + parts[0])
        for extra in parts[1:]:
            lines.append(("  " + extra) if extra else extra)
    return "\n".join(lines)


def blocks_in_item(item):
    """A listItem: its blocks, one per line (nested lists keep their own lines)."""
    out = [render(c) for c in item.get("content") or []]
    return "\n".join(o for o in out if o != "")


def render(node):
    if not isinstance(node, dict):
        return ""
    t = node.get("type")
    if t == "bulletList":
        return list_text(node, False)
    if t == "orderedList":
        return list_text(node, True)
    if t == "listItem":
        return blocks_in_item(node)
    if t == "codeBlock":
        lang = (node.get("attrs") or {}).get("language") or ""
        return "```%s\n%s\n```" % (lang, inline(node))
    if t == "tableRow":
        cells = [blocks(c.get("content")).replace("\n", " ") for c in node.get("content") or []]
        return " | ".join(cells)
    if t == "table":
        return "\n".join(r for r in (render(c) for c in node.get("content") or []) if r)
    if t in ("paragraph", "heading") or t in ("text", "hardBreak", "mention", "emoji",
                                              "inlineCard", "blockCard", "embedCard"):
        return inline(node)
    # doc and any other container (panel, blockquote, expand, ...): children in order.
    if node.get("content"):
        return blocks(node["content"])
    return inline(node)


def adf_to_text(doc):
    if doc is None:
        return ""
    if isinstance(doc, str):
        return doc
    return render(doc).strip("\n")


def value_text(v):
    """A custom field value as text: arrays joined by ', ', objects by value or name."""
    if v is None:
        return ""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return str(v)
    if isinstance(v, str):
        return v
    if isinstance(v, list):
        return ", ".join(t for t in (value_text(x) for x in v) if t != "")
    if isinstance(v, dict):
        if v.get("type") == "doc":
            return adf_to_text(v)
        for k in ("value", "name"):
            if isinstance(v.get(k), str):
                return v[k]
        return ""
    return ""


def account(person):
    return (person or {}).get("accountId") or ""


def issue_shape(issue, site, custom, pages):
    f = issue.get("fields") or {}
    key = issue.get("key") or ""
    rep, asg = account(f.get("reporter")), account(f.get("assignee"))
    comments = []
    for page in pages:
        for c in page.get("comments") or []:
            who = account(c.get("author"))
            role = "reporter" if who and who == rep else "assignee" if who and who == asg else "other"
            comments.append({"author_role": role, "created": c.get("created") or "",
                             "body": adf_to_text(c.get("body"))})
    links = []
    for link in f.get("issuelinks") or []:
        lt = link.get("type") or {}
        if link.get("outwardIssue"):
            links.append({"type": lt.get("outward") or lt.get("name") or "",
                          "key": link["outwardIssue"].get("key") or ""})
        elif link.get("inwardIssue"):
            links.append({"type": lt.get("inward") or lt.get("name") or "",
                          "key": link["inwardIssue"].get("key") or ""})
    return {
        "key": key,
        "title": f.get("summary") or "",
        "description": adf_to_text(f.get("description")),
        "status": (f.get("status") or {}).get("name") or "",
        "labels": [x for x in f.get("labels") or [] if isinstance(x, str)],
        "fields": {name: value_text(f.get(fid)) for fid, name in custom.items()},
        "comments": comments,
        "subtasks": [{"key": s.get("key") or "",
                      "title": (s.get("fields") or {}).get("summary") or "",
                      "status": ((s.get("fields") or {}).get("status") or {}).get("name") or ""}
                     for s in f.get("subtasks") or []],
        "links": links,
        "source": {"tracker": "jira", "url": "%s/browse/%s" % (site.rstrip("/"), key)},
    }


def load(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def main(argv):
    if len(argv) >= 1 and argv[0] == "text" and len(argv) == 1:
        try:
            doc = json.load(sys.stdin)
        except ValueError as e:
            sys.stderr.write("adf: unreadable input: %s\n" % e)
            return 20
        sys.stdout.write(adf_to_text(doc) + "\n")
        return 0
    if len(argv) >= 4 and argv[0] == "map":
        try:
            issue = load(argv[1])
            custom = {} if argv[3] == "-" else load(argv[3])
            pages = [load(p) for p in argv[4:]]
            if not isinstance(issue, dict) or not isinstance(custom, dict):
                raise ValueError("issue and custom fields must be JSON objects")
            shape = issue_shape(issue, argv[2], {k: v for k, v in custom.items() if isinstance(v, str)},
                                [p for p in pages if isinstance(p, dict)])
        except (OSError, ValueError) as e:
            sys.stderr.write("adf: cannot map the issue: %s\n" % e)
            return 20
        json.dump(shape, sys.stdout, ensure_ascii=False)
        sys.stdout.write("\n")
        return 0
    sys.stderr.write("usage: adf.py text | adf.py map <issue.json> <site> <custom-fields.json|-> <comments.json>...\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
