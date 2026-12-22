#!/usr/bin/env bash
# Tier-1 tests for claude/core/hooks/squad-labels.sh. Plain bash 3.2; no bats, no jq.
#
# Usage: scripts/test-squad-labels.sh [path/to/squad-labels.sh]
#   An override path runs the same suite against a deliberately broken copy
#   (its directory must hold squad-common.sh and path-resolve.sh siblings).
#
# Row ids, in LABEL_STATE_MACHINE.md table order of the rows the script
# performs (the ids live in the doc; squad-lint.sh check 7 ties them):
#   L1  Create   (Chisel, connected)  -> verb `ensure`
#   L2  Claim    (Cody, connected)    -> verb `claim`
#   L3  PR opens (Cody, connected)    -> verb `review`
#   L4  Escalate (Ralph, connected)   -> verb `escalate`
#   L9  Out of review rounds (Ralph, connected) -> verb `needs-review`
#   L10 Block (readiness, connected)  -> verb `blocked`
#   L11 Unblock (readiness, connected) -> verb `unblocked`
# Test names are prefixed with the id: "L2 claim: exact argv", "L3 illegal:
# ...", "L4 idempotent: ...". Detached cases are prefixed "D-".
#
# The connected stub logs only MUTATING calls to $GH_SHIM_LOG (one line per
# call, argv joined by spaces, same format as scripts/gh-shim/gh); reads go
# to $GH_READ_LOG. Detached cases use the real shim, whose log must stay empty.
set -u
# Never write the real vault incident store.
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MK="$REPO_ROOT/scripts/fixtures/make-fixture.sh"
SUT="${1:-$REPO_ROOT/claude/core/hooks/squad-labels.sh}"
[ -f "$SUT" ] || { echo "error: $SUT not found" >&2; exit 2; }
SUT_DIR="$(cd "$(dirname "$SUT")" && pwd)"; SUT_NAME="$(basename "$SUT")"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-labels
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; test_lore_shim "$REPO_ROOT/lore" "$TMPROOT/xdg"
FIXROOTS=""
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() {  # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi
}

mkdir -p "$TMPROOT/core/hooks" "$TMPROOT/core/hooks-conn" "$TMPROOT/lore/hooks" "$TMPROOT/stubbin" "$TMPROOT/shimbin" "$TMPROOT/nojq"; cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$SUT_DIR/$SUT_NAME" "$SUT_DIR/squad-common.sh" "$SUT_DIR/squad-lore" "$TMPROOT/core/hooks/" 2>/dev/null \
  || { echo "error: override dir lacks squad-common.sh/path-resolve.sh" >&2; exit 2; }
# core/hooks-conn: same script, but path-resolve.sh is replaced by a stub that always
# reports connected (the real one needs jq to say "connected", and has its own
# tests), so config handling can be exercised with jq hidden or config missing.
cp "$TMPROOT/core/hooks/$SUT_NAME" "$TMPROOT/core/hooks/squad-common.sh" "$TMPROOT/core/hooks-conn/"
cat > "$TMPROOT/core/hooks-conn/path-resolve.sh" <<'EOP'
#!/usr/bin/env bash
echo "VAULT_PATH=$SECOND_BRAIN_PATH"; echo "PROJECT_ROOT=$PWD"
echo "DISPLAY_NAME=fixture"; echo "SQUAD_DIR=$SECOND_BRAIN_PATH/projects/fixture/.squad"
echo "TRACKER_MODE=connected"; echo "STATE_DIR=$SECOND_BRAIN_PATH/projects/fixture/.squad"
EOP
# squad-lore here answers `resolve` with that stub's output (same reason: no jq needed).
cat > "$TMPROOT/core/hooks-conn/squad-lore" <<'EOP'
#!/usr/bin/env bash
[ "${1:-}" = resolve ] && exec bash "$(dirname "$0")/path-resolve.sh"
exec "$(dirname "$0")/../hooks/squad-lore" "$@"
EOP
chmod +x "$TMPROOT/core/hooks-conn/squad-lore"
# nojq: every tool on the system PATH dirs except jq.
for d in /bin /usr/bin; do
  for f in "$d"/*; do
    b="${f##*/}"; [ "$b" = jq ] && continue
    [ -e "$TMPROOT/nojq/$b" ] || ln -s "$f" "$TMPROOT/nojq/$b" 2>/dev/null
  done
