#!/usr/bin/env bash
# Tests for claude/core/hooks/ste-lint.py. Plain bash 3.2 + python3; writes only
# under a temp dir. Usage: scripts/test-ste-lint.sh
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
L="$REPO_ROOT/claude/core/hooks/ste-lint.py"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-ste-lint TMP
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   - $1"; else FAIL=$((FAIL+1)); echo "FAIL - $1 (expected [$2], got [$3])"; fi; }
# lint <text> [extra args...] -> "rc" in $RC, stdout in $OUT
lint() {
  local text="$1"; shift
  printf '%s\n' "$text" > "$TMP/doc.md"
  OUT="$(python3 "$L" --file "$TMP/doc.md" "$@" 2>/dev/null)"; RC=$?
}
rules() { printf '%s\n' "$OUT" | sed -n 's/^FINDING=\([a-z-]*\)|.*/\1/p' | tr '\n' ','; }
key() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }

W21="one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty twentyone"
W20="one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty"
W26="$W21 a b c d e"
W25="$W20 a b c d e"

# procedure-length
lint "## What to do
- $W21." ; check "procedure-length triggers (21 words)" "10/procedure-length," "$RC/$(rules)"
lint "## What to do
- $W20." ; check "procedure-length passes (20 words)" "0/" "$RC/$(rules)"
# description-length
lint "$W26." ; check "description-length triggers (26 words)" "10/description-length," "$RC/$(rules)"
lint "$W25." ; check "description-length passes (25 words)" "0/" "$RC/$(rules)"
lint "## Context
- $W21." ; check "list under other heading is a description" "0/" "$RC/$(rules)"
# passive-procedure
lint "## What to do
- The file is deleted by the script." ; check "passive-procedure triggers" "10/passive-procedure," "$RC/$(rules)"
lint "## What to do
- Delete the file." ; check "passive-procedure passes (active)" "0/" "$RC/$(rules)"
lint "The file is deleted by the script." ; check "passive in a description is not flagged" "0/" "$RC/$(rules)"
lint "## Steps
- The file is not deleted." ; check "passive within two words" "10/passive-procedure," "$RC/$(rules)"
# banned-word
lint "Simply run the script." ; check "banned-word triggers (case-insensitive)" "10/banned-word," "$RC/$(rules)"
lint "Run the script." ; check "banned-word passes" "0/" "$RC/$(rules)"
lint "The justice rule applies." ; check "banned-word is whole word only" "0/" "$RC/$(rules)"
printf 'script\n# comment\n' > "$TMP/banned.txt"
lint "Run the script." --banned "$TMP/banned.txt" ; check "--banned replaces the default list" "10/banned-word," "$RC/$(rules)"
# glossary-synonym
printf -- '- ticket: a work item | avoid: card, issue\n- term: no synonyms here\n' > "$TMP/glossary.md"
lint "Update the card." --glossary "$TMP/glossary.md"
check "glossary-synonym triggers" "FINDING=glossary-synonym|1|Update the card.|ticket" "$(printf '%s\n' "$OUT" | grep '^FINDING=')"
check "glossary path reported" "$TMP/glossary.md" "$(key GLOSSARY)"
lint "Update the ticket." --glossary "$TMP/glossary.md" ; check "glossary-synonym passes" "0/" "$RC/$(rules)"
# summary lines
lint "Simply run it." ; check "FINDINGS count" "1" "$(key FINDINGS)"
check "OUTCOME findings" "findings" "$(key OUTCOME)"
lint "Run it." ; check "OUTCOME clean" "0/clean/0" "$RC/$(key OUTCOME)/$(key FINDINGS)"
# missing glossary
lint "Run the script." ; check "no --glossary gives GLOSSARY=none, exit 0" "0/none" "$RC/$(key GLOSSARY)"
lint "Run the script." --glossary "$TMP/missing.md" ; check "missing glossary file gives GLOSSARY=none" "0/none" "$RC/$(key GLOSSARY)"
lint "Simply update the card." --glossary "$TMP/missing.md" ; check "missing glossary disables only glossary-synonym" "10/banned-word," "$RC/$(rules)"
# line numbers and splitting
lint "Fine sentence.

Second one. Simply bad." ; check "line is the sentence start line" "banned-word|3" "$(printf '%s\n' "$OUT" | sed -n 's/^FINDING=\(banned-word|[0-9]*\)|.*/\1/p')"
lint "## What to do
- Run it. Simply stop.
- Go." ; check "list items and sentences split" "10/banned-word," "$RC/$(rules)"
lint '```
Simply a very long code line.
```' ; check "fenced code is skipped" "0/" "$RC/$(rules)"
lint "## Other
## What to do
- Go.
## After
- The file is deleted by it." ; check "procedure scope ends at next heading" "0/" "$RC/$(rules)"
lint "## Do it
- The file is deleted by it." --procedure-headings "Do it,Other" ; check "--procedure-headings override" "10/passive-procedure," "$RC/$(rules)"
# usage and I/O
python3 "$L" >/dev/null 2>&1; check "no --file is a usage error" "2" "$?"
python3 "$L" --file "$TMP/doc.md" --bogus >/dev/null 2>&1; check "unknown option is a usage error" "2" "$?"
python3 "$L" --file "$TMP/nope.md" >/dev/null 2>&1; check "unreadable file exits 20" "20" "$?"
python3 "$L" --file "$TMP/doc.md" --banned "$TMP/nope.txt" >/dev/null 2>&1; check "unreadable banned file exits 20" "20" "$?"
# no dictionary shipped
found="$(cd "$REPO_ROOT" && git ls-files | grep -Ei 'ste-?100|dictionary' | tr '\n' ' ')"
check "no STE dictionary file in the repo" "" "$found"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
