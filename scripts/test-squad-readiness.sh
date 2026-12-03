#!/usr/bin/env bash
# Tests for claude/modules/readiness/hooks/squad-readiness.sh (the `## Readiness` section of an issue
# body) and for LABEL_STATE_MACHINE.md row L10 (Chisel adds `blocked` at creation
# for an unresolved readiness blocker; BLOCKERS > 0 is the signal Chisel acts on).
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/claude/modules/readiness/hooks/squad-readiness.sh"
G="$REPO_ROOT/claude/core/hooks/readiness-gate.sh"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-squad-readiness TMP
PASS=0; FAIL=0
check() {  # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   - $1"
  else FAIL=$((FAIL+1)); echo "FAIL - $1"; echo "  expected: $2"; echo "  actual:   $3"; fi
}
key() { sed -n "s/^$1=//p" <<<"$OUT" | head -n 1; }

cat > "$TMP/reader.md" <<'EOS'
## Issue D1

### What this proposes
Persist jobs.

### Guessed
- the jobs table columns

### Inferred from code
- none

### Blockers
- schema: the jobs table columns are not defined.
- public API shape: the exit codes are not defined.

## Issue D2

### What this proposes
Rename a flag.

### Blockers
none

## Issue D3

### Blockers
- none
EOS
mkbody() { printf 'Title body line\n\nAcceptance criteria\n- one\n' > "$TMP/$1.md"; }
run() {  # run <body-name> <key> <mode>
  OUT="$(bash "$S" apply --body "$TMP/$1.md" --reader "$TMP/reader.md" --key "$2" --mode "$3" 2>"$TMP/err")"; RC=$?
}
sections() { grep -c '^## Readiness$' "$TMP/$1.md"; }

# blockers, connected
mkbody a; run a D1 connected
check "apply: rc/outcome/changed/blockers" "0/applied/yes/2" "$RC/$(key OUTCOME)/$(key CHANGED)/$(key BLOCKERS)"
check "apply: one section" "1" "$(sections a)"
check "apply: connected marker" "1" "$(grep -c '^Readiness: blocked (2)$' "$TMP/a.md")"
check "apply: no detached marker" "0" "$(grep -c '^Blocked: readiness$' "$TMP/a.md")"
check "apply: reader heading dropped" "0" "$(grep -c '^## Issue ' "$TMP/a.md")"
check "apply: other issue not leaked" "0" "$(grep -c 'Rename a flag' "$TMP/a.md")"
check "apply: body kept" "1" "$(grep -c '^- one$' "$TMP/a.md")"

# replace, not append (same key twice, then a different key)
run a D1 connected
check "re-run is unchanged" "0/unchanged/no" "$RC/$(key OUTCOME)/$(key CHANGED)"
check "re-run keeps one section" "1" "$(sections a)"
run a D2 connected
check "re-run with new result: blockers" "0/0" "$RC/$(key BLOCKERS)"
check "re-run with new result: one section" "1" "$(sections a)"
check "re-run with new result: old marker gone" "0" "$(grep -c '^Readiness: blocked' "$TMP/a.md")"
check "re-run with new result: new content" "1" "$(grep -c 'Rename a flag' "$TMP/a.md")"
check "re-run with new result: old content gone" "0" "$(grep -c 'Persist jobs' "$TMP/a.md")"

# L10: BLOCKERS > 0 is what Chisel turns into the blocked label and the marker line
mkbody b; run b D2 connected
check "L10 no blocker: BLOCKERS=0 and no marker" "0/0" "$(key BLOCKERS)/$(grep -c '^Readiness: blocked' "$TMP/b.md")"
mkbody b; run b D3 connected
check "L10 '- none' is not a blocker" "0" "$(key BLOCKERS)"
mkbody b; run b D1 connected
check "L10 open blockers: BLOCKERS=2 and marker" "2/1" "$(key BLOCKERS)/$(grep -c '^Readiness: blocked (2)$' "$TMP/b.md")"

# detached marker
mkbody c; run c D1 detached
check "detached: marker" "1/0" "$(grep -c '^Blocked: readiness$' "$TMP/c.md")/$(grep -c '^Readiness: blocked' "$TMP/c.md")"
check "detached: one section" "1" "$(sections c)"

# a section followed by another section keeps the later one
printf 'Intro\n\n## Readiness\nold\n\n## Notes\nkeep me\n' > "$TMP/d.md"; run d D2 connected
check "later section kept" "1/1" "$(grep -c '^keep me$' "$TMP/d.md")/$(grep -c '^## Notes$' "$TMP/d.md")"
check "old section text gone" "0" "$(grep -c '^old$' "$TMP/d.md")"