done
ln -s "$REPO_ROOT/scripts/gh-shim/gh" "$TMPROOT/shimbin/gh"
cat > "$TMPROOT/stubbin/gh" <<'EOP'
#!/usr/bin/env bash
# Recording gh stub. Reads answer from GH_STUB_LABELS (issue labels) and
# GH_STUB_EXISTING (repo labels), both comma-separated.
line="gh"; for a in "$@"; do line="$line $a"; done
json_names() {
  local out="" n IFS=,
  for n in $1; do [ -n "$n" ] && out="$out${out:+,}{\"name\":\"$n\"}"; done
  printf '%s' "$out"
}
case "$1 $2" in
  "repo view") echo "$line" >> "$GH_READ_LOG"; echo '{"nameWithOwner":"fixture-owner/fixture-repo"}' ;;
  "issue view") echo "$line" >> "$GH_READ_LOG"; echo "{\"labels\":[$(json_names "${GH_STUB_LABELS:-}")]}" ;;
  "label list")
    echo "$line" >> "$GH_READ_LOG"
    # Like gh: only the first --limit labels (default 30) are returned.
    lim=30; prev=""
    for a in "$@"; do [ "$prev" = "--limit" ] && lim="$a"; prev="$a"; done
    echo "[$(json_names "$(printf '%s' "${GH_STUB_EXISTING:-}" | tr ',' '\n' | head -n "$lim" | paste -sd, -)")]" ;;
  "issue edit"|"issue comment"|"label create"|"label edit")
    echo "$line" >> "$GH_SHIM_LOG"
    # GH_STUB_FAIL_CALL=N fails only the Nth write call in the log.
    [ "${GH_STUB_FAIL_CALL:-}" = "$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')" ] && exit 1
    exit "${GH_STUB_RC:-0}" ;;
  *) echo "$line" >> "$GH_SHIM_LOG"; exit 1 ;;
esac
EOP
chmod +x "$TMPROOT/stubbin/gh"
export GH_SHIM_LOG="$TMPROOT/writes.log" GH_READ_LOG="$TMPROOT/reads.log"

fixture() {  # fixture <connected|detached> [--labels-custom]
  local out; out="$("$MK" "$@")" || return 1
  F_ROOT="$(printf '%s\n' "$out" | sed -n 's/^FIXTURE_ROOT=//p')"
  F_PROJECT="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"
  F_VAULT="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"
  FIXROOTS="$FIXROOTS $F_ROOT"
  : > "$GH_SHIM_LOG"; : > "$GH_READ_LOG"
}
# lab <bindir> <args...>: sets RC, OUT, ERR; asserts stdout shape.
lab() {
  local bindir="$1"; shift
  (cd "$F_PROJECT" && SECOND_BRAIN_PATH="$F_VAULT" PATH="${LAB_PATH:-$bindir:$PATH}" \
    bash "$TMPROOT/${LAB_HOOKS:-core/hooks}/$SUT_NAME" "$@" >"$TMPROOT/out" 2>"$TMPROOT/err")
  RC=$?; OUT="$(cat "$TMPROOT/out")"; ERR="$(cat "$TMPROOT/err")"
  if [ -n "$OUT" ] && printf '%s\n' "$OUT" | grep -Eqv '^[A-Z_]+='; then
    bad "stdout has non-KEY=value line: $(printf '%s' "$OUT" | grep -Ev '^[A-Z_]+=' | head -1)"
  else PASS=$((PASS+1)); fi
}
key() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }
writes() { cat "$GH_SHIM_LOG"; }
R="-R fixture-owner/fixture-repo"
C=stubbin

