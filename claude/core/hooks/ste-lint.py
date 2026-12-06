#!/usr/bin/env python3
"""ste-lint.py -- check a Markdown document against the ASD-STE100 rules we can code.

Usage: ste-lint.py --file <path> [--glossary <file>] [--banned <file>]
                   [--procedure-headings <a,b>] [--profile prompt]

Python 3.8+ standard library only. The STE dictionary is not shipped.

Procedures are Markdown list items under a heading named in
--procedure-headings (default: What to do, Steps, Test specs) until the next
heading of the same or a higher level. Every other sentence is a description.
Sentences end at `.`, `?` or `!` followed by a space or the end of the text,
and at list-item boundaries. Fenced code blocks and headings are skipped.
Words are counted by whitespace split.

Rules: procedure-length (over 20 words), description-length (over 25),
passive-procedure, banned-word, glossary-synonym.

The linter never resolves paths: the glossary is --glossary or none. A missing
glossary file disables only glossary-synonym. Glossary line format:
`- <term>: <meaning> | avoid: <syn>[, <syn>]`.

Stdout (SCRIPT_CONTRACT.md): FINDING=<rule>|<line>|<sentence>|<suggestion> per
finding, then FINDINGS=<n>, GLOSSARY=<path|none>, OUTCOME=clean|findings.
Exit 0 clean, 10 findings, 2 usage, 20 unreadable input.

--profile prompt lints agent prompt prose. Findings (exit 10): glossary-synonym,
banned-word, non-imperative-step. Warnings (exit code unchanged), printed as
WARN=<rule>|<line>|<sentence>|<suggestion> then WARNINGS=<n>: procedure-length,
description-length, multi-instruction. A sentence with because, so, so that or
since is exempt from the warnings. A step list is any numbered list under any
heading, plus bulleted lists under the procedure headings. Modal words are never
findings. A glossary that defines a term twice exits 2. Without --profile the
output is unchanged.
"""

import os
import re
import sys

DEFAULT_HEADINGS = ("What to do", "Steps", "Test specs")
DEFAULT_BANNED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ste-banned.txt")
PROCEDURE_MAX = 20
DESCRIPTION_MAX = 25
PASSIVE_AUX = {"is", "are", "was", "were", "be", "been", "being"}

HEADING_RE = re.compile(r"^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$")
LIST_RE = re.compile(r"^(\s*)(?:[-*+]|\d+[.)])\s+(.*)$")
FENCE_RE = re.compile(r"^\s*(```|~~~)")
GLOSSARY_RE = re.compile(r"^\s*-\s+([^:|]+?)\s*:[^|]*\|\s*avoid:\s*(.+?)\s*$")
SENTENCE_END_RE = re.compile(r"[.?!](?=\s|$)")
TERM_RE = re.compile(r"^\s*-\s+([^:|]+?)\s*:")
NUMBERED_RE = re.compile(r"^\s*\d+[.)]\s+")
REASON_RE = re.compile(r"\b(because|so|since)\b", re.IGNORECASE)
DETERMINERS = {"the", "a", "an", "this", "that", "it", "you", "we", "they", "there"}


def usage(msg):
    sys.stderr.write("ste-lint.py: %s\n" % msg)
    sys.stderr.write("usage: ste-lint.py --file <path> [--glossary <file>] "
                     "[--banned <file>] [--procedure-headings <a,b>] "
                     "[--profile prompt]\n")
    sys.exit(2)


