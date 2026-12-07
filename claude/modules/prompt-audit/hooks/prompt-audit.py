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

Verb `report`: run `load`, `dups` and `ste-lint.py --profile prompt` over the
files in scope and write one Markdown report (the only file written).

  prompt-audit.py report --plugin-root <dir> --scope <path|--all> --out <file>
                         [--config <file>] [--budget <file>] [--glossary <file>]

Stdout: REPORT, SUMMARY_FILES, SUMMARY_ALWAYS_LOADED, SUMMARY_WASTE,
SUMMARY_DRIFT, SUMMARY_FINDINGS, SUMMARY_WARNINGS, SUMMARY_SAVINGS. Exit 0 ok,
2 usage, 20 a script failed (REASON=<text>, nothing written).

Verb `budget`: run `load` and compare ALWAYS_LOADED with `always_loaded_budget_tokens`.

  prompt-audit.py budget --plugin-root <dir> [--budget <prompt-budget.json>] [--config <load-classes.json>]

Stdout: ALWAYS_LOADED, BUDGET, CLASS_TOTAL lines, RALPH_WEIGHTED, WARN=ralph-weighted|<value>|<limit>
(only when `ralph_weighted_warn` is set and exceeded; never fails), OUTCOME=within|over. Exit 0 within,
10 over (REASON=over-budget), 2 usage, 20 unreadable.

Verb `instr`: list the behaviour-bearing sentences, list items and table rows
of one file, one INSTR line each. Verb `protect`: report protected spans a
rewrite touched. Verb `judge-parse`: check the instruction judge's output and
print the verdict. See SCRIPT_CONTRACT.md.

  prompt-audit.py instr --file <path> [--prefix B|A]
  prompt-audit.py protect --before <file> --after <file> [--patterns <file>]
  prompt-audit.py judge-parse --before <instr file> --after <instr file> --judge <file>

Verb `fix-gate`: the deterministic gate of `/prompt-audit fix`. It runs the
protected-span check, then reads two judge runs and compares them.

  prompt-audit.py fix-gate --original <file> --rewritten <file> --judge1 <file> --judge2 <file>

