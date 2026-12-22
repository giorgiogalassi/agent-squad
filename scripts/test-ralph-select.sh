#!/usr/bin/env bash
# Tests for claude/hooks/ralph-select.sh (#887). Plain bash 3.2; needs jq.
# The gh stub answers reads from fixtures and logs every call; anything else fails.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUT="$REPO_ROOT/claude/hooks/ralph-select.sh"
MK="$REPO_ROOT/scripts/fixtures/make-fixture.sh"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-ralph-select
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; test_lore_shim "$REPO_ROOT/lore" "$TMPROOT/xdg"
FIXROOTS=""
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

mkdir -p "$TMPROOT/bin"
cat > "$TMPROOT/bin/gh" <<'EOP'
#!/usr/bin/env bash
echo "gh $*" >> "$GH_LOG"
[ "${GH_FAIL:-}" = "$1 $2" ] && exit 1
case "$1 $2" in
  "repo view") echo '{"nameWithOwner":"fixture-owner/fixture-repo"}' ;;
  "label list") echo '[{"name":"area:okf"},{"name":"area:config"},{"name":"area:empty"},{"name":"spike"}]' ;;
  "issue list") cat "$GH_ISSUES" ;;
  *) exit 1 ;;
esac
EOP
chmod +x "$TMPROOT/bin/gh"
export GH_LOG="$TMPROOT/gh.log" GH_ISSUES="$TMPROOT/issues.json"

fixture() {
  local out; out="$("$MK" "$@")" || exit 2
  F_ROOT="$(printf '%s\n' "$out" | sed -n 's/^FIXTURE_ROOT=//p')"
  F_PROJECT="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"
  F_VAULT="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"
  F_CFG="$F_VAULT/projects/fixture/.squad/chisel-config.json"
  FIXROOTS="$FIXROOTS $F_ROOT"
}
run() {  # run <args...>: sets RC, OUT, ERR; asserts the stdout shape.
  : > "$GH_LOG"
  (cd "$F_PROJECT" && SECOND_BRAIN_PATH="$F_VAULT" PATH="$TMPROOT/bin:$PATH" \
    bash "$SUT" "$@" >"$TMPROOT/out" 2>"$TMPROOT/err")
  RC=$?; OUT="$(cat "$TMPROOT/out")"; ERR="$(cat "$TMPROOT/err")"
  if [ -n "$OUT" ] && grep -Eqv '^[A-Z_]+=' <<<"$OUT"; then bad "stdout has a non-KEY=value line: $OUT"; fi
}
key() { sed -n "s/^$1=//p" <<<"$OUT"; }
has_key() { grep -c "^$1=" <<<"$OUT"; }
skips() {
  printf '%s/%s/%s/%s/%s/%s' "$(key SKIPPED_CONTAINER)" "$(key SKIPPED_SPIKE)" "$(key SKIPPED_BLOCKED)" \
    "$(key SKIPPED_REVIEW)" "$(key SKIPPED_ACTIVE)" "$(key SKIPPED_OPEN_BLOCKER)"
}
# issue <number> <labels,csv> [<blockers: n:STATE[:owner/repo],...> [<sub-issues>]]
issue() {
  local labels="" blockers="" count=0 n IFS=, num state repo
  for n in $2; do labels="$labels${labels:+,}{\"name\":\"$n\"}"; done
  for n in ${3:-}; do
    num="${n%%:*}"; state="${n#*:}"; repo=fixture-owner/fixture-repo
    case "$state" in *:*) repo="${state#*:}"; state="${state%%:*}" ;; esac
    blockers="$blockers${blockers:+,}{\"number\":$num,\"state\":\"$state\",\"url\":\"https://github.com/$repo/issues/$num\"}"
    count=$((count+1))
  done
  printf '{"number":%s,"labels":[%s],"subIssuesSummary":{"total":%s},"blockedBy":{"nodes":[%s],"totalCount":%s}}' \
    "$1" "$labels" "${4:-0}" "$blockers" "$count"
}
issues() { local IFS=,; printf '[%s]\n' "$*" > "$GH_ISSUES"; }

fixture connected

# ---- area selection, both spellings
issues "$(issue 12 area:okf)" "$(issue 3 area:config)" "$(issue 5 area:okf,enhancement)"
run --area okf
check "areas: only okf issues, ascending" "0/5,12" "$RC/$(key BATCH_IDS)"
check "areas: keys" "unchanged/no/area:okf" "$(key OUTCOME)/$(key CHANGED)/$(key AREA)"
check "areas: empty skip lists are printed" "6//////" "$(grep -c '^SKIPPED_' <<<"$OUT")/$(skips)"
check "areas: asks for 200 open issues" 1 "$(grep -c 'issue list .*--state open .*-L 200' "$GH_LOG")"
FIRST="$OUT"
run --area area:okf
check "areas: area:okf selects the same" "$FIRST" "$OUT"
run --area OKF
check "areas: AREA is the tracker label, whatever was typed" "area:okf" "$(key AREA)"