def read_lines(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read().splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        sys.stderr.write("ste-lint.py: cannot read %s: %s\n" % (path, exc))
        sys.exit(20)


def split_sentences(text, line):
    """Yield (line, sentence) for each sentence in text that starts on `line`."""
    start = 0
    for m in SENTENCE_END_RE.finditer(text):
        yield line, text[start:m.end()].strip()
        start = m.end()
    tail = text[start:].strip()
    if tail:
        yield line, tail


def blocks(lines, procedure_headings):
    """Yield (line, text, is_procedure, is_numbered) for each paragraph or list item."""
    level_open = None  # level of the procedure heading in scope
    in_proc = False
    in_fence = False
    cur = None  # [line, text, is_procedure, is_numbered]

    def flush():
        nonlocal cur
        if cur and cur[1].strip():
            yield tuple(cur)
        cur = None

    for no, raw in enumerate(lines, 1):
        if FENCE_RE.match(raw):
            yield from flush()
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        h = HEADING_RE.match(raw)
        if h:
            yield from flush()
            level, title = len(h.group(1)), h.group(2).strip()
            if in_proc and level <= level_open:
                in_proc = False
            if title in procedure_headings:
                in_proc, level_open = True, level
            continue
        if not raw.strip():
            yield from flush()
            continue
        li = LIST_RE.match(raw)
        if li:
            yield from flush()
            cur = [no, li.group(2).strip(), in_proc, bool(NUMBERED_RE.match(raw))]
        elif cur:
            cur[1] += " " + raw.strip()
        else:
            cur = [no, raw.strip(), False, False]
    yield from flush()


def words_of(sentence):
    return [w for w in sentence.split() if w]


def clean(word):
    return re.sub(r"[^a-z']", "", word.lower())


def is_passive(sentence):
    ws = [clean(w) for w in words_of(sentence)]
    for i, w in enumerate(ws):
        if w in PASSIVE_AUX:
            for nxt in ws[i + 1:i + 3]:
                if len(nxt) > 2 and (nxt.endswith("ed") or nxt.endswith("en")):
                    return True
    return False


def whole_word(word, sentence):
    return re.search(r"(?<![\w'-])%s(?![\w'-])" % re.escape(word), sentence, re.IGNORECASE)


def load_banned(path):
    return [l.strip().lower() for l in read_lines(path) if l.strip() and not l.lstrip().startswith("#")]


def load_glossary(path):
    """Return a list of (synonym, term), or None when the file is missing."""
    if not os.path.isfile(path):
        return None
    pairs = []
    for l in read_lines(path):
        m = GLOSSARY_RE.match(l)
        if m:
            term = m.group(1).strip()
            for syn in m.group(2).split(","):
                if syn.strip():
                    pairs.append((syn.strip().lower(), term))
    return pairs


def duplicate_term(path):
    """Return the first term defined twice in the glossary (case-insensitive), or None."""
    seen = set()
    for l in read_lines(path):
        m = TERM_RE.match(l)
        if m:
            key = m.group(1).strip().lower()
            if key in seen:
                return m.group(1).strip()
            seen.add(key)
    return None


def esc(value):
    return value.replace("\\", "\\\\")


def parse_args(argv):
    opts = {"--file": None, "--glossary": None, "--banned": None, "--procedure-headings": None, "--profile": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a not in opts:
            usage("unknown option: %s" % a)
        if i + 1 >= len(argv):
            usage("%s needs a value" % a)
        opts[a] = argv[i + 1]
        i += 2
    if not opts["--file"]:
        usage("--file is required")
    if opts["--profile"] is not None and opts["--profile"] != "prompt":
        usage("unknown profile: %s" % opts["--profile"])
    return opts


def word_start(word):
    return re.sub(r"[^a-z]", "", word.lower())


def non_imperative(text):
    ws = words_of(text)
    if not ws:
        return False
    first = word_start(ws[0])
    if first in DETERMINERS:
        return True
    if len(first) > 3 and (first.endswith("ed") or first.endswith("ing")
                           or (first.endswith("s") and not first.endswith("ss"))):
        return True
    return is_passive(text)


def multi_instruction(sentence, starters):
    parts = re.split(r";|, then\b| and then\b", sentence)
    if len(parts) >= 2:
        return True
    ws = words_of(sentence)
    for i, w in enumerate(ws[:-1]):
        if clean(w) == "and" and word_start(ws[i + 1]) in starters:
            return True
    return False


def lint_prompt(lines, headings, banned, glossary):
    findings, warnings = [], []
    items = list(blocks(lines, headings))
    starters = {word_start(t.split()[0]) for _l, t, p, n in items if (p or n) and t.split()}
    starters.discard("")
    for line, text, proc, num in items:
        step = proc or num
        if step and non_imperative(text):
            findings.append(("non-imperative-step", line, text, ""))
        for sline, sentence in split_sentences(text, line):
            for b in banned:
                if whole_word(b, sentence):
                    findings.append(("banned-word", sline, sentence, ""))
            for syn, term in glossary or []:
                if whole_word(syn, sentence):
                    findings.append(("glossary-synonym", sline, sentence, term))
            if REASON_RE.search(sentence):
                continue
            n = len(words_of(sentence))
            if step and n > PROCEDURE_MAX:
                warnings.append(("procedure-length", sline, sentence, ""))
            elif not step and n > DESCRIPTION_MAX:
                warnings.append(("description-length", sline, sentence, ""))
            if multi_instruction(sentence, starters):
                warnings.append(("multi-instruction", sline, sentence, ""))
    return findings, warnings


def main(argv):
    opts = parse_args(argv)
    headings = (tuple(h.strip() for h in opts["--procedure-headings"].split(",") if h.strip())
                if opts["--procedure-headings"] is not None else DEFAULT_HEADINGS)
    lines = read_lines(opts["--file"])
    banned = load_banned(opts["--banned"] or DEFAULT_BANNED)
    glossary = load_glossary(opts["--glossary"]) if opts["--glossary"] else None

    prompt = opts["--profile"] == "prompt"
    if prompt and opts["--glossary"] and os.path.isfile(opts["--glossary"]):
        dup = duplicate_term(opts["--glossary"])
        if dup:
            sys.stderr.write("ste-lint.py: glossary defines %s twice\n" % dup)
            return 2
    warnings = []
    findings = []
    if prompt:
        findings, warnings = lint_prompt(lines, headings, banned, glossary)
        lines = []
    for line, text, proc, _num in blocks(lines, headings):
        for sline, sentence in split_sentences(text, line):
            n = len(words_of(sentence))
            if proc and n > PROCEDURE_MAX:
                findings.append(("procedure-length", sline, sentence, ""))
            elif not proc and n > DESCRIPTION_MAX:
                findings.append(("description-length", sline, sentence, ""))
            if proc and is_passive(sentence):
                findings.append(("passive-procedure", sline, sentence, ""))
            for b in banned:
                if whole_word(b, sentence):
                    findings.append(("banned-word", sline, sentence, ""))
            for syn, term in glossary or []:
                if whole_word(syn, sentence):
                    findings.append(("glossary-synonym", sline, sentence, term))

    for rule, sline, sentence, sugg in findings:
        print("FINDING=%s|%d|%s|%s" % (rule, sline, esc(sentence), esc(sugg)))
    for rule, sline, sentence, sugg in warnings:
        print("WARN=%s|%d|%s|%s" % (rule, sline, esc(sentence), esc(sugg)))
    print("FINDINGS=%d" % len(findings))
    if prompt:
        print("WARNINGS=%d" % len(warnings))
    print("GLOSSARY=%s" % (esc(opts["--glossary"]) if glossary is not None else "none"))
    print("OUTCOME=%s" % ("findings" if findings else "clean"))
    return 10 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
