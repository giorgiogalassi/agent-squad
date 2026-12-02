#!/usr/bin/env bash
# Tests for claude/core/hooks/apply-readiness and trackers/github/update-ticket.sh (#539).
# Uses scripts/gh-shim/gh in write mode on a temp copy of scripts/fixtures/read-ticket/;
# never real GitHub. Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-apply-readiness TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/novault"
H="$REPO_ROOT/claude/core/hooks"
AR="$H/apply-readiness"
export PATH="$REPO_ROOT/scripts/gh-shim:$PATH"
export GH_SHIM_LOG="$TMP/gh.log"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }
O='<!-- squad:readiness -->'; C='<!-- /squad:readiness -->'

DEFAULT_CFG='{"memory":"repo","apply":true,"github":{"repo":"acme/widgets"}}'
# fresh <name> [config-json]: a repo-mode project and a writable copy of the fixtures.
fresh() {
  P="$TMP/$1"; rm -rf "$P" "$TMP/fx"; mkdir -p "$P/.squad"; git -C "$P" init -q -b main
  P="$(cd "$P" && pwd -P)"
  printf '%s\n' "${2:-$DEFAULT_CFG}" > "$P/.squad/config.json"
  cp -R "$REPO_ROOT/scripts/fixtures/read-ticket" "$TMP/fx"
  export GH_SHIM_FIXTURES="$TMP/fx" GH_SHIM_WRITES=1
  unset GH_SHIM_EDIT_FAIL GH_SHIM_EDIT_NOOP
  : > "$GH_SHIM_LOG"
}
# mkresult <verdict> <patch-json> [key]: result.json for the ticket as it is now.
mkresult() {
  local key="${3:-12}" tf sha
  tf="$(cd "$P" && bash "$H/read-ticket" "$key" | sed -n 's/^TICKET_FILE=//p')"
  [ -f "$tf" ] || return 1
  sha="$(python3 -I -c 'import sys; sys.path.insert(0,sys.argv[1]); import squad_pylib; print(squad_pylib.snapshot_sha256(sys.argv[2]))' "$H" "$tf")"
  jq -n --arg k "$key" --arg s "$sha" --arg v "$1" --argjson p "$2" '{schema_version:0,ticket_key:$k,snapshot_sha256:$s,verdict:$v,
    counts:{blockers:0,guesses:0,inferred:0},blockers:[],guesses:[],inferred:[],patch:$p,ste_findings:[],rendered_markdown:""}' > "$TMP/result.json"
  : > "$GH_SHIM_LOG"
}
section() { jq -n --arg t "$1" '[{op:"append",path:"description",value:("'"$O"'\n"+$t+"\n'"$C"'")}]'; }
run() { OUT="$(cd "$P" && bash "$AR" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
writes() { grep -c 'issue edit' "$GH_SHIM_LOG"; }
body() { jq -r .body "$TMP/fx/issue-12.json"; }

# AR-1 apply on, unchanged ticket: body edit and label call recorded, READBACK=ok
fresh p1; mkresult blocked "$(section S1)"
run --result "$TMP/result.json"
check "AR-1 exit 0" 0 "$RC"
check "AR-1 OUTCOME" applied "$(kv OUTCOME "$OUT")"
check "AR-1 CHANGED" yes "$(kv CHANGED "$OUT")"
check "AR-1 READBACK" ok "$(kv READBACK "$OUT")"
check "AR-1 KEY" 12 "$(kv KEY "$OUT")"
grep -q 'issue edit 12 --repo acme/widgets --title Add the thing --body-file' "$GH_SHIM_LOG"; check "AR-1 body edit recorded" 0 $?
grep -q 'issue edit 12 .*--add-label blocked' "$GH_SHIM_LOG"; check "AR-1 label call recorded" 0 $?
check "AR-1 no rejected call" 0 "$(grep -c REJECTED "$GH_SHIM_LOG")"
check "AR-1 body holds one section" 1 "$(body | grep -c -F "$O")"
check "AR-1 original text kept" 1 "$(body | grep -c 'Do the thing')"
check "AR-1 blocked label added" 1 "$(jq '[.labels[].name] | map(select(. == "blocked")) | length' "$TMP/fx/issue-12.json")"

# AR-2 re-apply of the same result: stale, no write
: > "$GH_SHIM_LOG"
run --result "$TMP/result.json"
check "AR-2 old result exits 10" 10 "$RC"
check "AR-2 REASON stale" stale "$(kv REASON "$OUT")"
check "AR-2 OUTCOME" refused "$(kv OUTCOME "$OUT")"
check "AR-2 no write" 0 "$(writes)"

# AR-3 a fresh result applied again replaces the marked section; unblocked removes the label
mkresult ready "$(section S2)"
run --result "$TMP/result.json"
check "AR-3 exit 0" 0 "$RC"
check "AR-3 READBACK" ok "$(kv READBACK "$OUT")"
check "AR-3 one marked section" 1 "$(body | grep -c -F "$O")"
check "AR-3 new text, old text gone" "1 0" "$(body | grep -c S2) $(body | grep -c S1)"
check "AR-3 blocked label removed" 0 "$(jq '[.labels[].name] | map(select(. == "blocked")) | length' "$TMP/fx/issue-12.json")"
grep -q 'issue edit 12 .*--remove-label blocked' "$GH_SHIM_LOG"; check "AR-3 unblocked call recorded" 0 $?

# AR-4 the body changed after the verdict: stale, nothing written
fresh p4; mkresult blocked "$(section S1)"
jq '.body = "Changed by someone."' "$TMP/fx/issue-12.json" > "$TMP/n.json" && mv "$TMP/n.json" "$TMP/fx/issue-12.json"
: > "$GH_SHIM_LOG"
run --result "$TMP/result.json"
check "AR-4 exit 10" 10 "$RC"
check "AR-4 REASON stale" stale "$(kv REASON "$OUT")"
check "AR-4 no write" 0 "$(writes)"
check "AR-4 body untouched" "Changed by someone." "$(body)"

# AR-5 apply off: repo config without apply, then apply false; no write
fresh p5 '{"memory":"repo","github":{"repo":"acme/widgets"}}'; mkresult blocked "$(section S1)"
run --result "$TMP/result.json"
check "AR-5 default off exits 10" "10 apply-off" "$RC $(kv REASON "$OUT")"
check "AR-5 no write" 0 "$(writes)"
printf '{"memory":"repo","apply":false,"github":{"repo":"acme/widgets"}}\n' > "$P/.squad/config.json"
run --result "$TMP/result.json"
check "AR-5 apply false exits 10" "10 apply-off" "$RC $(kv REASON "$OUT")"
check "AR-5 no gh call at all" 0 "$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')"

# AR-6 a tracker without a write verb (jira): exit 10, no write
fresh p6 '{"memory":"repo","apply":true,"tracker":"jira","jira":{"site":"x.atlassian.net"}}'; mkresult blocked "$(section S1)" 2>/dev/null
jq -n '{schema_version:0,ticket_key:"PROJ-1",snapshot_sha256:"00",verdict:"blocked",counts:{blockers:0,guesses:0,inferred:0},blockers:[],guesses:[],inferred:[],patch:[],ste_findings:[],rendered_markdown:""}' > "$TMP/result.json"
run --result "$TMP/result.json"
check "AR-6 exit 10 no-write-verb" "10 no-write-verb" "$RC $(kv REASON "$OUT")"
check "AR-6 no gh call" 0 "$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')"

# AR-7 --dry-run writes nothing and lists the ops; it still checks staleness
fresh p7; mkresult blocked "$(section S1 | jq -c '. + [{op:"set",path:"title",value:"New title"}]')"
run --result "$TMP/result.json" --dry-run
check "AR-7 exit 0" 0 "$RC"
check "AR-7 OUTCOME" dry-run "$(kv OUTCOME "$OUT")"
check "AR-7 OPS" 2 "$(kv OPS "$OUT")"
check "AR-7 OP lines" "OP=append|description OP=set|title" "$(printf '%s\n' "$OUT" | grep '^OP=' | tr '\n' ' ' | sed 's/ $//')"
check "AR-7 CHANGED" no "$(kv CHANGED "$OUT")"
check "AR-7 no write" 0 "$(writes)"
check "AR-7 no mutating call" 0 "$(grep -c -E 'issue edit|REJECTED' "$GH_SHIM_LOG")"
jq '.body = "Changed."' "$TMP/fx/issue-12.json" > "$TMP/n.json" && mv "$TMP/n.json" "$TMP/fx/issue-12.json"
run --result "$TMP/result.json" --dry-run
check "AR-7 dry-run on a stale ticket exits 10" "10 stale" "$RC $(kv REASON "$OUT")"

# AR-8 failed body write: APPLIED_OPS/FAILED_OP, exit 20, no label call
fresh p8; mkresult blocked "$(section S1)"; export GH_SHIM_EDIT_FAIL=body
run --result "$TMP/result.json"
check "AR-8 exit 20" 20 "$RC"
check "AR-8 APPLIED_OPS" 0 "$(kv APPLIED_OPS "$OUT")"
check "AR-8 FAILED_OP" 0 "$(kv FAILED_OP "$OUT")"
check "AR-8 no label call" 0 "$(grep -c -- '-label' "$GH_SHIM_LOG")"

# AR-9 failed label call after the write: exit 20
fresh p9; mkresult blocked "$(section S1)"; export GH_SHIM_EDIT_FAIL=label
run --result "$TMP/result.json"
check "AR-9 exit 20" 20 "$RC"
check "AR-9 REASON" label-failed "$(kv REASON "$OUT")"

# AR-10 read-back mismatch: the write is not visible
fresh p10; mkresult blocked "$(section S1)"; export GH_SHIM_EDIT_NOOP=1
run --result "$TMP/result.json"
check "AR-10 exit 20" 20 "$RC"
check "AR-10 READBACK mismatch" mismatch "$(kv READBACK "$OUT")"

# AR-11 ticket not found passes the reader's exit 10 through
fresh p11; mkresult blocked "[]" >/dev/null
jq '.ticket_key = "99"' "$TMP/result.json" > "$TMP/n.json" && mv "$TMP/n.json" "$TMP/result.json"
run --result "$TMP/result.json"
check "AR-11 not found exits 10" "10 not-found" "$RC $(kv REASON "$OUT")"
fresh p11b; mkresult blocked "[]"; export GH_SHIM_AUTH=none
run --result "$TMP/result.json"
check "AR-11 reader exit 20 passes through" 20 "$RC"
unset GH_SHIM_AUTH

# AR-12 an empty patch still sets the label; no body edit
fresh p12; mkresult ready "[]"
run --result "$TMP/result.json"
check "AR-12 exit 0, readback ok" "0 ok" "$RC $(kv READBACK "$OUT")"
check "AR-12 no title/body edit" 0 "$(grep -c -- '--body-file' "$GH_SHIM_LOG")"

# AR-13 an illegal patch (labels path): exit 10, no write
fresh p13; mkresult blocked '[{"op":"set","path":"labels","value":"x"}]'
run --result "$TMP/result.json"
check "AR-13 exit 10" "10 illegal-path" "$RC $(kv REASON "$OUT")"
check "AR-13 no write" 0 "$(writes)"

# AR-14 --config is honoured; usage and bad input
fresh p14; mkresult blocked "$(section S1)"
printf '{"memory":"repo","apply":false}\n' > "$TMP/off.json"
run --result "$TMP/result.json" --config "$TMP/off.json"
check "AR-14 --config apply false exits 10" "10 apply-off" "$RC $(kv REASON "$OUT")"
run; check "AR-14 no --result exits 2" 2 "$RC"
run --result "$TMP/result.json" --bogus; check "AR-14 unknown flag exits 2" 2 "$RC"
run --result "$TMP/none.json"; check "AR-14 missing result exits 20" 20 "$RC"
echo '{}' > "$TMP/bad.json"; run --result "$TMP/bad.json"; check "AR-14 invalid result exits 10" "10 invalid-result" "$RC $(kv REASON "$OUT")"

# AR-16 update-ticket.sh alone: usage, fields refused, detached refusal
fresh p16
UT="$H/trackers/github/update-ticket.sh"
bash "$UT" >/dev/null 2>&1; check "AR-16 no args exits 2" 2 $?
bash "$UT" abc "$TMP/x" >/dev/null 2>&1; check "AR-16 non-numeric key exits 2" 2 $?
jq -n '{title:"T",description:"D",fields:{"Goal":"g"}}' > "$TMP/pf.json"
UOUT="$(cd "$P" && SQUAD_TRACKER_CONFIG="$P/.squad/config.json" bash "$UT" 12 "$TMP/pf.json" 2>/dev/null)"; RC=$?
check "AR-16 fields refused" "20 fields-unsupported" "$RC $(kv REASON "$UOUT")"
jq -n '{title:"T",description:"D",fields:{}}' > "$TMP/pf.json"
UOUT="$(cd "$P" && TRACKER_MODE=detached SQUAD_TRACKER_CONFIG="$P/.squad/config.json" bash "$UT" 12 "$TMP/pf.json" 2>/dev/null)"; RC=$?
check "AR-16 detached mode refuses the write" "20 gh-failed" "$RC $(kv REASON "$UOUT")"
check "AR-16 detached made no gh call" 0 "$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')"

# AR-15 vault mode (mapped project, chisel mode connected): apply defaults on
V="$TMP/vault"; rm -rf "$V"; mkdir -p "$V/projects/vp/.squad" "$V/projects/vp/.lore"
VP="$TMP/vproj"; rm -rf "$VP"; mkdir -p "$VP"; git -C "$VP" init -q -b main; VP="$(cd "$VP" && pwd -P)"
git -C "$VP" remote add origin https://github.com/acme/widgets.git
printf '{"vault_main":"direct","projects":{"%s":"vp"}}\n' "$VP" > "$V/lore-config.json"
echo '{"chisel":{"mode":"connected"},"state_labels":{"in_progress":"in-progress","in_review":"in-review","blocked":"blocked"}}' > "$V/projects/vp/.squad/chisel-config.json"
cp "$V/projects/vp/.squad/chisel-config.json" "$V/projects/vp/.lore/chisel-config.json"
vfresh() {  # vfresh [config-json]: vault project, no config unless given
  rm -rf "$TMP/fx"; cp -R "$REPO_ROOT/scripts/fixtures/read-ticket" "$TMP/fx"
  export GH_SHIM_FIXTURES="$TMP/fx" GH_SHIM_WRITES=1; unset GH_SHIM_EDIT_FAIL GH_SHIM_EDIT_NOOP
  rm -f "$V/projects/vp/.squad/config.json"
  [ -n "${1:-}" ] && printf '%s\n' "$1" > "$V/projects/vp/.squad/config.json"
  P="$VP"; export SECOND_BRAIN_PATH="$V"
}
vfresh; mkresult blocked "$(section S1)"
run --result "$TMP/result.json"
check "AR-15 vault, no config: on" "0 ok" "$RC $(kv READBACK "$OUT")"
vfresh '{"tracker":"github"}'; mkresult blocked "$(section S1)"
run --result "$TMP/result.json"
check "AR-15 vault, config without apply: on" "0 ok" "$RC $(kv READBACK "$OUT")"
vfresh '{"apply":false}'; mkresult blocked "$(section S1)"
run --result "$TMP/result.json"
check "AR-15 vault, apply false: off" "10 apply-off" "$RC $(kv REASON "$OUT")"
check "AR-15 vault, apply false: no write" 0 "$(writes)"
vfresh '{"apply":true}'; mkresult blocked "$(section S1)"
run --result "$TMP/result.json"
check "AR-15 vault, apply true: on" "0 ok" "$RC $(kv READBACK "$OUT")"
export SECOND_BRAIN_PATH="$TMP/novault"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
