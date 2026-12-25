#!/usr/bin/env bash
# Tests that every file the squad puts in the vault state directory is declared (#767):
# `lore fold` commits each top-level, non-dotted file there, so an undeclared name would be
# committed without anyone deciding it. Plain bash 3.2; fixture vaults only.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-state-files
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t

# The declared names. A new state-dir file goes in exactly one list.
# COMMITTED: `lore fold` may commit it.
COMMITTED="architecture.md chisel-config.json cody-checkpoint.env config.json events.log
glossary.md graph-timeline.jsonl graph.html graph.json progress.txt ralph-run.md review-context.md
scout-cache.md session.log"
# LOCAL: never committed; not dotted, so it must be in SQUAD_LOCAL_ONLY_PATTERNS.
LOCAL="graph-cache.json"
# DIRS: subdirectories; fold does not enter them.
DIRS="adr atlas drafts forge inbox issues prd prompt-audit retro review-context-archive"

# scan <root>: "<name> <file>:<line>" for each state-dir name the plugin under <root> uses,
# plus "SCRATCH <path> <file>:<line>" for a per-process ($$) file fold would commit.
# It reads the three forms the plugin uses: a path in prose (.squad/x, <STATE_DIR>/x,
# <SQUAD_DIR>/x), a shell variable ($STATE_DIR/x, ${state}/x, $W/x, REL="x", mktemp -p) and a
# Python join or writer call, plus a join on a variable assigned from write_state_dir in the
# same function.
# Not seen: a name built at run time, a state dir held in any other variable name, a path
# built with +, an f-string, pathlib or tempfile, a relative write after cd into the state
# dir, and a Python variable used outside the function that assigned it.
scan() {
  python3 -I - "$1" <<'EOP'
import os, re, sys
SH = r'\$\{?(?:W|RD|SD|STATE_DIR|SQUAD_STATE_DIR|SQUAD_DIR|SQUAD_DIR_R|V_DIR|V_STATE|SQUAD|state|state_dir)\}?"?/'
PATTERNS = [
    r'(?:\.squad|STATE_DIR[>}]?|SQUAD_DIR[>}]?|<state_dir>)/([A-Za-z0-9_.-]+)',
    SH + r'([A-Za-z0-9_.-]+)',
    r'\bREL="([A-Za-z0-9_.-]+)"',
    r'os\.path\.join\((?:sd|sdir|squad_dir|state_dir|knowledge_dir\(paths\)),\s*"([^"/]+)"',
    r'(?:write_file|default_state_file)\(\w+,\s*"([^"/]+)"',
]
for root, dirs, files in os.walk(sys.argv[1]):
    dirs[:] = [d for d in dirs if d not in ("evals", "__pycache__")]
    for f in sorted(files):
        path = os.path.join(root, f)
        text = open(path, encoding="utf-8", errors="ignore").read()
        rel = os.path.relpath(path, sys.argv[1])
        # $W is also the usual name of a mktemp work directory: not the state dir there.
        scratch_w = re.search(r'\bW="\$\(mktemp', text)
        shell = not f.endswith((".md", ".py"))
        held = []  # Python variables assigned from write_state_dir in the current function
        for n, line in enumerate(text.splitlines(), 1):
            if f.endswith(".py"):
                if re.match(r'\s*def ', line):
                    held = []
                m = re.match(r'\s*(\w+)\s*=\s*(?:\w+\.)?write_state_dir\(', line)
                if m:
                    held.append(m.group(1))
                for v in held:
                    for m in re.finditer(r'os\.path\.join\(%s,\s*"([^"/]+)"' % v, line):
                        if not m.group(1).startswith("."):
                            print("%s %s:%d" % (m.group(1), rel, n))
            if shell:
                # mktemp -p <state dir> makes a non-dotted name unless the template is dotted.
                m = re.search(r'\bmktemp\b.*?\s-p\s*"?(%s?)(?=["\s)]|$)' % SH, line)
                if m and not re.search(r'[\s/]"?\.[A-Za-z0-9_-]*\.?X{3}', line):
                    print("SCRATCH %s %s:%d" % (m.group(1).rstrip('"'), rel, n))
            if scratch_w:
                line = re.sub(r'\$\{?W\}?"?/', "", line)
            for p in PATTERNS:
                for m in re.finditer(p, line):
                    name = m.group(1).rstrip(".")
                    if name and not name.startswith("."):
                        print("%s %s:%d" % (name, rel, n))
            if shell:
                for m in re.finditer(r'"([^"]*\.\$\$)[^"]*"|=([^" ;]*\.\$\$)', line):
                    s = m.group(1) or m.group(2)
                    base = s.rsplit("/", 1)[-1]
                    if not (s.startswith("${TMPDIR") or ".tmp." in s or base.startswith(".")):
                        print("SCRATCH %s %s:%d" % (s, rel, n))
EOP
}
# undeclared <root>: one message per name in no list and per committable scratch file.
undeclared() {
  local known
  known=" $(printf '%s ' $COMMITTED $LOCAL $DIRS)"
  scan "$1" | while read -r name at rest; do
    if [ "$name" = SCRATCH ]; then
      echo "$rest: per-process file $at would be committed by lore fold: give it a dotted name"
    else
      case "$known" in *" $name "*) ;; *)
        echo "$at: undeclared state-dir name '$name'. Local-only: give it a dotted name (SCRIPT_CONTRACT.md, State-dir files). To be committed: add it to COMMITTED (a folder: DIRS) in scripts/test-state-files.sh" ;;
      esac
    fi
  done
}

