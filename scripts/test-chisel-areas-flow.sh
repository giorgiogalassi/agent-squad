#!/usr/bin/env bash
# End-to-end test of the scripted Chisel area path (#870): check-drafts -> ensure --labels ->
# create-ticket --extra-labels, run as the Chisel SKILL.md prose orders them, on fixture batches
# with a recording gh stub. Prose-only (not tested here): the LLM choosing the Area line, the
# summary and the detached handoff text; this test pins the inputs they read (labels.tsv, <Dn>.areas).
# Usage: scripts/test-chisel-areas-flow.sh   (bash 3.2, needs python3, jq)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-chisel-areas-flow TMP
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; test_lore_shim "$REPO_ROOT/lore" "$TMP/xdg"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM|GH_STUB)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
MK="$REPO_ROOT/scripts/fixtures/make-fixture.sh"
CA="$REPO_ROOT/claude/modules/readiness/hooks/chisel-areas.py"
SL="$REPO_ROOT/claude/core/hooks/squad-labels.sh"
CT="$REPO_ROOT/claude/core/hooks/create-ticket"
FX="$REPO_ROOT/scripts/fixtures/areas/config-13.json"

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOP'
#!/usr/bin/env bash
# Recording gh stub: every call is logged; label list answers GH_STUB_EXISTING (comma-separated).
line="gh"; for a in "$@"; do line="$line $a"; done
echo "$line" | tr '\n' ' ' >> "$GH_STUB_LOG"; echo >> "$GH_STUB_LOG"
names() { local o="" n IFS=,; for n in $1; do [ -n "$n" ] && o="$o${o:+,}{\"name\":\"$n\"}"; done; printf '%s' "$o"; }
case "$1 $2" in
  "repo view") echo '{"nameWithOwner":"fixture-owner/fixture-repo","defaultBranchRef":{"name":"main"}}' ;;
  "label list") echo "[$(names "${GH_STUB_EXISTING:-}")]" ;;
  "label create") ;;
  "issue create")
    n=$(( $(grep -c '^gh issue create' "$GH_STUB_LOG") + 100 ))
    echo "https://github.com/fixture-owner/fixture-repo/issues/$n" ;;
  "auth status") echo "Logged in" ;;
  "project view") echo '{"number":1}' ;;
  *) [ "$1" = "--version" ] && echo "gh version 2.95.0" ;;
esac
exit 0
EOP
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH" GH_STUB_LOG="$TMP/gh.log"

# fixture <connected|detached> <areas on|off>: sets P, V, S (state dir), B (batch dir)
fixture() {
  local out; out="$("$MK" "$1")" || return 1
  P="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"; V="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"
  S="$V/projects/fixture/.squad"; B="$S/drafts/batch-20261222-100000"; mkdir -p "$B"
  printf '{"apply":true}\n' > "$S/config.json"
  if [ "$2" = on ]; then
    python3 -I - "$FX" "$S/chisel-config.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))["chisel"]["areas"]
p = sys.argv[2]
c = json.load(open(p)); c["chisel"]["areas"] = a
json.dump(c, open(p, "w"))
PY
  fi
  : > "$GH_STUB_LOG"; rm -f "$TMP/ct-counter"
}
# draft <Dn> <description with \n>: a flat draft (no parent)
draft() {
  jq -n --arg dk "$1" --arg b "$(printf '%b' "$2")" \
    '{key:$dk,title:("t "+$dk),description:$b,comments:[],source:{tracker:"github",url:""},
      meta:{draft_key:$dk,blocked_by:[],labels:[],review_label:"needs-review"}}' > "$B/$1.json"
}
# flow: the connected Chisel path as SKILL.md orders it. Sets CHECK_RC, ENSURE_RC.
flow() {
  CHECK_RC=0; ENSURE_RC=-; local d extra
  CHECK_OUT="$(python3 -I "$CA" check-drafts --config "$S/chisel-config.json" --batch-dir "$B" 2>"$TMP/err")" || CHECK_RC=$?
  [ "$CHECK_RC" = 0 ] || return 0
  if [ -f "$B/labels.tsv" ]; then
    (cd "$P" && SECOND_BRAIN_PATH="$V" bash "$SL" ensure --labels "$B/labels.tsv" >/dev/null 2>&1); ENSURE_RC=$?
  fi
  for d in D2 D3; do
    extra=""; [ -f "$B/$d.areas" ] && extra="--extra-labels $B/$d.areas"
    (cd "$P" && SECOND_BRAIN_PATH="$V" bash "$CT" --draft "$B/$d.json" --batch-dir "$B" --blocked-label blocked $extra >/dev/null 2>&1)
  done
}
creates() { grep -c '^gh issue create' "$GH_STUB_LOG"; }
lcreates() { grep -c '^gh label create area:' "$GH_STUB_LOG"; }
create_of() { grep '^gh issue create' "$GH_STUB_LOG" | grep -- "--title t $1"; }

