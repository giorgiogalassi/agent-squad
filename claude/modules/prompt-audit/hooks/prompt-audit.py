#!/usr/bin/env python3
"""prompt-audit.py -- prompt cost audit, one script with verbs.

Verb `load`: classify each prompt file of a plugin (always loaded, preloaded,
per invocation, per invocation x Ralph) and print its estimated tokens.

  prompt-audit.py load --plugin-root <dir> [--config <load-classes.json>]
                       [--budget <prompt-budget.json>]

Stdout: only KEY=value lines (FILE, CTX, CLASS_TOTAL, ALWAYS_LOADED,
RALPH_WEIGHTED, UNMEASURED, OUTCOME). Exit 0 ok, 2 usage, 20 unreadable
plugin.json, config or budget. The estimate is characters / chars_per_token
and needs no network. Python 3.8+ standard library only.

Verb `dups`: find near-duplicate sentences (Jaccard on word shingles) in the
prompt files `load` reports, and class each pair. It never edits a file.

  prompt-audit.py dups --plugin-root <dir> [--config <load-classes.json>]
                       [--budget <prompt-budget.json>]

Stdout: DUP=<waste|drift|intentional>|<path:line>|<path:line>|<similarity>,
IGNORED_ANNOTATION=<path:line>, DUPS=<n>, OUTCOME=ok. Exit 0 ok, 2 usage,
20 unreadable input or `load` exit 20.
"""

import subprocess

import json
import math
import os
import re
import sys

CLASSES = ("always", "preloaded", "invocation", "ralph")


class Unreadable(Exception):
    pass


def usage(msg):
    sys.stderr.write("prompt-audit.py: %s\n" % msg)
    sys.stderr.write("usage: prompt-audit.py <load|dups> --plugin-root <dir> [--config <file>] [--budget <file>]\n")
    sys.exit(2)


def read_json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError) as exc:
        raise Unreadable("%s: %s" % (path, exc))
    if not isinstance(data, dict):
        raise Unreadable("%s: expected a JSON object" % path)
    return data