check "every state-dir name the squad uses is declared" "" "$(undeclared "$REPO_ROOT/claude")"
found=" $(scan "$REPO_ROOT/claude" | cut -d' ' -f1 | sort -u | tr '\n' ' ')"
for n in ralph-run.md cody-checkpoint.env graph.json graph-cache.json chisel-config.json review-context.md; do
  case "$found" in *" $n "*) ok "the scan sees $n" ;; *) bad "the scan misses $n" ;; esac
done

# A future writer is caught, in each form.
mkdir -p "$TMPROOT/new/hooks" "$TMPROOT/new/skills"
printf 'echo x > "$W/new-shell.lock"\n' > "$TMPROOT/new/hooks/a.sh"
printf 'p = os.path.join(sd, "new-python.json")\n' > "$TMPROOT/new/hooks/b.py"
printf 'Write `.squad/new-prose.md`.\n' > "$TMPROOT/new/skills/SKILL.md"
printf 'B="$W/$REL.bak.$$"\n' > "$TMPROOT/new/hooks/c.sh"
printf 'Write the lock to `<SQUAD_DIR>/new-local.lock`.\n' > "$TMPROOT/new/skills/lock.md"
printf 'echo x > "${state}/new-brace.lock"\necho x > "$state_dir/new-lower.lock"\necho x > "${SQUAD_DIR}"/new-quoted.lock\nt="$(mk%s -p "$STATE_DIR")"\n' temp > "$TMPROOT/new/hooks/d.sh"
printf 'def a(paths):\n    d = lib.write_state_dir(paths)\n    return os.path.join(d, "new-cache.json")\ndef b(d):\n    return os.path.join(d, "other-dir.json")\n' > "$TMPROOT/new/hooks/e.py"
out="$(undeclared "$TMPROOT/new")"
for n in new-shell.lock new-python.json new-prose.md '$W/$REL.bak.$$' new-local.lock \
  new-brace.lock new-lower.lock new-quoted.lock 'per-process file $STATE_DIR ' new-cache.json; do
  case "$out" in *"$n"*) ok "a new $n is reported" ;; *) bad "a new $n is not reported: $out" ;; esac
done
case "$out" in *other-dir.json*) bad "a join outside the state dir is reported" ;; *) ok "a join outside the state dir is not reported" ;; esac

# The lists against the real fold: COMMITTED is committed; LOCAL, dotted and temp names are not.
V="$TMPROOT/vault"; S="$V/projects/p/.lore"
mkdir -p "$S"; git -C "$V" init -q
printf '# Status\n' > "$V/projects/p/status.md"
git -C "$V" add -A; git -C "$V" commit -qm init
for n in $COMMITTED $LOCAL .dotted-scratch x.tmp.1; do echo x > "$S/$n"; done
SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore" fold --vault "$V" --project p >/dev/null 2>"$TMPROOT/err"
check "fold exits 0" 0 "$?"
check "fold commits the COMMITTED names and nothing else" \
  "$(printf '%s\n' $COMMITTED | LC_ALL=C sort)" \
  "$(git -C "$V" ls-files "projects/p/.lore" | sed 's#.*/##' | LC_ALL=C sort)"

echo "---"; echo "passed: $PASS failed: $FAIL"
[ "$FAIL" -eq 0 ]
