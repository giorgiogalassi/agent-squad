"""squad_pylib.py -- helpers shared by squad-retro.py and squad-atlas.py
(and squad-graph.py's callers): the progress.txt review parser and the
write-if-changed helper behind OUTCOME/CHANGED.

Imported with the hooks directory on sys.path; never run directly.
Python 3.8+ standard library only.
"""

import os
import re
import subprocess

ID = r"([A-Za-z]+-\d+|\d+)"
REVIEW_RE = re.compile(r"^\[#?" + ID + r"\]\s+(?:(\d{4}-\d{2}-\d{2})\s+)?review:\s+([A-Z_]+|incomplete)\s+r(\d+)\b(.*)$")
OBS_RE = re.compile(r"\b[Oo]bs:\s*(.*)$")


def unwrap(text):
    """Drop one pair of parentheses around the whole text."""
    if text.startswith("(") and text.endswith(")"):
        depth = 0
        for i, c in enumerate(text):
            depth += c == "("
            depth -= c == ")"
            if depth == 0:
                return text[1:-1].strip() if i == len(text) - 1 else text
    return text


def review_obs(rest):
    """Observations from the text after `rN`: the `Obs:` tail when present,
    else the whole trailing text."""
    rest = rest.strip().lstrip(".,;:-").strip()
    m = OBS_RE.search(rest)
    if m:
        obs = m.group(1).strip()
        if obs.endswith(")") and obs.count(")") > obs.count("("):
            obs = obs[:-1].rstrip()
        return obs
    return unwrap(rest)


def parse_review(line):
    """-> {issue, date, verdict, round, obs} for a review line, else None."""
    m = REVIEW_RE.match(line)
    if not m:
        return None
    return {"issue": m.group(1), "date": m.group(2), "verdict": m.group(3).upper(),
            "round": int(m.group(4)), "obs": review_obs(m.group(5))}


_MARK_RE = re.compile(r"\b((?:no|nothing|not)\s+)?(non-?blocking|blocking)\b\s*:?\s*", re.I)


def blocking_part(obs):
    """The part of a CHANGES_REQUESTED observation that blocks: text before
    any marker, plus segments introduced by `blocking:`; segments after
    `non-blocking:` (or `nothing blocking`) are dropped."""
    out, pos, keep = [], 0, True
    for m in _MARK_RE.finditer(obs):
        if keep:
            out.append(obs[pos:m.start()])
        pos = m.end()
        keep = not (m.group(1) or m.group(2).lower().startswith("non"))
    if keep:
        out.append(obs[pos:])
    return " ".join(s.strip() for s in out if s.strip())


def write_if_changed(path, text):
    """Write text to path; True when the content differs from what was there."""
    try:
        with open(path, encoding="utf-8") as f:
            if f.read() == text:
                return False
    except OSError:
        pass
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    return True


SQUAD_LORE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "squad-lore")


def squad_lore(args, env=None, timeout=180):
    """Run `squad-lore <args>`: (exit code, stdout). Its stderr (the fix message when Lore
    is missing, exit 20) passes through to ours. The exit code is returned unchanged."""
    try:
        p = subprocess.run([SQUAD_LORE] + list(args), stdout=subprocess.PIPE, stderr=None,
                           text=True, timeout=timeout, env=env)
    except (OSError, subprocess.TimeoutExpired):
        return 20, ""
    return p.returncode, p.stdout


def state_name(vault):
    """The vault's state directory name: the last part of STATE_DIR from `squad-lore resolve`."""
    env = dict(os.environ, SECOND_BRAIN_PATH=vault)
    rc, out = squad_lore(["resolve"], env=env)
    sd = ""
    for line in out.splitlines():
        if line.startswith("STATE_DIR="):
            sd = line.split("=", 1)[1].strip()
    return os.path.basename(sd.rstrip("/")) if sd else ".lore"


def state_dir(paths):
    """<vault>/projects/<name>/<state_dir> from resolved paths (STATE_DIR when
    present, else built from the vault's state directory name). "" when there is
    no project name (#441): callers refuse instead of writing under projects/."""
    if paths.get("STATE_DIR"):
        return paths["STATE_DIR"]
    vault = paths.get("VAULT_PATH") or ""
    name = paths.get("DISPLAY_NAME") or os.path.basename(paths.get("PROJECT_ROOT") or "")
    if not name:
        return ""
    return os.path.join(vault, "projects", name, state_name(vault))


def _project(paths):
    return paths.get("DISPLAY_NAME") or os.path.basename(paths.get("PROJECT_ROOT") or "")


def lore_root(paths, read=False):
    """`lore root` for the mapped project (#443): (rc, {KEY: value}). PR-mode vault:
    the project's session worktree (created on first write, never when read=True);
    direct and local-only vaults: the vault. rc 10 = no project or no write root."""
    vault, name = paths.get("VAULT_PATH") or "", _project(paths)
    if not vault or not name:
        return 10, {}
    argv = ["root", "--vault", vault, "--project", name] + (["--read"] if read else [])
    rc, out = squad_lore(argv)
    kv = {}
    for line in out.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            kv[k] = v
    return rc, kv


_LAST = {}


