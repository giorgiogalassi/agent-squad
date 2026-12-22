#!/usr/bin/env bash
# Tests for claude/hooks/squad-group-parse.sh (group evidence block). Bash 3.2.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
P="$REPO_ROOT/claude/hooks/squad-group-parse.sh"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-group-parse
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
IN="$TMPROOT/in.txt"
# run <text> <args...>: sets OUT, ERR, RC
run() {
  printf '%s' "$1" > "$IN"; shift
  OUT="$(bash "$P" --from "$IN" "$@" 2>"$TMPROOT/err")"; RC=$?; ERR="$(cat "$TMPROOT/err")"
}
key() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }
# bad_block <name> <stderr needle> <text> <args...>: exit 10 and stderr names the problem
bad_block() {
  local name="$1" needle="$2"; shift 2
  run "$@"
  check "$name: exit 10" 10 "$RC"
  grep -qF -- "$needle" <<<"$ERR" && ok "$name: stderr names it" || bad "$name: stderr [$ERR]"
}

GOOD=$'Done.\nPR: #9\n\n## Group evidence\n#12: proven | test-foo.sh "given x then y" fails on base, passes on branch\n#14: unproven | the second case still fails: a | b\n\n#15: proven | cmd ok\n\n## Fix responses\nB1: FIX\n'
run "$GOOD" --issues 12,14,15 --lead 12
check "valid: exit 0" 0 "$RC"
check "valid: PROVEN" "12,15" "$(key PROVEN)"
check "valid: UNPROVEN" "14" "$(key UNPROVEN)"
check "valid: LEAD_PROVEN" "yes" "$(key LEAD_PROVEN)"
check "valid: REASON" "14 the second case still fails: a | b" "$(key REASON)"
check "valid: OUTCOME/CHANGED" "unchanged/no" "$(key OUTCOME)/$(key CHANGED)"
grep -Eqv '^[A-Z_]+=' <<<"$OUT" && bad "stdout is KEY=value only" || ok "stdout is KEY=value only"

run $'## Group evidence\r\n#12: unproven | no\r\n#14: unproven | nope\r\n' --issues '#12,#14' --lead '#12'
check "lead unproven, CRLF, hashed ids: exit 0" 0 "$RC"
check "lead unproven: LEAD_PROVEN" "no" "$(key LEAD_PROVEN)"
check "lead unproven: PROVEN empty" "" "$(key PROVEN)"
check "lead unproven: one REASON per issue" $'12 no\n14 nope' "$(key REASON)"

B=$'## Group evidence\n#12: proven | t\n'
bad_block "no block" "no '## Group evidence'" $'Done.\n#12: proven | t\n' --issues 12,14 --lead 12
check "no block: keys still printed" "no" "$(key LEAD_PROVEN)"
bad_block "missing issue" "missing line for #14" "$B" --issues 12,14 --lead 12
bad_block "repeated issue" "repeated issue #12" "$B"$'#12: unproven | t\n#14: proven | t\n' --issues 12,14 --lead 12
bad_block "unknown issue" "#99 is not in the group" "$B"$'#14: proven | t\n#99: proven | t\n' --issues 12,14 --lead 12
bad_block "malformed verdict" "malformed line: #14: maybe | t" "$B"$'#14: maybe | t\n' --issues 12,14 --lead 12
bad_block "no evidence text" "malformed line: #14: proven |" "$B"$'#14: proven | \n' --issues 12,14 --lead 12
bad_block "stray prose in block" "malformed line: All good." "$B"$'#14: proven | t\nAll good.\n' --issues 12,14 --lead 12
bad_block "second block repeats" "repeated issue #12" "$B"$'#14: proven | t\n\n## Group evidence\n#12: proven | t\n' --issues 12,14 --lead 12

run $'## Group evidence\n#12: unproven | red\n#14: proven | t\n' --issues 12,14 --lead 12
check "unproven lead, proven follower: LEAD_PROVEN=no" "0/no/14/12" "$RC/$(key LEAD_PROVEN)/$(key PROVEN)/$(key UNPROVEN)"

run $'## Group evidence\n```\n#12: proven | t\n  ~~~\n#14: unproven | r\n```text\n' --issues 12,14 --lead 12
check "fence-only lines are skipped" "0/12/14" "$RC/$(key PROVEN)/$(key UNPROVEN)"

