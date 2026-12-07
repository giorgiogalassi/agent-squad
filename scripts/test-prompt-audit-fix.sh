#!/usr/bin/env bash
# Tests prompt-audit.py verb `fix-gate` and the `fix` command of the skill.
# Usage: scripts/test-prompt-audit-fix.sh   (bash 3.2, needs python3, git; no network)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/claude/modules/prompt-audit/hooks/prompt-audit.py"
SKILL="$REPO_ROOT/claude/modules/prompt-audit/skills/prompt-audit/SKILL.md"
PASS=0; FAIL=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-prompt-audit-fix T

ok()   { PASS=$((PASS+1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL $1"; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: wanted '$3' in: $2" ;; esac; }
py() { python3 -I "$SCRIPT" "$@"; }

printf 'Never push.\nRun it first.\n' > "$T/orig.md"
printf 'Never push.\nRun it at the start.\n' > "$T/new.md"
j() { printf '%s\n' "$@"; }
j 'JUDGE=B1|same|k' 'JUDGE=B2|same|k' > "$T/same1.txt"
cp "$T/same1.txt" "$T/same2.txt"
j 'JUDGE=B1|same|k' 'JUDGE=B2|weakened|less force' > "$T/weak.txt"
j 'JUDGE=B1|dropped|gone' 'JUDGE=B2|dropped|gone' > "$T/drop.txt"
j 'JUDGE=B1|same|k' 'JUDGE=B2|same|k' 'JUDGE=A3|added|new' > "$T/add.txt"
j 'JUDGE=B1|same|k' > "$T/bad.txt"
gate() { py fix-gate --original "$T/orig.md" --rewritten "${R:-$T/new.md}" --judge1 "$1" --judge2 "$2" 2>/dev/null; }

OUT="$(gate "$T/same1.txt" "$T/same2.txt")"; RC=$?
[ "$RC" -eq 0 ] && has "pass" "$OUT" "GATE=pass" || bad "pass exit $RC"
OUT="$(gate "$T/same1.txt" "$T/weak.txt")"; RC=$?
[ "$RC" -eq 0 ] && ok "disagreement is exit 0" || bad "disagreement exit $RC"
has "run1 same run2 weakened blocks" "$OUT" "GATE=block"
has "disagreement reason" "$OUT" "REASON=disagreement"
OUT="$(gate "$T/weak.txt" "$T/weak.txt")"; has "weakened reason" "$OUT" "REASON=weakened"
OUT="$(gate "$T/drop.txt" "$T/drop.txt")"; has "dropped reason" "$OUT" "REASON=dropped"
printf 'Never push.\nRun it at the start.\nStop when empty.\n' > "$T/new3.md"
R="$T/new3.md" gate "$T/add.txt" "$T/add.txt" > "$T/o.txt"; has "added reason" "$(cat "$T/o.txt")" "REASON=added"
gate "$T/same1.txt" "$T/bad.txt" >/dev/null; [ $? -eq 10 ] && ok "malformed judge exits 10" || bad "malformed exit"
# protected touch blocks before any judge file is parsed (malformed judge is not reached)
printf 'Run `git status` now.\n' > "$T/po.md"; printf 'Run `git log` now.\n' > "$T/pn.md"
OUT="$(py fix-gate --original "$T/po.md" --rewritten "$T/pn.md" --judge1 "$T/bad.txt" --judge2 "$T/bad.txt" 2>/dev/null)"; RC=$?
[ "$RC" -eq 0 ] && has "protected blocks" "$OUT" "REASON=protected" || bad "protected exit $RC"
py fix-gate --original "$T/orig.md" >/dev/null 2>&1; [ $? -eq 2 ] && ok "usage exits 2" || bad "usage exit"
py fix-gate --original "$T/orig.md" --rewritten "$T/none" --judge1 "$T/same1.txt" --judge2 "$T/same2.txt" >/dev/null 2>&1
[ $? -eq 20 ] && ok "unreadable exits 20" || bad "unreadable exit"

# skill text: order and rules of the fix command
S="$(cat "$SKILL")"
has "skill has fix" "$S" "## Command: fix <path>"
has "skill uses fix-gate" "$S" "prompt-audit.py fix-gate"
has "skill flagged lines" "$S" "\`FINDING=\` and \`WARN=\` lines"
has "skill never commits" "$S" "does not commit"
has "skill runs judge twice" "$S" "Call the \`instruction-judge\` agent twice"
has "skill eval reminder" "$S" "claude plugin eval"
case "$S" in *"claude/evals/"*|*"scripts/squad-lint.sh"*) bad "skill names repo paths" ;; *) ok "skill names no repo paths" ;; esac
P5=$(printf '%s\n' "$S" | grep -n 'verb: protect\|prompt-audit.py protect' | head -1 | cut -d: -f1)
P7=$(printf '%s\n' "$S" | grep -n 'Call the `instruction-judge`' | head -1 | cut -d: -f1)
[ -n "$P5" ] && [ -n "$P7" ] && [ "$P5" -lt "$P7" ] && ok "protect precedes the judge" || bad "protect order"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