# failures
mkbody e; cp "$TMP/e.md" "$TMP/e.before"; run e NOPE connected
check "unknown key: exit 10, body untouched" "10/same" "$RC/$(cmp -s "$TMP/e.md" "$TMP/e.before" && echo same || echo diff)"
bash "$S" apply --body "$TMP/e.md" --reader "$TMP/reader.md" --key D1 --mode other >/dev/null 2>&1; check "bad mode: exit 2" "2" "$?"
bash "$S" apply --body "$TMP/e.md" >/dev/null 2>&1; check "missing args: exit 2" "2" "$?"
bash "$S" apply --body "$TMP/none.md" --reader "$TMP/reader.md" --key D1 --mode connected >/dev/null 2>&1; check "unreadable body: exit 20" "20" "$?"
bash "$S" bogus >/dev/null 2>&1; check "unknown verb: exit 2" "2" "$?"

# premise line (#459): Chisel adds it, creating `### Blockers` when the block lacks it
cat > "$TMP/reader-nob.md" <<'EOS'
## Issue D1

### What this proposes
Reset the sort.

### Guessed
- none
- premise: no confirmed gap (P1)
EOS
python3 -I - "$TMP/reader-nob.md" <<'EOP'
import sys
p = sys.argv[1]
t = open(p).read().replace("- none\n- premise:", "- none\n\n### Blockers\n- premise:")
open(p, "w").write(t)
EOP
mkbody f; OUT="$(bash "$S" apply --body "$TMP/f.md" --reader "$TMP/reader-nob.md" --key D1 --mode connected 2>/dev/null)"
check "premise line under a created Blockers heading: BLOCKERS=1" "1" "$(key BLOCKERS)"
printf '## Issue D1\n\n### Blockers\n- premise: no confirmed gap (none)\n' > "$TMP/reader-only.md"
mkbody g; OUT="$(bash "$S" apply --body "$TMP/g.md" --reader "$TMP/reader-only.md" --key D1 --mode detached 2>/dev/null)"
check "premise-only block (reader failed): BLOCKERS=1 and marker" "1/1" "$(key BLOCKERS)/$(grep -c '^Blocked: readiness$' "$TMP/g.md")"

# readiness gate (#508): detached batch discovery skips `Blocked: readiness` entries
cat > "$TMP/batch.md" <<'EOS'
# Batch

## SQ-1: First
Context.

## SQ-2: Second
Blocked by: [SQ-1] First

## SQ-3: Third
Context.

Blocked: readiness

## Readiness
### Blockers
- schema: undefined.

## SQ-4: Fourth
Mentions Blocked: readiness inline only.
EOS
OUT="$(bash "$G" gate --batch "$TMP/batch.md" 2>/dev/null)"
check "L10 detached gate: SQ-3 skipped, others kept" "1/SQ-3" "$(key SKIPPED)/$(key SKIPPED_IDS)"
check "L10 detached gate: skip line names it" "Skipped 1 issue(s) blocked by readiness: SQ-3 (name one explicitly to run it)." "$(key SKIP_LINE)"
OUT="$(bash "$G" gate --batch "$TMP/batch.md" --named SQ-3 2>/dev/null)"
check "L10 detached gate: explicit /ralph SQ-3 override runs it" "0/" "$(key SKIPPED)/$(key SKIPPED_IDS)"
cat > "$TMP/batch2.md" <<'EOS'
## SQ-1: One
Context.

## SQ-3: Three
Context.

Blocked: readiness

## SQ-4: Four
Blocked by: [SQ-3] Three

## SQ-5: Five
Blocked by: [SQ-4] Four

## SQ-6: Six
Blocked by: [SQ-1] One
EOS
OUT="$(bash "$G" gate --batch "$TMP/batch2.md" 2>/dev/null)"
check "L10 gate dependents: SQ-3 skipped, SQ-4 and SQ-5 as dependents" "SQ-3/SQ-4,SQ-5/2" "$(key SKIPPED_IDS)/$(key SKIPPED_DEPENDENT_IDS)/$(key SKIPPED_DEPENDENTS)"
check "L10 gate dependents: skip line" "Skipped 1 issue(s) blocked by readiness: SQ-3; 2 dependent(s): SQ-4,SQ-5 (name one explicitly to run it)." "$(key SKIP_LINE)"
OUT="$(bash "$G" gate --batch "$TMP/batch2.md" --named SQ-4 2>/dev/null)"
check "L10 gate dependents: --named SQ-4 keeps SQ-4, SQ-3 still skipped, SQ-5 kept" "SQ-3//0" "$(key SKIPPED_IDS)/$(key SKIPPED_DEPENDENT_IDS)/$(key SKIPPED_DEPENDENTS)"
bash "$G" gate >/dev/null 2>&1; check "gate without --batch: exit 2" "2" "$?"
bash "$G" gate --batch "$TMP/none.md" >/dev/null 2>&1; check "gate unreadable batch: exit 20" "20" "$?"