# ---- L1 ensure
fixture connected
GH_STUB_EXISTING="in-progress" lab "$TMPROOT/$C" ensure
check "L1 ensure: rc" 0 "$RC"
check "L1 ensure: creates only missing labels (exact argv)" \
"gh label create needs-review $R
gh label create in-review $R
gh label create blocked $R" "$(writes)"
check "L1 ensure: outcome" "applied/yes" "$(key OUTCOME)/$(key CHANGED)"
: > "$GH_SHIM_LOG"
GH_STUB_EXISTING="needs-review,in-progress,in-review,blocked" lab "$TMPROOT/$C" ensure
check "L1 idempotent: ensure" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
# ---- L1 ensure --labels (area labels, #868)
TAB="$(printf '\t')"
AL="$TMPROOT/areas.tsv"
printf 'area:okf%s0e8a16%sOKF area\narea:config%s1d76db%sNew config text\n\n' "$TAB" "$TAB" "$TAB" "$TAB" > "$AL"
ALL="needs-review,in-progress,in-review,blocked"
fixture connected
GH_STUB_EXISTING="$ALL,area:config,area:old" lab "$TMPROOT/$C" ensure --labels "$AL"
check "L1 labels: creates only the missing one" "gh label create area:okf $R --color 0e8a16 --description OKF area" "$(writes)"
check "L1 labels: keys" "0/area:okf//applied" "$RC/$(key LABELS_CREATED)/$(key LABELS_UPDATED)/$(key OUTCOME)"
: > "$GH_SHIM_LOG"
GH_STUB_EXISTING="$ALL,area:config,area:old" lab "$TMPROOT/$C" ensure --labels "$AL" --sync
check "L1 labels sync: updates existing, never area:old" "gh label create area:okf $R --color 0e8a16 --description OKF area
gh label edit area:config $R --color 1d76db --description New config text" "$(writes)"
check "L1 labels sync: keys" "area:okf/area:config" "$(key LABELS_CREATED)/$(key LABELS_UPDATED)"
: > "$GH_SHIM_LOG"
GH_STUB_EXISTING="$ALL,area:okf,area:config" lab "$TMPROOT/$C" ensure --labels "$AL"
check "L1 labels: all present is unchanged" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
# More than 30 repo labels: the list call must pass --limit or labels past 30 look missing.
: > "$GH_SHIM_LOG"
MANY="$ALL"; for i in $(seq 1 40); do MANY="$MANY,filler-$i"; done
GH_STUB_EXISTING="$MANY,area:okf,area:config" lab "$TMPROOT/$C" ensure --labels "$AL"
check "L1 labels: >30 repo labels, existing area labels still seen" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
printf 'area:okf%s0e8a16\n' "$TAB" > "$TMPROOT/bad.tsv"
GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure --labels "$TMPROOT/bad.tsv"
check "L1 labels: malformed line exits 2, nothing created" "2/" "$RC/$(writes)"
check "L1 labels: stderr names the line" "1" "$(printf '%s' "$ERR" | grep -c 'line 1')"
printf '%s0e8a16%sx\n' "$TAB" "$TAB" > "$TMPROOT/bad.tsv"
GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure --labels "$TMPROOT/bad.tsv"
check "L1 labels: empty name exits 2" "2/" "$RC/$(writes)"
GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure --labels "$TMPROOT/missing.tsv"
check "L1 labels: unreadable file exits 2" "2/" "$RC/$(writes)"
GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure --sync
check "L1 labels: --sync without --labels exits 2" "2/" "$RC/$(writes)"
GH_STUB_EXISTING="needs-review" lab "$TMPROOT/$C" ensure --labels "$AL"
check "L1 labels: also runs the state-label step" "gh label create in-progress $R
gh label create in-review $R
gh label create blocked $R
gh label create area:okf $R --color 0e8a16 --description OKF area
gh label create area:config $R --color 1d76db --description New config text" "$(writes)"

fixture connected --labels-custom
GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure
check "L1 custom: ensure uses wip, skips review_label none" \
"gh label create wip $R
gh label create in-review $R
gh label create blocked $R" "$(writes)"

# jq hidden: names must still come from the config (wip), parsed without jq.
fixture connected --labels-custom
check "L1 jq hidden: precondition (jq not on PATH)" "" "$(PATH="$TMPROOT/nojq" command -v jq)"
LAB_HOOKS=core/hooks-conn LAB_PATH="$TMPROOT/$C:$TMPROOT/nojq" GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure
check "L1 jq hidden: config names (wip) used, no defaults" \
"gh label create wip $R
gh label create in-review $R
gh label create blocked $R" "$(writes)"
check "L1 one repo view per connected call" "1" "$(grep -c '^gh repo view' "$GH_READ_LOG" | tr -d ' ')"
# Missing config in connected mode: hard failure, no gh write.
fixture connected
rm -f "$F_VAULT/projects/fixture/.squad/chisel-config.json"
LAB_HOOKS=core/hooks-conn GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure
check "L1 missing config: exits 20, no gh write" "20/" "$RC/$(writes)"
check "L1 missing config: stderr names the config" "1" "$(printf '%s' "$ERR" | grep -c 'chisel-config.json')"
fixture connected
sed '/"in_review"/d' "$F_VAULT/projects/fixture/.squad/chisel-config.json" > "$TMPROOT/cfg" \
  && cp "$TMPROOT/cfg" "$F_VAULT/projects/fixture/.squad/chisel-config.json"
