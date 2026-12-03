#!/usr/bin/env bash
# Tests for claude/core/hooks/squad-validate.py and squad_pylib.snapshot_sha256.
# Plain bash 3.2 + python3; writes only under a temp dir.
# Usage: scripts/test-squad-validate.sh
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
V="$REPO_ROOT/claude/core/hooks/squad-validate.py"
HOOKS="$REPO_ROOT/claude/core/hooks"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-squad-validate TMP
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   - $1"; else FAIL=$((FAIL+1)); echo "FAIL - $1 (expected [$2], got [$3])"; fi; }
run() {  # run <schema> <json>  -> "rc/outcome/path"
  printf '%s' "$2" > "$TMP/doc.json"
  local out rc
  out="$(python3 "$V" --schema "$1" --file "$TMP/doc.json" 2>/dev/null)"; rc=$?
  echo "$rc/$(printf '%s\n' "$out" | sed -n 's/^OUTCOME=//p')/$(printf '%s\n' "$out" | sed -n 's/^ERROR_PATH=//p')"
}

ISSUE='{"key":"A-1","title":"t","description":"d","comments":[{"author_role":"reporter","created":"c","body":"b"}],"source":{"tracker":"github","url":"u"},"fields":{"x":"y"},"labels":["l"]}'
check "V-1 valid issue shape" "0/valid/" "$(run issue-shape "$ISSUE")"
check "V-2 extra top-level key" '10/invalid/$.foo' "$(run issue-shape '{"key":"A","title":"t","description":"d","comments":[],"source":{"tracker":"a","url":"b"},"foo":1}')"
check "V-3 enum violation path" '10/invalid/$.comments[0].author_role' "$(run issue-shape '{"key":"A","title":"t","description":"d","comments":[{"author_role":"boss","created":"c","body":"b"}],"source":{"tracker":"a","url":"b"}}')"
check "V-4 fields value not string" '10/invalid/$.fields.x' "$(run issue-shape '{"key":"A","title":"t","description":"d","comments":[],"source":{"tracker":"a","url":"b"},"fields":{"x":1}}')"
check "V-5 missing nested required" '10/invalid/$.source.url' "$(run issue-shape '{"key":"A","title":"t","description":"d","comments":[],"source":{"tracker":"a"}}')"

RR='{"schema_version":0,"ticket_key":"A-1","snapshot_sha256":"abc","verdict":"ready","counts":{"blockers":0,"guesses":0,"inferred":0},"blockers":[],"guesses":[],"inferred":[],"patch":[{"op":"set","path":"p","value":"v"}],"ste_findings":[{"rule":"r","line":1,"sentence":"s","suggestion":"x"}],"rendered_markdown":"m"}'
check "V-6 valid readiness result" "0/valid/" "$(run readiness-result "$RR")"
NOSHA="$(printf '%s' "$RR" | python3 -c 'import json,sys; d=json.load(sys.stdin); del d["snapshot_sha256"]; print(json.dumps(d))')"
check "V-7 missing snapshot_sha256" '10/invalid/$.snapshot_sha256' "$(run readiness-result "$NOSHA")"
check "V-8 wrong integer type" '10/invalid/$.ste_findings[0].line' "$(run readiness-result "$(printf '%s' "$RR" | sed 's/"line":1/"line":"1"/')")"
check "V-9 boolean is not integer" '10/invalid/$.counts.blockers' "$(run readiness-result "$(printf '%s' "$RR" | sed 's/"blockers":0,"guesses"/"blockers":true,"guesses"/')")"
check "V-10 bad patch op" '10/invalid/$.patch[0].op' "$(run readiness-result "$(printf '%s' "$RR" | sed 's/"op":"set"/"op":"del"/')")"

DRAFT='{"key":"D-1","title":"t","description":"d","comments":[],"source":{"tracker":"a","url":"b"},"meta":{"draft_key":"k","blocked_by":[],"labels":[],"parent":"P"}}'
check "V-11 valid draft" "0/valid/" "$(run draft "$DRAFT")"
check "V-12 draft meta null optional" '10/invalid/$.meta.project' "$(run draft "$(printf '%s' "$DRAFT" | sed 's/"parent":"P"/"project":null/')")"
check "V-13 draft missing meta" '10/invalid/$.meta' "$(run draft '{"key":"D","title":"t","description":"d","comments":[],"source":{"tracker":"a","url":"b"}}')"

# hardening (#566)
check "V-21 extra key in closed nested object" '10/invalid/$.meta.extra' "$(run draft "$(printf '%s' "$DRAFT" | sed 's/"parent":"P"/"extra":1/')")"
check "V-22 non-string item in string array" '10/invalid/$.meta.labels[1]' "$(run draft "$(printf '%s' "$DRAFT" | sed 's/"labels":\[\]/"labels":["a",3]/')")"
check "V-23 missing meta.draft_key" '10/invalid/$.meta.draft_key' "$(run draft "$(printf '%s' "$DRAFT" | sed 's/"draft_key":"k",//')")"
# unsupported schema type: run a copy of the validator beside a custom schema
mkdir -p "$TMP/u/hooks" "$TMP/u/schemas"
cp "$V" "$TMP/u/hooks/squad-validate.py"
printf '%s' '{"type":"tuple"}' > "$TMP/u/schemas/draft.schema.json"
printf '%s' '{}' > "$TMP/u/doc.json"
UOUT="$(python3 "$TMP/u/hooks/squad-validate.py" --schema draft --file "$TMP/u/doc.json" 2>/dev/null)"; URC=$?
check "V-24 unsupported type exits 20" 20 "$URC"
check "V-25 unsupported type reason" "REASON=unsupported-schema" "$UOUT"

# exit codes 2 and 20
python3 "$V" --schema nope --file "$TMP/doc.json" >/dev/null 2>&1; check "V-14 unknown schema exits 2" 2 $?
python3 "$V" --schema draft >/dev/null 2>&1; check "V-15 missing --file exits 2" 2 $?
python3 "$V" --schema draft --file "$TMP/missing.json" >/dev/null 2>&1; check "V-16 unreadable file exits 20" 20 $?
printf '{bad' > "$TMP/bad.json"
python3 "$V" --schema draft --file "$TMP/bad.json" >/dev/null 2>&1; check "V-17 invalid JSON exits 20" 20 $?

# snapshot_sha256: key order does not matter, non-ASCII kept
printf '%s' '{"a":1,"b":{"x":"é","y":2}}' > "$TMP/s1.json"
printf '%s' '{"b":{"y":2,"x":"é"},"a":1}' > "$TMP/s2.json"
sha() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import squad_pylib; print(squad_pylib.snapshot_sha256(sys.argv[2]))' "$HOOKS" "$1"; }
H1="$(sha "$TMP/s1.json")"; H2="$(sha "$TMP/s2.json")"
check "V-18 same hash for different key order" "$H1" "$H2"
check "V-19 hash is 64 lowercase hex" "64" "$(printf '%s' "$H1" | grep -cE '^[0-9a-f]{64}$' | sed 's/1/64/')"
EXP="$(printf '%s' '{"a":1,"b":{"x":"é","y":2}}' | shasum -a 256 | cut -d' ' -f1)"
check "V-20 hash matches compact sorted UTF-8 form" "$EXP" "$H1"

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" -eq 0 ]