def read_text(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise Unreadable("%s: %s" % (path, exc))


def estimate(chars, chars_per_token):
    return int(math.ceil(chars / float(chars_per_token)))


def split_frontmatter(text):
    """Return (frontmatter lines, body). No frontmatter: ([], text)."""
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        return [], text
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            return lines[1:i], "\n".join(lines[i + 1:])
    return [], text


def parse_frontmatter(lines):
    """Minimal YAML: scalars, folded/literal blocks, block and inline lists."""
    out = {}
    i = 0
    key_re = re.compile(r"^([A-Za-z_][A-Za-z0-9_-]*):\s*(.*)$")
    while i < len(lines):
        m = key_re.match(lines[i])
        if not m:
            i += 1
            continue
        key, val = m.group(1), m.group(2).strip()
        i += 1
        block = []
        while i < len(lines) and (lines[i].startswith((" ", "\t", "-")) or not lines[i].strip()):
            block.append(lines[i])
            i += 1
        if val in (">", "|", ">-", "|-", ">+", "|+"):
            parts = [b.strip() for b in block]
            joiner = "\n" if val.startswith("|") else " "
            out[key] = joiner.join(p for p in parts if p).strip()
        elif val == "":
            items = [b.strip()[1:].strip() for b in block if b.strip().startswith("-")]
            if items:
                out[key] = [x.strip("'\"") for x in items]
            else:
                out[key] = " ".join(b.strip() for b in block if b.strip())
        elif val.startswith("[") and val.endswith("]"):
            out[key] = [x.strip().strip("'\"") for x in val[1:-1].split(",") if x.strip()]
        else:
            out[key] = val.strip("'\"")
    return out


def as_list(value):
    if value is None or value == "":
        return []
    if isinstance(value, list):
        return value
    return [x.strip() for x in str(value).split(",") if x.strip()]


class Prompt(object):
    def __init__(self, kind, rel, meta, body):
        self.kind = kind
        self.rel = rel
        self.meta = meta
        self.body = body
        self.name = str(meta.get("name") or os.path.splitext(os.path.basename(rel))[0])


def load_prompt(root, rel, kind):
    meta_lines, body = split_frontmatter(read_text(os.path.join(root, rel)))
    return Prompt(kind, rel, parse_frontmatter(meta_lines), body)


def expand_skill_entry(root, entry):
    """A skills entry is a dir of skill dirs, or one skill dir."""
    full = os.path.normpath(os.path.join(root, entry))
    found = []
    if os.path.isfile(os.path.join(full, "SKILL.md")):
        found.append(full)
    elif os.path.isdir(full):
        for sub in sorted(os.listdir(full)):
            if os.path.isfile(os.path.join(full, sub, "SKILL.md")):
                found.append(os.path.join(full, sub))
    return [os.path.join(os.path.relpath(d, root), "SKILL.md") for d in found]


def expand_agent_entry(root, entry):
    full = os.path.normpath(os.path.join(root, entry))
    if os.path.isfile(full):
        return [os.path.relpath(full, root)]
    if os.path.isdir(full):
        return [os.path.relpath(os.path.join(full, n), root)
                for n in sorted(os.listdir(full)) if n.endswith(".md")]
    return []


def registered(root):
    """Default-discovered skills/ and agents/ plus the plugin.json entries."""
    manifest = read_json(os.path.join(root, ".claude-plugin", "plugin.json"))
    skill_entries = ["skills"] + as_list(manifest.get("skills"))
    agent_entries = ["agents"] + as_list(manifest.get("agents"))
    skills, agents = [], []
    for entry in skill_entries:
        for rel in expand_skill_entry(root, entry):
            if rel not in skills:
                skills.append(rel)
    for entry in agent_entries:
        for rel in expand_agent_entry(root, entry):
            if rel not in agents:
                agents.append(rel)
    return ([load_prompt(root, r, "skill") for r in sorted(skills)],
            [load_prompt(root, r, "agent") for r in sorted(agents)])


def listing_text(prompt, cap):
    desc = str(prompt.meta.get("description", ""))
    extra = str(prompt.meta.get("when_to_use", ""))
    return (desc + " " + extra).strip()[:cap] if extra else desc[:cap]


def run_load(root, config_path, budget_path):
    config = read_json(config_path)
    budget = read_json(budget_path)
    try:
        cap = int(budget["listing"]["max_desc_chars"])
        cpt = float(budget["chars_per_token"])
        weights = {c: config["class_weights"][c] for c in ("always", "preloaded", "invocation")}
        ralph_agents = config.get("ralph", {}).get("agents", {})
        hooks = config.get("hooks", [])
    except (KeyError, TypeError, ValueError) as exc:
        raise Unreadable("config or budget missing key: %s" % exc)
    config_dir = os.path.dirname(os.path.abspath(config_path))

    skills, agents = registered(root)
    by_name = {s.name: s for s in skills}
    files = []     # (path, class, tokens, weight)
    ctx = []       # (context, path)

    def add(path, cls, chars, weight):
        files.append((path, cls, estimate(chars, cpt), weight))

    for s in skills:
        add(s.rel, "always", len("%s: %s" % (s.name, listing_text(s, cap))), weights["always"])
        add(s.rel, "invocation", len(s.body), weights["invocation"])
        ctx.append(("always", s.rel))
        ctx.append(("skill:" + s.name, s.rel))

    unmeasured = []
    for a in agents:
        mult = ralph_agents.get(a.name)
        add(a.rel, "always", len(str(a.meta.get("description", ""))[:cap]), weights["always"])
        ctx.append(("always", a.rel))
        if mult is None:
            add(a.rel, "invocation", len(a.body), weights["invocation"])
            cls, w = "preloaded", weights["preloaded"]
        else:
            w = mult * weights["invocation"]
            add(a.rel, "ralph", len(a.body), w)
            cls = "ralph"
        ctx.append(("agent:" + a.name, a.rel))
        for pre in as_list(a.meta.get("skills")):
            s = by_name.get(pre)
            if s is None:
                continue
            add("%s@%s" % (s.rel, a.rel), cls, len(s.body), w)
            ctx.append(("agent:" + a.name, s.rel))

    for hook in hooks:
        script, text = hook.get("script", ""), hook.get("text", "runtime")
        if text == "runtime":
            unmeasured.append(script)
            continue
        add(script, "always", len(read_text(os.path.join(config_dir, text))), weights["always"])
        ctx.append(("always", script))

    def num(x):
        return str(int(x)) if float(x).is_integer() else ("%.2f" % x)

    totals = {c: [0, 0.0] for c in CLASSES}
    for path, cls, tokens, weight in sorted(files, key=lambda f: (f[0], CLASSES.index(f[1]))):
        print("FILE=%s|%s|%d|%s|%s" % (path, cls, tokens, num(weight), num(tokens * weight)))
        totals[cls][0] += tokens
        totals[cls][1] += tokens * weight
    for context, path in sorted(set(ctx)):
        print("CTX=%s|%s" % (context, path))
    for cls in CLASSES:
        print("CLASS_TOTAL=%s|%d|%s" % (cls, totals[cls][0], num(totals[cls][1])))
    print("ALWAYS_LOADED=%d" % totals["always"][0])
    print("RALPH_WEIGHTED=%s" % num(totals["ralph"][1]))
    for script in unmeasured:
        print("UNMEASURED=%s" % script)
    print("OUTCOME=ok")


FENCE_RE = re.compile(r"^\s*(```|~~~)")
HEADING_RE = re.compile(r"^\s{0,3}#{1,6}\s")
LIST_RE = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+(.*)$")
TABLE_RE = re.compile(r"^\s*\|")
SENTENCE_END_RE = re.compile(r"[.?!](?=\s|$)")
ANNOTATION_RE = re.compile(r"<!--\s*prompt-audit:repeat-ok\b(.*?)-->")
WORD_RE = re.compile(r"\w+", re.UNICODE)


def sentences_of(path, text):
    """Return ([(line, sentence, intentional)], [ignored annotation lines]).

    Skips frontmatter, fenced code and headings. Paragraphs and list items are
    split into sentences as ste-lint does; each table row is its own unit. A
    sentence carries the line it starts on, not the first line of its
    paragraph. An annotation applies to the next sentence; one without a
    reason is ignored and reported.
    """
    lines = text.split("\n")
    start = 0
    if lines and lines[0].strip() == "---":
        for i in range(1, len(lines)):
            if lines[i].strip() == "---":
                start = i + 1
                break
    out, ignored = [], []
    state = {"pending": False}
    cur = []  # [line, text, intentional, [(offset, line), ...]]

    def line_at(offset):
        at = cur[0]
        for start, lineno in cur[3]:
            if start <= offset:
                at = lineno
        return at

    def flush():
        if cur and cur[1].strip():
            first = cur[2]
            begin = 0
            parts = []  # (offset of first non-space char, sentence)
            ends = [m.end() for m in SENTENCE_END_RE.finditer(cur[1])]
            if cur[1][ends[-1] if ends else 0:].strip():
                ends.append(len(cur[1]))
            for end in ends:
                chunk = cur[1][begin:end]
                if chunk.strip():
                    lead = len(chunk) - len(chunk.lstrip())
                    parts.append((begin + lead, chunk.strip()))
                begin = end
            for k, (offset, part) in enumerate(parts):
                out.append((line_at(offset), part, first and k == 0))
        del cur[:]

    in_fence = False
    for no in range(start, len(lines)):
        raw, lineno = lines[no], no + 1
        if FENCE_RE.match(raw):
            flush()
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        marked = False
        for m in ANNOTATION_RE.finditer(raw):
            if m.group(1).strip():
                marked = True
            else:
                ignored.append("%s:%d" % (path, lineno))
        raw = ANNOTATION_RE.sub("", raw)
        if not raw.strip():
            flush()
            state["pending"] = state["pending"] or marked
            continue
        if HEADING_RE.match(raw):
            flush()
            continue
        li = LIST_RE.match(raw)
        if li or TABLE_RE.match(raw):
            flush()
            text = li.group(1).strip() if li else raw.strip()
            cur.extend([lineno, text, state["pending"] or marked, [(0, lineno)]])
            state["pending"] = False
        elif cur:
            cur[3].append((len(cur[1]) + 1, lineno))
            cur[1] += " " + raw.strip()
        else:
            cur.extend([lineno, raw.strip(), state["pending"] or marked, [(0, lineno)]])
            state["pending"] = False
    flush()
    return out, ignored


def shingles(sentence, size):
    words = [w.lower() for w in WORD_RE.findall(sentence)]
    if len(words) < size:
        return frozenset()
    return frozenset(" ".join(words[i:i + size]) for i in range(len(words) - size + 1))


def run_dups(root, config_path, budget_path):
    config = read_json(config_path)
    try:
        threshold = float(config["near_duplicate_jaccard"])
        size = int(config["shingle_size"])
        if size < 1:
            raise ValueError("shingle_size < 1")
    except (KeyError, TypeError, ValueError) as exc:
        raise Unreadable("config missing key: %s" % exc)
    cmd = [sys.executable, "-I", os.path.abspath(__file__), "load",
           "--plugin-root", root, "--config", config_path]
    if budget_path:
        cmd += ["--budget", budget_path]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          universal_newlines=True)
    if proc.returncode != 0:
        raise Unreadable("load failed: %s" % proc.stderr.strip())

    # Contexts per prompt file. Only the description of a skill or agent is
    # always loaded, and frontmatter is skipped here, so the `always` context
    # is left out of a prompt file. Paths that are not files under the plugin
    # root (hook scripts) hold no prompt prose and are skipped.
    contexts = {}
    for line in proc.stdout.splitlines():
        if line.startswith("CTX="):
            context, path = line[4:].split("|", 1)
            if context != "always" and os.path.isfile(os.path.join(root, path)):
                contexts.setdefault(path, set()).add(context)

    sents, ignored = [], []  # sents: (path, line, intentional, shingle set)
    for path in sorted(contexts):
        found, bad = sentences_of(path, read_text(os.path.join(root, path)))
        ignored.extend(bad)
        for lineno, sentence, intentional in found:
            sh = shingles(sentence, size)
            if sh:
                sents.append((path, lineno, intentional, sh))

    index = {}
    for i, item in enumerate(sents):
        for sh in item[3]:
            index.setdefault(sh, []).append(i)
    results = []
    for j, item in enumerate(sents):
        common = {}
        for sh in item[3]:
            for i in index[sh]:
                if i < j:
                    common[i] = common.get(i, 0) + 1
        for i, shared in common.items():
            other = sents[i]
            sim = shared / float(len(item[3]) + len(other[3]) - shared)
            if sim + 1e-9 < threshold:
                continue
            if item[2] or other[2]:
                kind = "intentional"
            elif contexts[item[0]] & contexts[other[0]]:
                kind = "waste"
            else:
                kind = "drift"
            results.append((other[0], other[1], item[0], item[1], kind, sim))
    for a, al, b, bl, kind, sim in sorted(results):
        print("DUP=%s|%s:%d|%s:%d|%.2f" % (kind, a, al, b, bl, sim))
    for where in ignored:
        print("IGNORED_ANNOTATION=%s" % where)
    print("DUPS=%d" % len(results))
    print("OUTCOME=ok")


def main(argv):
    if not argv or argv[0] not in ("load", "dups"):
        usage("unknown or missing verb")
    verb = argv[0]
    opts, rest = {}, argv[1:]
    while rest:
        flag = rest.pop(0)
        if flag in ("--plugin-root", "--config", "--budget") and rest:
            opts[flag] = rest.pop(0)
        else:
            usage("unknown or incomplete option %s" % flag)
    if "--plugin-root" not in opts:
        usage("--plugin-root is required")
    root = opts["--plugin-root"]
    module = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    config = opts.get("--config", os.path.join(module, "load-classes.json"))
    budget = opts.get("--budget", os.path.join(root, "core", "prompt-budget.json"))
    try:
        if verb == "dups":
            run_dups(root, config, opts.get("--budget"))
        else:
            run_load(root, config, budget)
    except Unreadable as exc:
        sys.stderr.write("prompt-audit.py: %s\n" % exc)
        return 20
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