LAB_HOOKS=core/hooks-conn GH_STUB_EXISTING="" lab "$TMPROOT/$C" ensure
check "L1 missing state label: exits 20, no gh write" "20/" "$RC/$(writes)"

# ---- L2 claim
fixture connected
GH_STUB_LABELS="needs-review" lab "$TMPROOT/$C" claim --issue 7
check "L2 claim: rc/outcome" "0/applied/yes/7" "$RC/$(key OUTCOME)/$(key CHANGED)/$(key ISSUE)"
check "L2 claim: exact argv" "gh issue edit 7 $R --add-assignee @me --add-label in-progress" "$(writes)"
check "L2 claim: label sets" "needs-review|needs-review,in-progress" "$(key FROM_LABELS)|$(key TO_LABELS)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="in-progress" lab "$TMPROOT/$C" claim --issue 7
check "L2 idempotent: claim" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
GH_STUB_LABELS="in-review" lab "$TMPROOT/$C" claim --issue 7
check "L2 illegal: claim from in-review" "10/" "$RC/$(writes)"
GH_STUB_LABELS="blocked" lab "$TMPROOT/$C" claim --issue 7
check "L2 illegal: claim while blocked" "10/" "$RC/$(writes)"
GH_STUB_RC=4 GH_STUB_LABELS="" lab "$TMPROOT/$C" claim --issue 7
check "L2 gh write failure maps to 20" 20 "$RC"
: > "$GH_SHIM_LOG"
lab "$TMPROOT/$C" claim; check "L2 claim without --issue is usage error" 2 "$RC"
fixture connected --labels-custom
GH_STUB_LABELS="" lab "$TMPROOT/$C" claim --issue 7
check "L2 custom: argv uses wip" "gh issue edit 7 $R --add-assignee @me --add-label wip" "$(writes)"
# A chisel.ralph block (review_rounds) in the config does not disturb label parsing.
fixture connected
CFG="$F_VAULT/projects/fixture/.squad/chisel-config.json"
sed 's/"state_labels"/"ralph": {"review_rounds": 2}, "state_labels"/' "$CFG" > "$TMPROOT/cfg-ralph" \
  && cp "$TMPROOT/cfg-ralph" "$CFG"
check "L2 config with chisel.ralph block: precondition" "1" "$(grep -c review_rounds "$CFG" | tr -d ' ')"
GH_STUB_LABELS="needs-review" lab "$TMPROOT/$C" claim --issue 7
check "L2 config with chisel.ralph block: claim argv unchanged" "gh issue edit 7 $R --add-assignee @me --add-label in-progress" "$(writes)"

# ---- L3 review
fixture connected
GH_STUB_LABELS="in-progress,needs-review" lab "$TMPROOT/$C" review --issue 7
check "L3 review: rc/outcome" "0/applied/yes" "$RC/$(key OUTCOME)/$(key CHANGED)"
check "L3 review: exact argv" "gh issue edit 7 $R --remove-label in-progress --add-label in-review
gh issue edit 7 $R --remove-label needs-review" "$(writes)"
check "L3 review: label sets" "needs-review,in-progress|in-review" "$(key FROM_LABELS)|$(key TO_LABELS)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="in-review" lab "$TMPROOT/$C" review --issue 7
check "L3 idempotent: review" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
GH_STUB_LABELS="" lab "$TMPROOT/$C" review --issue 7
check "L3 illegal: review with neither in-progress nor in-review" "10/" "$RC/$(writes)"
# partial failure: step 2 (remove needs-review) fails, re-run repairs it
: > "$GH_SHIM_LOG"
GH_STUB_FAIL_CALL=2 GH_STUB_LABELS="in-progress,needs-review" lab "$TMPROOT/$C" review --issue 7
check "L3 partial failure: first run exits 20" 20 "$RC"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="in-review,needs-review" lab "$TMPROOT/$C" review --issue 7
check "L3 partial failure: re-run applies remove step only" \
"0/applied/yes/gh issue edit 7 $R --remove-label needs-review" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
fixture connected --labels-custom
GH_STUB_LABELS="wip" lab "$TMPROOT/$C" review --issue 7
check "L3 custom: wip swap, no review_label removal" "gh issue edit 7 $R --remove-label wip --add-label in-review" "$(writes)"