# ---- one issue per skip reason; the first reason wins
issues "$(issue 1 area:okf)" "$(issue 2 area:okf,spike '' 3)" "$(issue 3 area:okf,spike,blocked)" \
  "$(issue 4 area:okf,blocked,needs-review)" "$(issue 5 area:okf,needs-review,in-review)" \
  "$(issue 6 area:okf,in-progress)" "$(issue 7 area:okf 99:OPEN)" "$(issue 8 area:okf,in-review)"
run --area okf
check "skips: batch" "0/1" "$RC/$(key BATCH_IDS)"
check "skips: one reason each" "2/3/4/5/6,8/7" "$(skips)"

# ---- review_label none
sed 's/"needs-review"/"none"/' "$F_CFG" > "$TMPROOT/cfg" && cp "$F_CFG" "$TMPROOT/cfg.orig" && cp "$TMPROOT/cfg" "$F_CFG"
issues "$(issue 5 area:okf,needs-review)"
run --area okf
check "review_label none: not skipped" "0/5/" "$RC/$(key BATCH_IDS)/$(key SKIPPED_REVIEW)"
cp "$TMPROOT/cfg.orig" "$F_CFG"

# ---- blockers
issues "$(issue 1 area:okf 99:OPEN)" "$(issue 2 area:okf 1:OPEN)" "$(issue 3 area:okf 2:OPEN)" "$(issue 4 area:okf)"
run --area okf
check "blockers: open outside, transitively" "4/1,2,3" "$(key BATCH_IDS)/$(key SKIPPED_OPEN_BLOCKER)"
issues "$(issue 1 area:okf 99:CLOSED)" "$(issue 2 area:okf 1:OPEN)"
run --area okf
check "blockers: closed outside, open inside" "0/1,2/" "$RC/$(key BATCH_IDS)/$(key SKIPPED_OPEN_BLOCKER)"
issues "$(issue 1 area:okf,in-progress)" "$(issue 2 area:okf 1:OPEN)" "$(issue 3 area:okf)"
run --area okf
check "blockers: blocked by a skipped issue" "3/1/2" "$(key BATCH_IDS)/$(key SKIPPED_ACTIVE)/$(key SKIPPED_OPEN_BLOCKER)"
issues "$(issue 1 area:okf)" "$(issue 2 area:okf 1:OPEN:other/repo)"
run --area okf
check "blockers: same number in another repo is outside" "1/2" "$(key BATCH_IDS)/$(key SKIPPED_OPEN_BLOCKER)"
printf '[{"number":1,"labels":[{"name":"area:okf"}],"subIssuesSummary":{"total":0},"blockedBy":{"nodes":[],"totalCount":3}}]\n' > "$GH_ISSUES"
run --area okf
check "blockers: unreturned blockers count as open" "10/1" "$RC/$(key SKIPPED_OPEN_BLOCKER)"

# ---- refusals
run --area nope
check "unknown area: exit 10" "10/unknown-area/0" "$RC/$(key REASON)/$(has_key BATCH_IDS)"
issues "$(issue 2 area:okf,spike)" "$(issue 3 area:okf,blocked)"
run --area okf
check "empty batch: exit 10" "10/empty-batch/0" "$RC/$(key REASON)/$(has_key BATCH_IDS)"
check "empty batch: lists printed" "/2/3///" "$(skips)"
issues
run --area empty
check "empty batch: no open issue" "10/empty-batch" "$RC/$(key REASON)"

# ---- usage
for args in "" "--area" "--area area:" "--bogus"; do
  run $args
  check "usage [$args]: exit 2, no gh call" "2/" "$RC/$(cat "$GH_LOG")"
done

# ---- truncation warning
{ printf '['; i=1; while [ $i -le 200 ]; do [ $i = 1 ] || printf ','; issue $i area:okf; i=$((i+1)); done; printf ']\n'; } > "$GH_ISSUES"
run --area okf
check "200 results: warns" "0/1" "$RC/$(grep -c truncated <<<"$ERR")"

# ---- tracker and config failures
issues "$(issue 1 area:okf)"
for call in "repo view" "label list" "issue list"; do
  export GH_FAIL="$call"
  run --area okf
  check "gh $call fails: exit 20, no BATCH_IDS" "20/0" "$RC/$(has_key BATCH_IDS)"
done
unset GH_FAIL
sed '/"blocked"/d; s/"in-review",/"in-review"/' "$TMPROOT/cfg.orig" > "$F_CFG"
run --area okf
check "no state_labels.blocked: exit 20" "20/0/1" "$RC/$(has_key BATCH_IDS)/$(grep -c 'state_labels.blocked' <<<"$ERR")"
rm -f "$F_CFG"
run --area okf
check "no chisel-config.json: exit 20" "20/0/1" "$RC/$(has_key BATCH_IDS)/$(grep -c 'missing or unreadable: .*chisel-config.json' <<<"$ERR")"

# ---- detached
fixture detached
run --area okf
check "detached: exit 10" "10/detached" "$RC/$(key REASON)"
check "detached: no gh call" "" "$(cat "$GH_LOG")"

echo "----"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