# 1. areas off: nothing of the area path runs, create calls carry no area label
fixture connected off
draft D2 'Body\nKind: behaviour'; draft D3 'Body\nKind: fix'
export GH_STUB_EXISTING="needs-review,in-progress,in-review,blocked"
flow
check "L13 off: check-drafts exits 0, unchanged" "0/1" "$CHECK_RC/$(printf '%s\n' "$CHECK_OUT" | grep -c '^OUTCOME=unchanged')"
check "L13 off: no labels.tsv, no .areas file, no ensure --labels" "0/-" "$(find "$B" \( -name '*.areas' -o -name labels.tsv \) | wc -l | tr -d ' ')/$ENSURE_RC"
check "L13 off: two issues created" 2 "$(creates)"
check "L13 off: no area label created or applied" 0 "$(grep -c 'area:' "$GH_STUB_LOG")"
check "L13 off: no label create at all" 0 "$(grep -c '^gh label create' "$GH_STUB_LOG")"
check "L13 off: D2 labels are the bump and review labels only" "--label enhancement --label needs-review" "$(create_of D2 | sed 's/.*Kind: behaviour //; s/ *$//')"

# 2. invalid Area line: exit 10, no label and no issue created
fixture connected on
draft D2 'Body\nKind: behaviour\nArea: nope'; draft D3 'Body\nKind: fix\nArea: okf'
flow
check "L13 invalid: check-drafts exits 10" 10 "$CHECK_RC"
check "L13 invalid: stderr names the draft and value" 1 "$(grep -c "D2: unknown area 'nope'" "$TMP/err")"
check "L13 invalid: no issue create, no label create, no ensure" "0/0/-" "$(creates)/$(lcreates)/$ENSURE_RC"
check "L13 invalid: no gh write call at all" 0 "$(grep -cE '^gh (issue create|label create)' "$GH_STUB_LOG")"

# 3. valid lines: the label is created before the first issue, D2 carries it, D3 (none) does not
fixture connected on
draft D2 'Body\nKind: behaviour\nArea: okf'; draft D3 'Body\nKind: fix\nArea: none'
export GH_STUB_EXISTING="needs-review,in-progress,in-review,blocked"
flow
check "L13 valid: check-drafts ok, ensure ok" "0/0" "$CHECK_RC/$ENSURE_RC"
check "L13 valid: area:okf created once" 1 "$(grep -c '^gh label create area:okf ' "$GH_STUB_LOG")"
LBL="$(grep -n '^gh label create area:okf ' "$GH_STUB_LOG" | head -1 | cut -d: -f1)"
ISS="$(grep -n '^gh issue create' "$GH_STUB_LOG" | head -1 | cut -d: -f1)"
[ -n "$LBL" ] && [ -n "$ISS" ] && [ "$LBL" -lt "$ISS" ]; check "L13 valid: label create precedes the first issue create" 0 $?
check "L13 valid: D2 create carries area:okf" 1 "$(create_of D2 | grep -c -- '--label area:okf')"
check "L13 valid: D3 (Area: none) carries no area label" 0 "$(create_of D3 | grep -c 'area:')"
check "L13 valid: D3 labels are the bump and review labels only" "--label bug --label needs-review" "$(create_of D3 | sed 's/.*Area: none //; s/ *$//')"

# 4. label already in the repo: not created again, still applied
fixture connected on
draft D2 'Body\nKind: behaviour\nArea: okf'; draft D3 'Body\nKind: fix\nArea: none'
export GH_STUB_EXISTING="needs-review,in-progress,in-review,blocked,area:okf"
flow
check "L13 existing label: no area label create, D2 still carries it" "0/1" "$(lcreates)/$(create_of D2 | grep -c -- '--label area:okf')"

# 5. detached: check-drafts writes what the batch entry and handoff read; ensure --labels makes no tracker call
fixture detached on
draft D2 'Body\nKind: behaviour\nArea: okf'; draft D3 'Body\nKind: fix\nArea: none'
python3 -I "$CA" check-drafts --config "$S/chisel-config.json" --batch-dir "$B" > "$TMP/det.out" 2>&1; rc=$?
check "L13 detached: check-drafts applied" "0/1" "$rc/$(grep -c '^OUTCOME=applied' "$TMP/det.out")"
check "L13 detached: labels.tsv lists area:okf, D2.areas holds it" "area:okf/area:okf" "$(cut -f1 "$B/labels.tsv")/$(cat "$B/D2.areas")"
check "L13 detached: Area: none draft has an empty .areas file" 0 "$(wc -c < "$B/D3.areas" | tr -d ' ')"
: > "$GH_STUB_LOG"
(cd "$P" && SECOND_BRAIN_PATH="$V" bash "$SL" ensure --labels "$B/labels.tsv" >/dev/null 2>&1); rc=$?
check "L13 detached: ensure --labels exits 0 with no gh call" "0/0" "$rc/$(wc -l < "$GH_STUB_LOG" | tr -d ' ')"
fixture detached on
draft D2 'Body\nKind: behaviour\nArea: nope'
python3 -I "$CA" check-drafts --config "$S/chisel-config.json" --batch-dir "$B" >/dev/null 2>&1; rc=$?
check "L13 detached: invalid Area refused too" 10 "$rc"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