# ---- L4 escalate
fixture connected
GH_STUB_LABELS="in-progress,needs-review" lab "$TMPROOT/$C" escalate --issue 7 --reason "3 failed attempts"
check "L4 escalate: rc/outcome" "0/applied/yes" "$RC/$(key OUTCOME)/$(key CHANGED)"
check "L4 escalate: exact argv" "gh issue comment 7 $R --body 3 failed attempts
gh issue edit 7 $R --remove-label in-progress --add-label blocked" "$(writes)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="blocked" lab "$TMPROOT/$C" escalate --issue 7 --reason x
check "L4 idempotent: escalate" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
GH_STUB_LABELS="" lab "$TMPROOT/$C" escalate --issue 7 --reason x
check "L4 illegal: escalate without in-progress" "10/" "$RC/$(writes)"
lab "$TMPROOT/$C" escalate --issue 7; check "L4 escalate without --reason is usage error" 2 "$RC"
# partial failure: comment posted first, label swap fails, re-run repairs it
: > "$GH_SHIM_LOG"
GH_STUB_FAIL_CALL=2 GH_STUB_LABELS="in-progress" lab "$TMPROOT/$C" escalate --issue 7 --reason r
check "L4 partial failure: first run exits 20 after the comment" "20/gh issue comment 7 $R --body r
gh issue edit 7 $R --remove-label in-progress --add-label blocked" "$RC/$(writes)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="in-progress" lab "$TMPROOT/$C" escalate --issue 7 --reason r
check "L4 partial failure: re-run completes with outcome applied" "0/applied" "$RC/$(key OUTCOME)"
fixture connected --labels-custom
GH_STUB_LABELS="wip" lab "$TMPROOT/$C" escalate --issue 7 --reason r
check "L4 custom: argv uses wip" "gh issue comment 7 $R --body r
gh issue edit 7 $R --remove-label wip --add-label blocked" "$(writes)"

# ---- L9 needs-review
fixture connected
GH_STUB_LABELS="in-review" lab "$TMPROOT/$C" needs-review --issue 7
check "L9 needs-review: rc/outcome" "0/applied/yes" "$RC/$(key OUTCOME)/$(key CHANGED)"
check "L9 needs-review: exact argv" "gh issue edit 7 $R --add-label needs-review" "$(writes)"
check "L9 needs-review: label sets" "in-review|needs-review,in-review" "$(key FROM_LABELS)|$(key TO_LABELS)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="in-review,needs-review" lab "$TMPROOT/$C" needs-review --issue 7
check "L9 idempotent: needs-review" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
GH_STUB_LABELS="in-progress" lab "$TMPROOT/$C" needs-review --issue 7
check "L9 illegal: needs-review without in-review" "10/" "$RC/$(writes)"
GH_STUB_RC=4 GH_STUB_LABELS="in-review" lab "$TMPROOT/$C" needs-review --issue 7
check "L9 gh write failure maps to 20" 20 "$RC"
lab "$TMPROOT/$C" needs-review; check "L9 needs-review without --issue is usage error" 2 "$RC"
fixture connected --labels-custom
GH_STUB_LABELS="in-review" lab "$TMPROOT/$C" needs-review --issue 7
check "L9 custom: review_label none is illegal" "10/" "$RC/$(writes)"

# ---- L10 blocked / L11 unblocked
fixture connected
GH_STUB_LABELS="needs-review" lab "$TMPROOT/$C" blocked --issue 7
check "L10 blocked: rc/outcome" "0/applied/yes" "$RC/$(key OUTCOME)/$(key CHANGED)"
check "L10 blocked: exact argv (one add-label call)" "gh issue edit 7 $R --add-label blocked" "$(writes)"
check "L10 blocked: label sets" "needs-review|needs-review,blocked" "$(key FROM_LABELS)|$(key TO_LABELS)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="in-progress" lab "$TMPROOT/$C" blocked --issue 7
check "L10 blocked: leaves in-progress alone" "gh issue edit 7 $R --add-label blocked" "$(writes)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="blocked" lab "$TMPROOT/$C" blocked --issue 7
check "L10 idempotent: blocked" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
GH_STUB_RC=4 GH_STUB_LABELS="" lab "$TMPROOT/$C" blocked --issue 7
check "L10 gh write failure maps to 20" 20 "$RC"
lab "$TMPROOT/$C" blocked; check "L10 blocked without --issue is usage error" 2 "$RC"
fixture connected --labels-custom
GH_STUB_LABELS="" lab "$TMPROOT/$C" blocked --issue 7
check "L10 custom: label name from config" "gh issue edit 7 $R --add-label blocked" "$(writes)"
fixture connected
GH_STUB_LABELS="blocked,needs-review" lab "$TMPROOT/$C" unblocked --issue 7
check "L11 unblocked: rc/outcome" "0/applied/yes" "$RC/$(key OUTCOME)/$(key CHANGED)"
check "L11 unblocked: exact argv" "gh issue edit 7 $R --remove-label blocked" "$(writes)"
check "L11 unblocked: label sets" "needs-review,blocked|needs-review" "$(key FROM_LABELS)|$(key TO_LABELS)"
: > "$GH_SHIM_LOG"
GH_STUB_LABELS="needs-review" lab "$TMPROOT/$C" unblocked --issue 7
check "L11 idempotent: unblocked" "0/unchanged/no/" "$RC/$(key OUTCOME)/$(key CHANGED)/$(writes)"
GH_STUB_RC=4 GH_STUB_LABELS="blocked" lab "$TMPROOT/$C" unblocked --issue 7
check "L11 gh write failure maps to 20" 20 "$RC"
lab "$TMPROOT/$C" unblocked; check "L11 unblocked without --issue is usage error" 2 "$RC"