def commit_state(sub, message):
    """Commit <state dir>/<sub> (a file or folder) written after write_state_dir()
    through `lore commit`; a no-op in direct and local-only vaults. Warns on stderr
    and leaves the files in place when lore refuses or fails."""
    if not _LAST:
        return 0
    rc = commit_paths(_LAST["paths"], [os.path.join(_LAST["state"], sub)], message)
    if rc != 0:
        import sys
        sys.stderr.write("squad: vault commit not made (lore commit exit %s); %s is left uncommitted\n" % (rc, sub))
    return rc


def write_state_dir(paths):
    """The state directory a writer edits: lore root's STATE_DIR (the session worktree
    in a PR-mode vault). Remembers the root in paths["WROOT"] for commit_paths.
    "" when there is no write root (callers refuse, exit 10 or 20)."""
    rc, kv = lore_root(paths)
    if rc != 0 or not kv.get("STATE_DIR"):
        return ""
    paths["WROOT"] = kv.get("ROOT", "")
    _LAST.update(paths=paths, state=kv["STATE_DIR"])
    return kv["STATE_DIR"]


def read_state_dir(paths):
    """Where state is read from: the project's session worktree when one exists, else
    the vault checkout (lore root --read; nothing is created). "" without a project."""
    rc, kv = lore_root(paths, read=True)
    return kv.get("STATE_DIR", "") if rc == 0 else ""


def commit_paths(paths, targets, message):
    """Commit files a writer put under the write root (paths["WROOT"], set by
    write_state_dir) through `lore commit`. Only when that root is a session
    worktree: direct and local-only vaults keep their uncommitted behaviour.
    Returns 0 (nothing to do or committed) or the lore exit code."""
    root, vault, name = paths.get("WROOT") or "", paths.get("VAULT_PATH") or "", _project(paths)
    if not root or not name or os.path.realpath(root) == os.path.realpath(vault):
        return 0
    rels = [os.path.relpath(os.path.realpath(t), os.path.realpath(root)) for t in targets]
    argv = ["commit", "--vault", vault, "--project", name, "--message", message, "--paths"] + rels
    return squad_lore(argv)[0]


def snapshot_sha256(path):
    """SHA-256 of the issue-shape JSON at path, as lowercase hex: the document
    serialized with sort_keys, compact separators and ensure_ascii=False,
    encoded UTF-8. Key order in the file does not change the hash."""
    import hashlib
    import json
    with open(path, encoding="utf-8") as f:
        doc = json.load(f)
    text = json.dumps(doc, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _reader_block(text, key):
    """Lines of the `## Issue <key>` block (heading dropped), or None."""
    lines, on = [], False
    for line in text.split("\n"):
        if line.startswith("## Issue "):
            if on:
                break
            if line.rstrip() == "## Issue " + key:
                on = True
                continue
        if on:
            lines.append(line)
    return lines if on else None


def _reader_items(block, section):
    """Bullets under `### <section>`: each top-level `- ` bullet is one item,
    following non-blank, non-bullet or indented lines join it. `- none` and an
    empty section give no items."""
    items, inside, cur = [], False, None
    for line in block:
        if line.startswith("### "):
            inside = line.rstrip() == "### " + section
            cur = None
        elif not inside:
            continue
        elif line.startswith("- "):
            cur = [line[2:].strip()]
            items.append(cur)
        elif not line.strip():
            cur = None
        elif cur is not None:
            cur.append(line.strip())
    items = [" ".join(p for p in i if p) for i in items]
    return [i for i in items if not re.match(r"^none\.?$", i, re.I)]


def readiness_result(reader_path, key, ticket_path, out_path):
    """Write a readiness-result document (core/schemas/readiness-result) for
    `## Issue <key>` of the Reader output at reader_path; ticket_path is the
    issue-shape file hashed into snapshot_sha256. -> (guesses, inferred,
    blockers) counts. Raises KeyError when the key has no block, OSError or
    ValueError when a file cannot be read or written."""
    import json
    with open(reader_path, encoding="utf-8") as f:
        block = _reader_block(f.read(), key)
    if block is None:
        raise KeyError(key)
    sha = snapshot_sha256(ticket_path)

    def typed(prefix, texts, categorized):
        out = []
        for n, text in enumerate(texts, 1):
            cat, body = "general", text
            if categorized and ":" in text:
                head, rest = text.split(":", 1)
                cat, body = head.strip().lower() or "general", rest.strip()
            out.append({"id": "%s%d" % (prefix, n), "text": body, "category": cat})
        return out

    blockers = typed("B", _reader_items(block, "Blockers"), True)
    guesses = typed("G", _reader_items(block, "Guessed"), False)
    inferred = typed("I", _reader_items(block, "Inferred from code"), False)
    doc = {
        "schema_version": 0, "ticket_key": key, "snapshot_sha256": sha,
        "verdict": "blocked" if blockers else "ready",
        "counts": {"blockers": len(blockers), "guesses": len(guesses), "inferred": len(inferred)},
        "blockers": blockers, "guesses": guesses, "inferred": inferred,
        "patch": [], "ste_findings": [],
        "rendered_markdown": "\n".join(block).strip("\n"),
    }
    text = json.dumps(doc, indent=2, ensure_ascii=False) + "\n"
    with open(out_path, "w", encoding="utf-8") as f:
        f.write(text)
    return len(guesses), len(inferred), len(blockers)