Stdout: GATE=pass|block, REASON=protected|disagreement|weakened|dropped|added
(only on block). Exit 0 pass or block, 10 malformed judge output, 2 usage,
20 unreadable.
"""

import subprocess
import tempfile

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
    sys.stderr.write("usage: prompt-audit.py <load|dups|report|budget|instr|protect|judge-parse|fix-gate> --plugin-root <dir> [--config <file>] [--budget <file>]\n")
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


def run_budget(root, config_path, budget_path):
    """Compare ALWAYS_LOADED (from `load`) with always_loaded_budget_tokens. Return the exit code."""
    budget = read_json(budget_path)
    try:
        limit = int(budget["always_loaded_budget_tokens"])
        warn = budget.get("ralph_weighted_warn")
        warn = None if warn is None else float(warn)
    except (KeyError, TypeError, ValueError) as exc:
        raise Unreadable("budget missing or invalid key: %s" % exc)
    cmd = [sys.executable, "-I", os.path.abspath(__file__), "load",
           "--plugin-root", root, "--config", config_path, "--budget", budget_path]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          universal_newlines=True)
    if proc.returncode != 0:
        raise Unreadable("load failed: %s" % proc.stderr.strip())
    always, ralph, totals = None, None, []
    for line in proc.stdout.splitlines():
        if line.startswith("ALWAYS_LOADED="):
            always = int(line.split("=", 1)[1])
        elif line.startswith("RALPH_WEIGHTED="):
            ralph = float(line.split("=", 1)[1])
        elif line.startswith("CLASS_TOTAL="):
            totals.append(line)
    if always is None or ralph is None:
        raise Unreadable("load printed no ALWAYS_LOADED or RALPH_WEIGHTED line")
    print("ALWAYS_LOADED=%d" % always)
    print("BUDGET=%d" % limit)
    for line in totals:
        print(line)
    print("RALPH_WEIGHTED=%s" % fmt(ralph))
    if warn is not None and ralph > warn:
        print("WARN=ralph-weighted|%s|%s" % (fmt(ralph), fmt(warn)))
    if always > limit:
        print("OUTCOME=over")
        print("REASON=over-budget")
        return 10
    print("OUTCOME=within")
    return 0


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


def run_script(cmd, ok_codes):
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          universal_newlines=True)
    if proc.returncode not in ok_codes:
        raise Unreadable("%s exit %d: %s" % (os.path.basename(next(c for c in cmd[1:] if not c.startswith("-"))),
                                             proc.returncode, proc.stderr.strip()))
    return proc.stdout.splitlines()


def fmt(x):
    return str(int(x)) if float(x).is_integer() else ("%.2f" % x)


def md_files_under(directory):
    found = []
    for base, dirs, names in os.walk(directory):
        dirs.sort()
        found.extend(os.path.join(base, n) for n in sorted(names) if n.endswith(".md"))
    return found


def run_report(root, scope, out, config_path, budget_path, glossary):
    root = os.path.abspath(root)
    me = os.path.abspath(__file__)
    base = [sys.executable, "-I", me]
    common = ["--plugin-root", root, "--config", config_path, "--budget", budget_path]
    load_lines = run_script(base + ["load"] + common, (0,))
    dup_lines = run_script(base + ["dups"] + common, (0,))
    cpt = float(read_json(budget_path)["chars_per_token"])

    # Scope: a set of paths relative to the plugin root, or None for --all.
    prefix = None
    extra = []
    if scope != "--all":
        cands = [os.path.abspath(scope), os.path.join(root, scope)]
        full = next((c for c in cands if os.path.exists(c)), None)
        if full is None:
            raise Unreadable("scope not found: %s" % scope)
        prefix = os.path.relpath(full, root)
        if prefix.startswith(".."):
            raise Unreadable("scope is outside the plugin root: %s" % scope)
        extra = [os.path.relpath(f, root) for f in
                 (md_files_under(full) if os.path.isdir(full) else [full])]

    def in_scope(path):
        return prefix is None or path == prefix or path.startswith(prefix.rstrip("/") + "/")

    # Whole-plugin rows per file: classes, tokens, weighted.
    rows = {}
    class_total, unmeasured = {}, []
    for line in load_lines:
        if line.startswith("FILE="):
            path, cls, tokens, weight, weighted = line[5:].split("|")
            path = path.split("@")[0]
            r = rows.setdefault(path, {"classes": [], "tokens": 0, "weighted": 0.0})
            if cls not in r["classes"]:
                r["classes"].append(cls)
            r["tokens"] += int(tokens)
            r["weighted"] += float(weighted)
        elif line.startswith("CLASS_TOTAL="):
            c = line[12:].split("|")
            class_total[c[0]] = c[1:]
        elif line.startswith("UNMEASURED="):
            unmeasured.append(line[11:])
    for rel in extra:
        if rel not in rows:
            chars = len(read_text(os.path.join(root, rel)))
            rows[rel] = {"classes": ["none"], "tokens": estimate(chars, cpt), "weighted": 0.0}
    files = sorted(p for p in rows if in_scope(p) and
                   (prefix is not None or os.path.isfile(os.path.join(root, p))))
    for p in files:
        r = rows[p]
        r["classes"].sort(key=lambda c: CLASSES.index(c) if c in CLASSES else -1)
        r["weight"] = r["weighted"] / r["tokens"] if r["tokens"] else 0.0

    # Duplicates: drop repeated lines and repeated location pairs (a line that
    # holds several sentences prints the same pair more than once).
    seen, dups = {}, []
    for line in dup_lines:
        if not line.startswith("DUP="):
            continue
        kind, a, b, sim = line[4:].split("|")
        key = (kind, a, b)
        if key in seen:
            seen[key][3] = max(seen[key][3], float(sim))
            continue
        seen[key] = [kind, a, b, float(sim)]
        dups.append(seen[key])
    dups = [d for d in dups if d[0] != "intentional" and
            (in_scope(d[1].rsplit(":", 1)[0]) or in_scope(d[2].rsplit(":", 1)[0]))]

    def sentence_tokens(loc):
        path, lineno = loc.rsplit(":", 1)
        found, _ = sentences_of(path, read_text(os.path.join(root, path)))
        lens = [len(t) for (n, t, _i) in found if n == int(lineno)]
        return estimate(max(lens), cpt) if lens else 0

    # Group pairs of one kind that share a location: a sentence repeated n
    # times forms n*(n-1)/2 pairs but is one proposal, and only n-1 copies
    # can go. The first location (path, then line) is kept.
    def loc_key(loc):
        path, lineno = loc.rsplit(":", 1)
        return (path, int(lineno))

    groups = []  # [kind, sorted locations, lowest similarity, highest similarity]
    for kind in ("waste", "drift"):
        parent = {}

        def find(x):
            while parent.setdefault(x, x) != x:
                parent[x] = parent[parent[x]]
                x = parent[x]
            return x
        pairs = [d for d in dups if d[0] == kind]
        for d in pairs:
            parent[find(d[1])] = find(d[2])
        members, sims = {}, {}
        for loc in parent:
            members.setdefault(find(loc), []).append(loc)
        for d in pairs:
            sims.setdefault(find(d[1]), []).append(d[3])
        for root_loc, locs in members.items():
            locs.sort(key=loc_key)
            groups.append([kind, locs, min(sims[root_loc]), max(sims[root_loc])])
    groups.sort(key=lambda g: (g[0] != "waste", loc_key(g[1][0])))

    savings = {p: 0.0 for p in files}
    for g in groups:
        if g[0] != "waste":
            continue
        for loc in g[1][1:]:
            path = loc.rsplit(":", 1)[0]
            if path in savings:
                savings[path] += sentence_tokens(loc) * rows[path]["weight"]

    # STE per markdown file.
    ste_cmd = [sys.executable, "-I", os.path.join(root, "core", "hooks", "ste-lint.py")]
    ste = {}
    for p in files:
        if not p.endswith(".md"):
            continue
        cmd = ste_cmd + ["--file", os.path.join(root, p), "--profile", "prompt"]
        if os.path.isfile(glossary):
            cmd += ["--glossary", glossary]
        res = run_script(cmd, (0, 10))
        ste[p] = ([l[8:] for l in res if l.startswith("FINDING=")],
                  [l[5:] for l in res if l.startswith("WARN=")])

    files.sort(key=lambda p: (-savings[p], -(len(ste.get(p, ([], []))[0]) + len(ste.get(p, ([], []))[1])), p))
    always = 0  # tokens of the always rows of files in scope
    for line in load_lines:
        if line.startswith("FILE="):
            path, cls, tokens = line[5:].split("|")[:3]
            if cls == "always" and in_scope(path.split("@")[0]):
                always += int(tokens)
    n_find = sum(len(v[0]) for v in ste.values())
    n_warn = sum(len(v[1]) for v in ste.values())
    n_waste = sum(1 for d in dups if d[0] == "waste")
    n_drift = sum(1 for d in dups if d[0] == "drift")
    total_sav = sum(savings.values())

    md = ["# Prompt audit", "", "## Summary", "",
          "- Scope: %s" % ("all registered prompt files" if prefix is None else prefix),
          "- Files: %d" % len(files),
          "- Always-loaded tokens: %d" % always]
    for c in CLASSES:
        if c in class_total:
            md.append("- CLASS_TOTAL %s: %s tokens, %s weighted" % (c, class_total[c][0], class_total[c][1]))
    md.append("- Duplicates: %d waste, %d drift risk" % (n_waste, n_drift))
    md.append("- Prompt-profile: %d findings, %d warnings" % (n_find, n_warn))
    md.append("- Weighted savings available: %s" % fmt(total_sav))
    for u in unmeasured:
        md.append("- Unmeasured hook (text read at runtime): %s" % u)
    md += ["", "## Files", "",
           "| Path | Class | Tokens | Weight | Weighted | Savings | Findings | Warnings |",
           "| --- | --- | --- | --- | --- | --- | --- | --- |"]
    for p in files:
        r, (f, w) = rows[p], ste.get(p, ([], []))
        md.append("| %s | %s | %d | %s | %s | %s | %d | %d |" % (
            p, "+".join(r["classes"]), r["tokens"], fmt(round(r["weight"], 2)),
            fmt(round(r["weighted"], 2)), fmt(round(savings[p], 2)), len(f), len(w)))
    md += ["", "## Duplicates", ""]
    if dups:
        md += ["| Kind | Location A | Location B | Similarity |", "| --- | --- | --- | --- |"]
        md += ["| %s | %s | %s | %.2f |" % (d[0], d[1], d[2], d[3]) for d in dups]
    else:
        md.append("None.")
    md += ["", "## STE", ""]
    if any(v[0] or v[1] for v in ste.values()):
        for p in files:
            f, w = ste.get(p, ([], []))
            if not (f or w):
                continue
            md.append("### %s" % p)
            md.append("")
            md += ["- finding: %s" % x for x in f] + ["- warning: %s" % x for x in w]
            md.append("")
    else:
        md.append("None.")
    md += ["", "## Proposed issues", ""]
    def and_list(items):
        return items[0] if len(items) == 1 else "%s and %s" % (", ".join(items[:-1]), items[-1])

    if not groups:
        md.append("None.")
    for kind, locs, lo, hi in groups:
        if kind == "waste":
            title = "Remove the repeated sentence at %s" % and_list(locs[1:])
            target = "Keep it at %s; delete it at %s (all load in one context)." % (locs[0], and_list(locs[1:]))
        else:
            title = "Give the repeated sentence at %s one owner" % and_list(locs)
            target = "Move it to one owner under claude/core/ or the owning module and refer to it from every place."
        sim = "%.2f" % lo if "%.2f" % lo == "%.2f" % hi else "%.2f to %.2f" % (lo, hi)
        md += ["### %s" % title, "",
               "- Locations: %s (similarity %s)" % (and_list(locs), sim),
               "- Target owner: %s" % target, ""]
    text = "\n".join(md).rstrip("\n") + "\n"
    try:
        os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
        with open(out, "w", encoding="utf-8") as fh:
            fh.write(text)
    except OSError as exc:
        raise Unreadable("cannot write report: %s" % exc)
    print("REPORT=%s" % out)
    print("SUMMARY_FILES=%d" % len(files))
    print("SUMMARY_ALWAYS_LOADED=%d" % always)
    print("SUMMARY_WASTE=%d" % n_waste)
    print("SUMMARY_DRIFT=%d" % n_drift)
    print("SUMMARY_FINDINGS=%d" % n_find)
    print("SUMMARY_WARNINGS=%d" % n_warn)
    print("SUMMARY_SAVINGS=%s" % fmt(round(total_sav, 2)))


# ---------------------------------------------------------------------------
# Verbs `instr`, `protect`, `judge-parse`: the instruction check of `fix`.
# ---------------------------------------------------------------------------

IMPERATIVES = frozenset("""
add allow append apply ask assert avoid build call cap change check choose
clear close collect commit compare compute confirm continue copy count create
decide define delete describe detect disable do download drop edit enable end
ensure escalate execute exit explain extract fail fetch find fix flag follow
format generate get give go grep ignore include inspect install invoke keep
leave limit list load log make map mark match merge move name note open
output parse pass pick place post prefer prepare print pull push put read
record refer register remove rename render repeat replace report resolve
respond restart retry return reuse review run save scan search select send
set show skip sort split start state stop store strip summarize take test
treat try update use validate verify wait warn write
""".split())

MODAL_RE = re.compile(r"\b(must not|must|never|always|only|should not|should|may not|may|do not|don't|cannot|can't)\b", re.I)
CONDITION_RE = re.compile(r"\b(if|when|unless|before|after|until|once|otherwise)\b", re.I)
OUTPUT_RE = re.compile(r"\b(returns?|prints?|outputs?|writes?|emits?|reads?)\b|\boutput is\b|\bthe result is\b", re.I)
NUMBER = r"(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten)"
QUANTITY_RE = re.compile(
    r"\b(?:at most|at least|up to|no more than|exactly|max(?:imum)?|cap(?:ped)?(?: at)?)\s+%s\b"
    r"|\b%s\s+(?:items?|lines?|words?|characters?|chars|tokens?|rounds?|retries|retry)\b" % (NUMBER, NUMBER), re.I)
KEY_RE = re.compile(r"\b[A-Z][A-Z0-9_]{2,}=")
EXIT_RE = re.compile(r"\bexit(?:s| code)?\s+\d+\b", re.I)
INLINE_CODE_RE = re.compile(r"`[^`\n]+`")
TABLE_ROW_RE = re.compile(r"^\s*\|.*\|\s*$")
TABLE_SEP_RE = re.compile(r"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$")
TABLE_HEADER_RE = re.compile(r"\b(rule|step|verb|key|exit|action)s?\b", re.I)
FORMS = ("table-rule", "contract", "output", "quantity", "condition", "modal", "imperative")


def instr_form(text, table_rule=False):
    """Return the form label of a unit, or None. The most specific form wins."""
    if table_rule:
        return "table-rule"
    if KEY_RE.search(text) or EXIT_RE.search(text) or INLINE_CODE_RE.search(text):
        return "contract"
    if OUTPUT_RE.search(text):
        return "output"
    if QUANTITY_RE.search(text):
        return "quantity"
    if CONDITION_RE.search(text):
        return "condition"
    if MODAL_RE.search(text):
        return "modal"
    words = re.findall(r"[A-Za-z']+", text)
    if words and words[0].lower() in IMPERATIVES:
        return "imperative"
    return None


def normalize_text(text):
    text = re.sub(r"[*_]{1,3}(?=\S)([^*_]*?\S)[*_]{1,3}", r"\1", text) if "*" in text or "_" in text else text
    return re.sub(r"\s+", " ", text.replace("|", "/")).strip()


def body_start(lines):
    if lines and lines[0].strip() == "---":
        for i in range(1, len(lines)):
            if lines[i].strip() == "---":
                return i + 1
    return 0


def instr_units(text):
    """Return [(line, text, table_rule)] for sentences, list items and table rows.

    Frontmatter, fenced code and headings are skipped; a table row counts as one unit.
    """
    lines = text.split("\n")
    units, cur = [], []

    def flush():
        if cur and cur[1].strip():
            at, body, begin = cur[0], cur[1], 0
            parts = []
            # Split on a sentence end, but never inside an inline code span.
            masked = INLINE_CODE_RE.sub(lambda m: "\0" * len(m.group(0)), body)
            for m in SENTENCE_END_RE.finditer(masked):
                parts.append(body[begin:m.end()].strip())
                begin = m.end()
            if body[begin:].strip():
                parts.append(body[begin:].strip())
            for part in parts:
                units.append((at, part, False))
        del cur[:]

    in_fence = False
    header_rule = None
    for no in range(body_start(lines), len(lines)):
        raw, lineno = lines[no], no + 1
        if FENCE_RE.match(raw):
            flush()
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        if TABLE_ROW_RE.match(raw):
            flush()
            if TABLE_SEP_RE.match(raw):
                continue
            nxt = lines[no + 1] if no + 1 < len(lines) else ""
            if header_rule is None and TABLE_SEP_RE.match(nxt):
                header_rule = bool(TABLE_HEADER_RE.search(raw))
                continue
            cells = [c.strip() for c in raw.strip().strip("|").split("|")]
            units.append((lineno, " ; ".join(c for c in cells if c), bool(header_rule)))
            continue
        header_rule = None
        if not raw.strip() or HEADING_RE.match(raw):
            flush()
            continue
        li = LIST_RE.match(raw)
        if li:
            flush()
            cur.extend([lineno, li.group(1).strip()])
        elif cur:
            cur[1] += " " + raw.strip()
        else:
            cur.extend([lineno, raw.strip()])
    flush()
    return units


def run_instr(path, prefix):
    text = read_text(path)
    n = 0
    for lineno, unit, table_rule in instr_units(text):
        form = instr_form(unit, table_rule)
        if form is None:
            continue
        n += 1
        print("INSTR=%s%d|%d|%s|%s" % (prefix, n, lineno, form, normalize_text(unit)))
    print("INSTRS=%d" % n)


TOOL_NAMES = ("Read", "Write", "Edit", "Bash", "Grep", "Glob", "Task", "Agent", "WebFetch", "WebSearch",
              "NotebookEdit", "TodoWrite", "Skill")
TOOL_RE = re.compile(r"\b(%s)\b" % "|".join(TOOL_NAMES))
PATH_RE = re.compile(r"(?<![\w/.$-])(?:~/|\./|\.\./|\$\{?\w+\}?/)?[\w.-]+(?:/[\w.${}*-]+)+/?|(?<![\w/.-])[\w-]+\.(?:md|py|sh|json|txt|yaml|yml|toml)\b")
QUOTED_RE = re.compile(r'"[^"\n]{2,}"|“[^”\n]{2,}”')
COMMAND_WORDS = ("git", "gh", "bash", "sh", "python", "python3", "npm", "npx", "node", "grep", "sed", "awk",
                 "cat", "ls", "cd", "curl", "jq", "make", "chmod", "mkdir", "rm", "cp", "mv", "echo", "find")
TEMPLATE_RE = re.compile(r"<[A-Za-z][\w .:|/-]*>|\{\{[^}]+\}\}|\b[A-Z][A-Z0-9_]{2,}=")


def load_patterns(path):
    pats = []
    for raw in read_text(path).split("\n"):
        raw = raw.strip()
        if raw and not raw.startswith("#"):
            try:
                pats.append(re.compile(raw))
            except re.error as exc:
                raise Unreadable("%s: bad pattern %r: %s" % (path, raw, exc))
    return pats


def classify_code(body):
    first = body.split()[0] if body.split() else body
    if TOOL_RE.fullmatch(body):
        return "tool-name"
    if first in COMMAND_WORDS or (" " in body and re.match(r"^[\w./-]+ ", body) and not PATH_RE.fullmatch(body)):
        return "command"
    if PATH_RE.fullmatch(body):
        return "path"
    return "code"


def protected_spans(text, patterns):
    """Return a list of (line, kind, text) for every protected span of `text`."""
    spans = []
    lines = text.split("\n")
    start = body_start(lines)
    if start:
        spans.append((1, "frontmatter", "\n".join(lines[:start])))
    in_fence = False
    for no in range(start, len(lines)):
        raw, lineno = lines[no], no + 1
        if FENCE_RE.match(raw):
            in_fence = not in_fence
            continue
        if in_fence:
            kind = "template" if TEMPLATE_RE.search(raw) else "code"
            if raw.strip():
                spans.append((lineno, kind, raw.strip()))
            continue
        for pat in patterns:
            if pat.search(raw):
                spans.append((lineno, "lint-pattern", raw.strip()))
                break
        rest = raw
        for m in INLINE_CODE_RE.finditer(raw):
            body = m.group(0)[1:-1]
            spans.append((lineno, classify_code(body), body))
        rest = INLINE_CODE_RE.sub(" ", rest)
        for m in QUOTED_RE.finditer(rest):
            spans.append((lineno, "quoted", m.group(0)))
        rest = QUOTED_RE.sub(" ", rest)
        for m in TEMPLATE_RE.finditer(rest):
            spans.append((lineno, "template", m.group(0)))
        for m in PATH_RE.finditer(rest):
            spans.append((lineno, "path", m.group(0)))
        for m in TOOL_RE.finditer(rest):
            spans.append((lineno, "tool-name", m.group(0)))
        for m in MODAL_RE.finditer(rest):
            spans.append((lineno, "modal", m.group(0).lower()))
    return spans


def modal_kinds_only(spans):
    """Keep one span per modal word: a split or merge changes how often a
    modal occurs but not which ones the file uses, so only a modal that
    appears or disappears counts as touched (the judge rules on strength)."""
    out, seen = [], set()
    for span in spans:
        if span[1] == "modal":
            if span[2] in seen:
                continue
            seen.add(span[2])
        out.append(span)
    return out


def run_protect(before, after, patterns_path):
    patterns = load_patterns(patterns_path)
    sb = modal_kinds_only(protected_spans(read_text(before), patterns))
    sa = modal_kinds_only(protected_spans(read_text(after), patterns))
    count_b, count_a = {}, {}
    for _, kind, txt in sb:
        count_b[(kind, txt)] = count_b.get((kind, txt), 0) + 1
    for _, kind, txt in sa:
        count_a[(kind, txt)] = count_a.get((kind, txt), 0) + 1
    touched = []
    seen = {}
    for line, kind, txt in sb:  # a span that is gone or occurs fewer times
        key = (kind, txt)
        seen[key] = seen.get(key, 0) + 1
        if seen[key] > count_a.get(key, 0):
            touched.append((line, kind))
    seen = {}
    for line, kind, txt in sa:  # a span that is new or occurs more often
        key = (kind, txt)
        seen[key] = seen.get(key, 0) + 1
        if seen[key] > count_b.get(key, 0):
            touched.append((line, kind))
    for line, kind in touched:
        print("PROTECTED_TOUCH=%d|%s" % (line, kind))
    print("TOUCHED=%d" % len(touched))
    return 10 if touched else 0


class Malformed(Exception):
    pass


def instr_ids(path):
    ids = []
    for raw in read_text(path).split("\n"):
        if raw.startswith("INSTR="):
            ids.append(raw[len("INSTR="):].split("|", 1)[0])
    return ids


def judge_values(before, after, judge):
    """Parse one judge file; return {id: value}. Raise Malformed when it breaks the format."""
    b_ids, a_ids = instr_ids(before), instr_ids(after)
    b_set, a_set = set(b_ids), set(a_ids)
    seen, values = set(), {}
    for no, raw in enumerate(read_text(judge).split("\n"), 1):
        if not raw.strip():
            continue
        if not raw.startswith("JUDGE="):
            raise Malformed("line %d is not a JUDGE= line" % no)
        parts = raw[len("JUDGE="):].split("|", 2)
        ident, value = parts[0].strip(), parts[1].strip() if len(parts) > 1 else ""
        if ident not in b_set and ident not in a_set:
            raise Malformed("line %d: unknown id %s" % (no, ident))
        if ident in seen:
            raise Malformed("line %d: duplicate id %s" % (no, ident))
        seen.add(ident)
        values[ident] = value
        if ident in b_set:
            if value not in ("same", "weakened", "dropped"):
                raise Malformed("line %d: %s needs same, weakened or dropped, got %r" % (no, ident, value))
        elif value != "added":
            raise Malformed("line %d: %s needs added, got %r" % (no, ident, value))
    missing = [i for i in b_ids if i not in seen]
    if missing:
        raise Malformed("no judge line for %s" % ", ".join(missing))
    return values


def run_judge_parse(before, after, judge):
    blocked = sum(1 for v in judge_values(before, after, judge).values() if v != "same")
    print("VERDICT=%s" % ("block" if blocked else "pass"))
    print("BLOCKED=%d" % blocked)


def run_fix_gate(original, rewritten, judge1, judge2):
    """Deterministic part of `fix`: protected spans, then both judge runs. Return the exit code."""
    default = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "protected-patterns.txt")
    for path in (original, rewritten, judge1, judge2):
        read_text(path)
    # Protected spans first: a touch stops the gate before any judge file is read.
    with open(os.devnull, "w") as devnull:
        saved, sys.stdout = sys.stdout, devnull
        try:
            touched = run_protect(original, rewritten, default)
        finally:
            sys.stdout = saved
    if touched:
        print("GATE=block")
        print("REASON=protected")
        return 0
    tmp = tempfile.mkdtemp(prefix="fix-gate-")
    try:
        files = []
        for name, prefix, path in (("b.txt", "B", original), ("a.txt", "A", rewritten)):
            out = os.path.join(tmp, name)
            with open(out, "w") as fh:
                n = 0
                for lineno, unit, table_rule in instr_units(read_text(path)):
                    form = instr_form(unit, table_rule)
                    if form is None:
                        continue
                    n += 1
                    fh.write("INSTR=%s%d|%d|%s|%s\n" % (prefix, n, lineno, form, normalize_text(unit)))
            files.append(out)
        try:
            v1 = judge_values(files[0], files[1], judge1)
            v2 = judge_values(files[0], files[1], judge2)
        except Malformed as exc:
            print("REASON=%s" % exc)
            sys.stderr.write("prompt-audit.py: malformed judge output: %s\n" % exc)
            return 10
    finally:
        for name in os.listdir(tmp):
            os.remove(os.path.join(tmp, name))
        os.rmdir(tmp)
    reason = None
    if v1 != v2:
        reason = "disagreement"
    else:
        values = set(v1.values())
        for value in ("weakened", "dropped", "added"):
            if value in values:
                reason = value
                break
    print("GATE=%s" % ("block" if reason else "pass"))
    if reason:
        print("REASON=%s" % reason)
    return 0


def main_check(verb, rest):
    opts = {}
    allowed = {"instr": ("--file", "--prefix"), "protect": ("--before", "--after", "--patterns"),
               "judge-parse": ("--before", "--after", "--judge"),
               "fix-gate": ("--original", "--rewritten", "--judge1", "--judge2")}[verb]
    while rest:
        flag = rest.pop(0)
        if flag in allowed and rest:
            opts[flag] = rest.pop(0)
        else:
            usage("unknown or incomplete option %s" % flag)
    need = {"instr": ("--file",), "protect": ("--before", "--after"), "judge-parse": ("--before", "--after", "--judge"),
            "fix-gate": ("--original", "--rewritten", "--judge1", "--judge2")}[verb]
    for flag in need:
        if flag not in opts:
            usage("%s is required" % flag)
    try:
        if verb == "instr":
            prefix = opts.get("--prefix", "I")
            if not re.fullmatch(r"[A-Za-z]+", prefix):
                usage("--prefix must be letters")
            run_instr(opts["--file"], prefix)
            return 0
        if verb == "protect":
            default = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "protected-patterns.txt")
            return run_protect(opts["--before"], opts["--after"], opts.get("--patterns", default))
        if verb == "fix-gate":
            return run_fix_gate(opts["--original"], opts["--rewritten"], opts["--judge1"], opts["--judge2"])
        try:
            run_judge_parse(opts["--before"], opts["--after"], opts["--judge"])
        except Malformed as exc:
            print("REASON=%s" % exc)
            sys.stderr.write("prompt-audit.py: malformed judge output: %s\n" % exc)
            return 10
    except Unreadable as exc:
        sys.stderr.write("prompt-audit.py: %s\n" % exc)
        return 20
    return 0


def main(argv):
    if not argv or argv[0] not in ("load", "dups", "report", "budget", "instr", "protect", "judge-parse", "fix-gate"):
        usage("unknown or missing verb")
    verb = argv[0]
    if verb in ("instr", "protect", "judge-parse", "fix-gate"):
        return main_check(verb, argv[1:])
    opts, rest = {}, argv[1:]
    while rest:
        flag = rest.pop(0)
        if flag in ("--plugin-root", "--config", "--budget") and rest:
            opts[flag] = rest.pop(0)
        elif verb == "report" and flag in ("--scope", "--out", "--glossary") and rest:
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
        if verb == "report":
            if "--scope" not in opts or "--out" not in opts:
                usage("--scope and --out are required")
            run_report(root, opts["--scope"], opts["--out"], config, budget,
                       opts.get("--glossary", os.path.join(root, "core", "prompt-glossary.md")))
        elif verb == "budget":
            return run_budget(root, config, budget)
        elif verb == "dups":
            run_dups(root, config, opts.get("--budget"))
        else:
            run_load(root, config, budget)
    except Unreadable as exc:
        sys.stderr.write("prompt-audit.py: %s\n" % exc)
        if verb in ("report", "budget"):
            print("REASON=%s" % str(exc).replace("\n", " "))
        return 20
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