# --body: Closes lines must equal PROVEN, Refs lines must equal UNPROVEN
BODY="$TMPROOT/body.md"
EV=$'## Group evidence\n#12: proven | t\n#14: unproven | r\n'
body() { printf '%s\n## Summary\n%s' "$EV" "$1" > "$BODY"; }
body $'## Summary\r\nSee #14, refs elsewhere.\r\n\r\nCloses #12\r\nRefs #14\r\n'
run "$EV" --issues 12,14 --lead 12 --body "$BODY"
check "body matches (CRLF): exit 0" "0/12" "$RC/$(key PROVEN)"
body $'Closes #12\nCloses #14\n'
bad_block "body closes an unproven issue" "body: unexpected 'Closes #14'" "$EV" --issues 12,14 --lead 12 --body "$BODY"
grep -qF "body: missing 'Refs #14'" <<<"$ERR" && ok "body: names the missing Refs" || bad "missing Refs [$ERR]"
check "body mismatch: keys still printed" "12" "$(key PROVEN)"
body $'Refs #12\nRefs #14\n'
bad_block "body lost a Closes" "body: missing 'Closes #12'" "$EV" --issues 12,14 --lead 12 --body "$BODY"
grep -qF "body: unexpected 'Refs #12'" <<<"$ERR" && ok "body: names the extra Refs" || bad "extra Refs [$ERR]"
body $'Closes #12\nRefs #14\nCloses #99\n'
bad_block "body closes an outsider" "body: unexpected 'Closes #99'" "$EV" --issues 12,14 --lead 12 --body "$BODY"
# resume: the block is read from the PR body itself, another heading after it
body $'- a\n\nCloses #12\nRefs #14\n- Not acted on: x\n'
OUT="$(bash "$P" --from "$BODY" --body "$BODY" --issues 12,14 --lead 12 2>/dev/null)"; RC=$?
check "block and lines from one PR body" "0/12/14" "$RC/$(key PROVEN)/$(key UNPROVEN)"

# a closing keyword anywhere else in the body is a mismatch, in every form
for f in '- Fixes #14' '**Closes** #12' '**Closes:** #12' 'closed: owner/repo#14' 'Resolves GH-14' \
  'fix https://github.com/o/r/issues/14' 'Closes #12 ' 'Closes #12, fixes #99' 'see: RESOLVE #7'; do
  body $'Closes #12\nRefs #14\n'"$f"$'\n'
  bad_block "body form [$f]" "body: closing keyword outside a 'Closes #<n>' line: $f" "$EV" --issues 12,14 --lead 12 --body "$BODY"
done
body $'Closes #12\nRefs #14\nprefixes #3, fixed in 14 places, closes the gap; see GH-14\n'
run "$EV" --issues 12,14 --lead 12 --body "$BODY"
check "harmless text passes" "0" "$RC"

# the block must also parse out of the body
printf '%s\nCloses #12\nRefs #14\n' "$EV" > "$BODY"
bad_block "no heading after the block in the body" "body: evidence block: malformed line: Closes #12" "$EV" --issues 12,14 --lead 12 --body "$BODY"
printf 'Closes #12\nRefs #14\n' > "$BODY"
bad_block "body without the block" "body: evidence block: no '## Group evidence'" "$EV" --issues 12,14 --lead 12 --body "$BODY"

printf 'x' > "$IN"
usage() { local n="$1"; shift; OUT="$(bash "$P" "$@" 2>/dev/null)"; RC=$?; check "usage: $n: exit 2, no stdout" "2/" "$RC/$OUT"; }
usage "no --from" --issues 12 --lead 12
usage "no --issues" --from "$IN" --lead 12
usage "no --lead" --from "$IN" --issues 12,14
usage "lead not in group" --from "$IN" --issues 12,14 --lead 15
usage "bad issue id" --from "$IN" --issues 12,x --lead 12
usage "repeated --issues id" --from "$IN" --issues 12,12 --lead 12
usage "missing file" --from "$TMPROOT/none" --issues 12,14 --lead 12
usage "missing body file" --from "$IN" --issues 12,14 --lead 12 --body "$TMPROOT/none"
usage "unknown flag" --bogus
echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
