#!/usr/bin/env bash
# Tests prompt-audit.py verbs `instr`, `protect` and `judge-parse`.
# Usage: scripts/test-prompt-audit-instr.sh   (bash 3.2, needs python3; no network)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/claude/modules/prompt-audit/hooks/prompt-audit.py"
PASS=0; FAIL=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-prompt-audit-instr T

ok()   { PASS=$((PASS+1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL $1"; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: wanted '$3' in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: unexpected '$3'" ;; *) ok "$1" ;; esac; }
py() { python3 -I "$SCRIPT" "$@"; }

# form NAME TEXT EXPECTED  (EXPECTED empty: no INSTR line)
form() {
  printf '%s\n' "$2" > "$T/f.md"
  OUT="$(py instr --file "$T/f.md")"
  if [ -z "$3" ]; then has "$1 negative" "$OUT" "INSTRS=0"; else has "$1 positive" "$OUT" "|$3|"; fi
}
form imperative "Keep the list short." imperative
form imperative "The list is short." ""
form modal "Agents must stay quiet." modal
form modal "Agents stay quiet." ""
form condition "Stop when the list is empty." condition
form condition "The list is empty." ""
form output "Output is a YAML block" output
form output "It returns only the verdict" output
form output "The block is a list." ""
form quantity "At most 3 per round." quantity
form quantity "Names are short." ""
form contract "The script ends with OUTCOME=ok" contract
form contract "The script exits 10 here" contract
form contract "The script is run with \`make test\`" contract
form contract "The script is plain." ""
printf '%s\n' '| Verb | Meaning |' '| --- | --- |' '| load | loads files |' > "$T/f.md"
OUT="$(py instr --file "$T/f.md")"
has "table-rule positive" "$OUT" "|table-rule|load ; loads files"
printf '%s\n' '| Name | Colour |' '| --- | --- |' '| sky | blue |' > "$T/f.md"
OUT="$(py instr --file "$T/f.md")"
has "table-rule negative" "$OUT" "INSTRS=0"

# prefix, order, frontmatter and fences skipped
printf -- '---\nname: x\ndescription: Never skip.\n---\n# Title\n\n```\nAlways run this\n```\n\nRun it first.\nA plain line.\n- Never push.\n' > "$T/f.md"
OUT="$(py instr --file "$T/f.md" --prefix B)"
has "prefix and line" "$OUT" "INSTR=B1|11|imperative|Run it first."
has "list item" "$OUT" "INSTR=B2|13|modal|Never push."
has "count" "$OUT" "INSTRS=2"
hasnt "frontmatter skipped" "$OUT" "Never skip"
py instr --file "$T/none.md" >/dev/null 2>&1; [ $? -eq 20 ] && ok "unreadable exits 20" || bad "unreadable exit"
py instr >/dev/null 2>&1; [ $? -eq 2 ] && ok "usage exits 2" || bad "usage exit"

# protect
printf 'Run `git status` now.\nRead docs/a.md and use Bash.\nSay "hello there" first.\nYou must not stop.\n' > "$T/b.md"
cp "$T/b.md" "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"; RC=$?
[ "$RC" -eq 0 ] && ok "unchanged exits 0" || bad "unchanged exit $RC"
has "no touch" "$OUT" "TOUCHED=0"
printf 'Run `git log` now.\nRead docs/a.md and use Bash.\nSay "hello there" first.\nYou must not stop.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"; RC=$?
[ "$RC" -eq 10 ] && ok "backtick change exits 10" || bad "backtick exit $RC"
has "command touched" "$OUT" "PROTECTED_TOUCH=1|command"
has "touch count" "$OUT" "TOUCHED=2"
printf 'Run `git status` now.\nRead docs/b.md and use Bash.\nSay "hello there" first.\nYou must not stop.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"
has "path touched" "$OUT" "PROTECTED_TOUCH=2|path"
printf 'Run `git status` now.\nRead docs/a.md and use Bash.\nSay "hi" first.\nYou must not stop.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"
has "quoted touched" "$OUT" "|quoted"
printf 'Run `git status` now.\nRead docs/a.md and use Bash.\nSay "hello there" first.\nYou should not stop.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"
has "modal touched" "$OUT" "PROTECTED_TOUCH=4|modal"
printf 'Run `git status` now.\nRead docs/a.md and use Read.\nSay "hello there" first.\nYou must not stop.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"
has "tool touched" "$OUT" "|tool-name"
printf -- '---\nname: x\n---\nBody.\n' > "$T/b.md"; printf -- '---\nname: y\n---\nBody.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"
has "frontmatter touched" "$OUT" "|frontmatter"
printf '```\nOUTCOME=<ok>\n```\nA cat.\n' > "$T/b.md"; printf '```\nOUTCOME=<done>\n```\nA cat.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"
has "template touched" "$OUT" "|template"
printf 'It does no work itself.\n' > "$T/b.md"; printf 'Works little.\n' > "$T/a.md"
OUT="$(py protect --before "$T/b.md" --after "$T/a.md")"
has "lint pattern touched" "$OUT" "|lint-pattern"
printf 'The cat sat.\n' > "$T/b.md"; printf 'A cat sat down.\n' > "$T/a.md"
py protect --before "$T/b.md" --after "$T/a.md" >/dev/null; [ $? -eq 0 ] && ok "prose rewrite is free" || bad "prose rewrite"
printf 'You must read the file and write the result.\n' > "$T/b.md"; printf 'You must read the file.\nYou must write the result.\n' > "$T/a.md"
py protect --before "$T/b.md" --after "$T/a.md" >/dev/null; [ $? -eq 0 ] && ok "split repeating a modal is free" || bad "split repeating a modal"
printf 'You must read the file.\nYou must write the result.\n' > "$T/b.md"; printf 'You should read the file and write the result.\n' > "$T/a.md"
py protect --before "$T/b.md" --after "$T/a.md" >/dev/null; [ $? -eq 10 ] && ok "changed modal kind is touched" || bad "changed modal kind"
py protect --before "$T/b.md" --after "$T/none.md" >/dev/null 2>&1; [ $? -eq 20 ] && ok "protect unreadable 20" || bad "protect unreadable"

# judge-parse
printf 'INSTR=B1|1|modal|Never push.\nINSTR=B2|2|imperative|Run it.\n' > "$T/before.txt"
printf 'INSTR=A1|1|modal|Should not push.\nINSTR=A2|2|imperative|Run it.\nINSTR=A3|3|modal|Always log.\n' > "$T/after.txt"
jp() { printf '%s\n' "$@" > "$T/judge.txt"; py judge-parse --before "$T/before.txt" --after "$T/after.txt" --judge "$T/judge.txt" 2>/dev/null; }
OUT="$(jp 'JUDGE=B1|weakened|never became should not' 'JUDGE=B2|same|kept' 'JUDGE=A3|added|new rule')"; RC=$?
[ "$RC" -eq 0 ] && ok "block is exit 0" || bad "block exit $RC"
has "weakened blocks" "$OUT" "VERDICT=block"
has "blocked counts weakened and added" "$OUT" "BLOCKED=2"
OUT="$(jp 'JUDGE=B1|same|kept' 'JUDGE=B2|same|kept')"; RC=$?
[ "$RC" -eq 0 ] && has "same passes" "$OUT" "VERDICT=pass" || bad "pass exit $RC"
has "pass blocked zero" "$OUT" "BLOCKED=0"
OUT="$(jp 'JUDGE=B1|same|split in two' 'JUDGE=B2|same|kept')"
has "split kept is pass" "$OUT" "VERDICT=pass"
jp 'JUDGE=B1|same|kept' >/dev/null; [ $? -eq 10 ] && ok "missing B-id exits 10" || bad "missing B-id"
jp 'JUDGE=B1|same|k' 'JUDGE=B2|maybe|k' >/dev/null; [ $? -eq 10 ] && ok "unknown value exits 10" || bad "unknown value"
jp 'JUDGE=B1|same|k' 'JUDGE=B1|same|k' 'JUDGE=B2|same|k' >/dev/null; [ $? -eq 10 ] && ok "duplicate exits 10" || bad "duplicate"
jp 'JUDGE=B1|added|k' 'JUDGE=B2|same|k' >/dev/null; [ $? -eq 10 ] && ok "added on B-id exits 10" || bad "added on B-id"
jp 'JUDGE=B1|same|k' 'JUDGE=B2|same|k' 'JUDGE=A1|same|k' >/dev/null; [ $? -eq 10 ] && ok "same on A-id exits 10" || bad "same on A-id"
jp 'JUDGE=B1|same|k' 'JUDGE=B2|same|k' 'JUDGE=Z9|added|k' >/dev/null; [ $? -eq 10 ] && ok "unknown id exits 10" || bad "unknown id"
jp 'B1 is same' 'JUDGE=B2|same|k' >/dev/null; [ $? -eq 10 ] && ok "stray line exits 10" || bad "stray line"
py judge-parse --before "$T/before.txt" --after "$T/after.txt" --judge "$T/none" >/dev/null 2>&1; [ $? -eq 20 ] && ok "judge unreadable 20" || bad "judge unreadable"
py judge-parse --before "$T/before.txt" >/dev/null 2>&1; [ $? -eq 2 ] && ok "judge usage 2" || bad "judge usage"

# plugin.json registers the agent
grep -q 'modules/prompt-audit/agents/instruction-judge.md' "$REPO_ROOT/claude/.claude-plugin/plugin.json" && ok "agent registered" || bad "agent not registered"
grep -q '^model: opus$' "$REPO_ROOT/claude/modules/prompt-audit/agents/instruction-judge.md" && ok "judge is opus" || bad "judge model"
grep -q '^tools: Read$' "$REPO_ROOT/claude/modules/prompt-audit/agents/instruction-judge.md" && ok "judge reads only" || bad "judge tools"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