# ---- detached: zero gh calls, one handoff line per verb
fixture detached
H="$TMPROOT/handoff.md"; : > "$H"
dcase() {  # dcase <expected-line> <verb args...>
  local want="$1"; shift
  lab "$TMPROOT/shimbin" "$@" --handoff "$H"
  check "D-$1 first call recorded-local" "0/recorded-local/yes" "$RC/$(key OUTCOME)/$(key CHANGED)"
  check "D-$1 line appended" "$want" "$(tail -1 "$H")"
  check "D-$1 HANDOFF_LINE" "$want" "$(key HANDOFF_LINE)"
  lab "$TMPROOT/shimbin" "$@" --handoff "$H"
  check "D-$1 second call unchanged" "0/unchanged/no" "$RC/$(key OUTCOME)/$(key CHANGED)"
}
dcase "- [ ] Move PROJ-7 to In Progress" claim --issue PROJ-7
dcase "- [ ] Move 7 to In Review" review --issue 7
dcase "- [ ] Move 7 to Blocked, comment: stuck after 3" escalate --issue 7 --reason "stuck after 3"
dcase "- [ ] Mark 7 as Needs Review (review loop ended without approval)" needs-review --issue 7
dcase "- [ ] Move 7 to Blocked" blocked --issue 7
dcase "- [ ] Move 7 out of Blocked" unblocked --issue 7
check "D- handoff has exactly six lines" 6 "$(wc -l < "$H" | tr -d ' ')"
lab "$TMPROOT/shimbin" ensure
check "D-ensure no-op" "0/unchanged/no" "$RC/$(key OUTCOME)/$(key CHANGED)"
for v in "claim --issue 7" "review --issue 7" "needs-review --issue 7" "escalate --issue 7 --reason r" "blocked --issue 7" "unblocked --issue 7"; do
  # shellcheck disable=SC2086
  lab "$TMPROOT/shimbin" $v
  check "D-$v without --handoff is usage error" 2 "$RC"
done
check "D- shim log empty (zero gh calls)" "" "$(cat "$GH_SHIM_LOG")"
fixture detached --labels-custom
lab "$TMPROOT/shimbin" claim --issue 9 --handoff "$TMPROOT/h2.md"
check "D-custom fixture still records" "0/recorded-local" "$RC/$(key OUTCOME)"

# ---- #395: unmapped cwd fails fast with the "no project mapped" reason (exit 10), no gh call
U395="$TMPROOT/unmapped395"; mkdir -p "$U395"
for v in "claim --issue 7" "ensure"; do
  # shellcheck disable=SC2086
  (cd "$U395" && SECOND_BRAIN_PATH="$F_VAULT" PATH="$TMPROOT/stubbin:$PATH" bash "$TMPROOT/core/hooks/$SUT_NAME" $v >"$TMPROOT/out" 2>"$TMPROOT/err"); RC=$?
  check "#395 unmapped ${v%% *}: exit 10" 10 "$RC"
  grep -q 'no project mapped' "$TMPROOT/err" && ok "#395 unmapped ${v%% *}: names the reason" || bad "#395 reason: $(cat "$TMPROOT/err")"
  grep -q 'projects//' "$TMPROOT/err" && bad "#395 unmapped ${v%% *}: projects// in output" || ok "#395 unmapped ${v%% *}: no projects// path"
done
check "#395 unmapped: no gh call" "" "$(cat "$GH_SHIM_LOG" "$GH_READ_LOG")"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