# --- #534: typed counts and the `result` verb ---
SV="$REPO_ROOT/claude/core/hooks/squad-validate.py"
cat > "$TMP/reader2.md" <<'EOS'
## Issue T1

### What this proposes
Typed result.

### Guessed
- first guess
  continued on a second line
- second guess

### Inferred from code
- one inferred item

### Blockers
- none

## Issue T2

### Guessed
- none

### Blockers
- Schema : no field for X
  and more detail
- plain blocker without a colon
EOS
printf '{"key":"T1","title":"t","description":"d","comments":[],"source":{"tracker":"a","url":"b"}}' > "$TMP/ticket.json"
OUT="$(bash "$S" result --reader "$TMP/reader2.md" --key T1 --ticket "$TMP/ticket.json" --out "$TMP/r1.json" 2>/dev/null)"; RC=$?
check "result T1: exit and counts" "0/2/1/0/written/yes" "$RC/$(key GUESSES)/$(key INFERRED)/$(key BLOCKERS)/$(key OUTCOME)/$(key CHANGED)"
python3 "$SV" --schema readiness-result --file "$TMP/r1.json" >/dev/null; check "result T1: passes the validator" "0" "$?"
check "result T1: verdict ready" "ready" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["verdict"])' "$TMP/r1.json")"
check "result T1: ids and joined text" "G1:first guess continued on a second line:general|G2:second guess:general" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("|".join("%s:%s:%s"%(i["id"],i["text"],i["category"]) for i in d["guesses"]))' "$TMP/r1.json")"
check "result T1: ticket key, empty patch and findings, no heading" "T1/[]/[]/yes" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("%s/%s/%s/%s"%(d["ticket_key"],d["patch"],d["ste_findings"],"yes" if d["rendered_markdown"].lstrip().startswith("### What") else "no"))' "$TMP/r1.json")"
check "result T1: snapshot hash" "$(python3 -c 'import sys; sys.path.insert(0,sys.argv[1]); import squad_pylib as p; print(p.snapshot_sha256(sys.argv[2]))' "$REPO_ROOT/claude/core/hooks" "$TMP/ticket.json")" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["snapshot_sha256"])' "$TMP/r1.json")"
OUT="$(bash "$S" result --reader "$TMP/reader2.md" --key T2 --ticket "$TMP/ticket.json" --out "$TMP/r2.json" 2>/dev/null)"; RC=$?
check "result T2: counts" "0/0/0/2" "$RC/$(key GUESSES)/$(key INFERRED)/$(key BLOCKERS)"
check "result T2: blocked, category lower-cased, general fallback" "blocked/B1:schema:no field for X and more detail|B2:general:plain blocker without a colon" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["verdict"]+"/"+"|".join("%s:%s:%s"%(i["id"],i["category"],i["text"]) for i in d["blockers"]))' "$TMP/r2.json")"
python3 "$SV" --schema readiness-result --file "$TMP/r2.json" >/dev/null; check "result T2: passes the validator" "0" "$?"
bash "$S" result --reader "$TMP/reader2.md" --key NOPE --ticket "$TMP/ticket.json" --out "$TMP/r3.json" >/dev/null 2>&1; check "result missing key: exit 10" "10" "$?"
bash "$S" result --reader "$TMP/none.md" --key T1 --ticket "$TMP/ticket.json" --out "$TMP/r3.json" >/dev/null 2>&1; check "result unreadable reader: exit 20" "20" "$?"
bash "$S" result --reader "$TMP/reader2.md" --key T1 --ticket "$TMP/ticket.json" --out "$TMP/nodir/r.json" >/dev/null 2>&1; check "result unwritable out: exit 20" "20" "$?"
bash "$S" result --reader "$TMP/reader2.md" --key T1 --ticket "$TMP/ticket.json" >/dev/null 2>&1; check "result missing --out: exit 2" "2" "$?"
mkbody tb; OUT="$(bash "$S" apply --body "$TMP/tb.md" --reader "$TMP/reader2.md" --key T1 --mode connected 2>/dev/null)"
check "apply prints GUESSES and INFERRED" "2/1/0" "$(key GUESSES)/$(key INFERRED)/$(key BLOCKERS)"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
