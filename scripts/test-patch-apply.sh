#!/usr/bin/env bash
# Tests for claude/core/hooks/patch-apply.py (#539). Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-patch-apply TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
PA="$REPO_ROOT/claude/core/hooks/patch-apply.py"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }
O='<!-- squad:readiness -->'; C='<!-- /squad:readiness -->'

mk() {  # mk <description> <patch-json>: writes ticket.json and result.json
  jq -n --arg d "$1" '{key:"12",title:"T",description:$d,status:"open",labels:["x"],fields:{},comments:[],subtasks:[],links:[],source:{tracker:"github",url:"u"}}' > "$TMP/ticket.json"
  jq -n --argjson p "$2" '{patch:$p}' > "$TMP/result.json"
  rm -f "$TMP/out.json"
}
run() { OUT="$(python3 "$PA" --ticket "$TMP/ticket.json" --patch "$TMP/result.json" --out "$TMP/out.json" 2>"$TMP/err")"; RC=$?; }
o() { jq -r "$1" "$TMP/out.json"; }

# PA-1 append on a body without a section
mk "Body." "[{\"op\":\"append\",\"path\":\"description\",\"value\":\"$O\\nS1\\n$C\"}]"
run
check "PA-1 exit 0" 0 "$RC"
check "PA-1 OUTCOME" applied "$(kv OUTCOME "$OUT")"
check "PA-1 OPS" 1 "$(kv OPS "$OUT")"
check "PA-1 section appended after a blank line" "$(printf 'Body.\n\n%s\nS1\n%s' "$O" "$C")" "$(o .description)"

# PA-2 append replaces an existing section: exactly one marked section
mk "$(printf 'Body.\n\n%s\nOLD\n%s\n\nTail.' "$O" "$C")" "[{\"op\":\"append\",\"path\":\"description\",\"value\":\"$O\\nNEW\\n$C\"}]"
run
check "PA-2 exit 0" 0 "$RC"
check "PA-2 one open marker" 1 "$(o .description | grep -c -F "$O")"
check "PA-2 one close marker" 1 "$(o .description | grep -c -F "$C")"
check "PA-2 new text in, old out" "1 0" "$(o .description | grep -c NEW) $(o .description | grep -c OLD)"
check "PA-2 text around is kept" "Tail." "$(o .description | tail -n 1)"

# PA-3 set title and a field; add_item creates a field, then appends a line
mk "B" '[{"op":"set","path":"title","value":"New"},{"op":"set","path":"fields.Goal","value":"g"},{"op":"add_item","path":"fields.Notes","value":"one"},{"op":"add_item","path":"fields.Notes","value":"two"}]'
run
check "PA-3 exit 0" 0 "$RC"
check "PA-3 OPS" 4 "$(kv OPS "$OUT")"
check "PA-3 title" New "$(o .title)"
check "PA-3 fields" '{"Goal":"g","Notes":"one\ntwo"}' "$(jq -c .fields "$TMP/out.json")"
check "PA-3 labels untouched" '["x"]' "$(jq -c .labels "$TMP/out.json")"

# PA-4 empty patch: ticket copied
mk "B" '[]'
run
check "PA-4 exit 0, 0 ops" "0 0" "$RC $(kv OPS "$OUT")"

# PA-5 illegal ops: exit 10, REASON, OP index, nothing written (the first op is legal)
mk "B" '[{"op":"set","path":"title","value":"N"},{"op":"set","path":"labels","value":"x"}]'
run
check "PA-5 labels path exits 10" 10 "$RC"
check "PA-5 REASON" illegal-path "$(kv REASON "$OUT")"
check "PA-5 OP index" 1 "$(kv OP "$OUT")"
[ ! -e "$TMP/out.json" ]; check "PA-5 nothing written" 0 $?
mk "B" '[{"op":"delete","path":"title","value":"x"}]'
run; check "PA-6 unknown op exits 10" "10 illegal-op 0" "$RC $(kv REASON "$OUT") $(kv OP "$OUT")"
mk "B" '[{"op":"set","path":"status","value":"x"}]'
run; check "PA-7 path outside the list exits 10" "10 illegal-path" "$RC $(kv REASON "$OUT")"
mk "B" '[{"op":"append","path":"title","value":"x"}]'
run; check "PA-8 append on title exits 10" "10 illegal-op" "$RC $(kv REASON "$OUT")"
mk "B" '[{"op":"add_item","path":"description","value":"x"}]'
run; check "PA-9 add_item on description exits 10" "10 illegal-op" "$RC $(kv REASON "$OUT")"

# PA-10 unreadable input, unwritable out, usage
mk "B" '[]'; echo "not json" > "$TMP/ticket.json"
run; check "PA-10 bad ticket exits 20" 20 "$RC"
mk "B" '[]'
OUT="$(python3 "$PA" --ticket "$TMP/ticket.json" --patch "$TMP/result.json" --out "$TMP/nodir/out.json" 2>/dev/null)"; check "PA-11 unwritable out exits 20" 20 $?
python3 "$PA" --ticket "$TMP/ticket.json" >/dev/null 2>&1; check "PA-12 missing args exits 2" 2 $?
python3 "$PA" --bogus x >/dev/null 2>&1; check "PA-12 unknown flag exits 2" 2 $?

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
