#!/usr/bin/env bash
# Tests for the `measure-prepare` and `measure-write` verbs of
# claude/modules/readiness/hooks/ready.sh (/ready --measure, #540).
# Uses scripts/gh-shim/gh with scripts/fixtures/read-ticket/; never real GitHub or Jira.
# Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-ready-measure TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/novault"
R="$REPO_ROOT/claude/modules/readiness/hooks/ready.sh"
export PATH="$REPO_ROOT/scripts/gh-shim:$PATH"
export GH_SHIM_FIXTURES="$REPO_ROOT/scripts/fixtures/read-ticket"
export GH_SHIM_LOG="$TMP/gh.log"; : > "$GH_SHIM_LOG"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }
run() { OUT="$(cd "$P" && bash "$R" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }

# reader <file> <guesses> <blockers> <inferred>: a Reader block for issue 12.
reader() {
  local f="$1" g="$2" b="$3" i="$4" n
  { printf '## Issue 12\n\n### What this proposes\nAdd the thing.\n\n### Guessed\n'
    if [ "$g" -eq 0 ]; then echo "- none"; else n=1; while [ $n -le "$g" ]; do echo "- Guess $n."; n=$((n+1)); done; fi
    printf '\n### Inferred from code\n'
    if [ "$i" -eq 0 ]; then echo "- none"; else n=1; while [ $n -le "$i" ]; do echo "- Fact $n."; n=$((n+1)); done; fi
    printf '\n### Blockers\n'
    if [ "$b" -eq 0 ]; then echo "- none"; else n=1; while [ $n -le "$b" ]; do echo "- schema: blocker $n."; n=$((n+1)); done; fi
  } > "$f"
}

mkdir -p "$TMP/p"; git -C "$TMP/p" init -q -b main; P="$(cd "$TMP/p" && pwd -P)"
run init
printf '{"schema_version":0,"memory":"repo","tracker":"github","apply":false,"glossary":"glossary.md","github":{"repo":"acme/widgets"}}\n' > "$P/.squad/config.json"

# M-1 no result.json: exit 10 with the hint, nothing written
run prepare 12; W0="$(kv WORK_DIR "$OUT")"
run measure-prepare 12
check "M-1 prepare without result.json exits 10" 10 "$RC"
printf '%s\n' "$ERR" | grep -q 'run /ready 12 first'; check "M-1 hint" 0 $?
mkdir -p "$TMP/w1"; for i in 1 2 3; do reader "$TMP/w1/r$i.md" 1 1 0; done
run measure-write 12 --raw "$TMP/w1/r1.md" --raw "$TMP/w1/r2.md" --raw "$TMP/w1/r3.md" \
  --patched "$TMP/w1/r1.md" --patched "$TMP/w1/r2.md" --patched "$TMP/w1/r3.md"
check "M-1 write without result.json exits 10" 10 "$RC"
ls "$P/.squad/readiness"/measure-* >/dev/null 2>&1; check "M-1 no record written" 1 $?

# Build a result.json with a patch: prepare + write on the blocked Reader text.
run prepare 12; W="$(kv WORK_DIR "$OUT")"
reader "$W/reader.md" 2 1 1
printf '## Proposed clarifications\n\n- The flag is off by default.\n- The key name is `thing`.\n' > "$W/clar.md"
run write 12 --reader "$W/reader.md" --clarifications "$W/clar.md" --work-dir "$W"
check "M-2 setup write exits 0" 0 "$RC"
OD="$P/.squad/readiness/12"

# M-3 measure-prepare: raw and patched files
run measure-prepare 12
check "M-3 exits 0" 0 "$RC"
check "M-3 OUTCOME" prepared "$(kv OUTCOME "$OUT")"
RAW="$(kv RAW_FILE "$OUT")"; PAT="$(kv PATCHED_FILE "$OUT")"; MW="$(kv WORK_DIR "$OUT")"
check "M-3 raw file is the ticket file" "$P/.squad/readiness/tickets/12.json" "$RAW"
check "M-3 raw has no marker" 1 "$(jq -r '.description | contains("squad:readiness") | if . then 0 else 1 end' "$RAW")"
check "M-3 patched carries the section" 0 "$(jq -r '.description | contains("The flag is off by default") | if . then 0 else 1 end' "$PAT")"
case "$MW" in */ready-work.*) ok "M-3 work dir name" ;; *) bad "M-3 work dir name ($MW)" ;; esac
[ -d "$MW" ]; check "M-3 work dir exists" 0 $?
RAW_SUM="$(cksum < "$RAW")"

# M-4 measure-write: totals 4, 6, 5 raw and 1, 2, 1 patched
reader "$MW/r1.md" 3 1 0; reader "$MW/r2.md" 4 2 1; reader "$MW/r3.md" 5 0 2
reader "$MW/p1.md" 1 0 0; reader "$MW/p2.md" 1 1 0; reader "$MW/p3.md" 0 1 3
run measure-write 12 --raw "$MW/r1.md" --raw "$MW/r2.md" --raw "$MW/r3.md" \
  --patched "$MW/p1.md" --patched "$MW/p2.md" --patched "$MW/p3.md" --date 2026-12-03 --work-dir "$MW"
check "M-4 exits 0" 0 "$RC"
check "M-4 RAW_MEDIAN_TOTAL" 5 "$(kv RAW_MEDIAN_TOTAL "$OUT")"
check "M-4 PATCHED_MEDIAN_TOTAL" 1 "$(kv PATCHED_MEDIAN_TOTAL "$OUT")"
REC="$P/.squad/readiness/measure-12-20261203.json"
check "M-4 MEASURE_FILE" "$REC" "$(kv MEASURE_FILE "$OUT")"
check "M-4 schema_version" 0 "$(jq -r .schema_version "$REC")"
check "M-4 ticket_key" 12 "$(jq -r .ticket_key "$REC")"
check "M-4 date" 2026-12-03 "$(jq -r .date "$REC")"
check "M-4 3 raw runs" 3 "$(jq '.runs.raw | length' "$REC")"
check "M-4 3 patched runs" 3 "$(jq '.runs.patched | length' "$REC")"
check "M-4 run shape" '{"guesses":4,"blockers":2,"inferred":1}' "$(jq -c '.runs.raw[1]' "$REC")"
check "M-4 median.raw.total" 5 "$(jq -r .median.raw.total "$REC")"
check "M-4 median.patched.total" 1 "$(jq -r .median.patched.total "$REC")"
check "M-4 range.raw.total" '[4,6]' "$(jq -c .range.raw.total "$REC")"
check "M-4 range.patched.total" '[1,2]' "$(jq -c .range.patched.total "$REC")"
check "M-4 median.raw.guesses" 4 "$(jq -r .median.raw.guesses "$REC")"
check "M-4 range.raw.blockers" '[0,2]' "$(jq -c .range.raw.blockers "$REC")"
check "M-4 median.patched.blockers" 1 "$(jq -r .median.patched.blockers "$REC")"
[ ! -e "$MW" ]; check "M-4 work dir removed" 0 $?
check "M-4 raw ticket untouched" "$RAW_SUM" "$(cksum < "$RAW")"
check "M-4 result.json untouched" blocked "$(jq -r .verdict "$OD/result.json")"

# M-5 same day overwrites; one record per day
run measure-prepare 12; MW="$(kv WORK_DIR "$OUT")"
for i in 1 2 3; do reader "$MW/r$i.md" 1 0 0; reader "$MW/p$i.md" 0 0 0; done
run measure-write 12 --raw "$MW/r1.md" --raw "$MW/r2.md" --raw "$MW/r3.md" \
  --patched "$MW/p1.md" --patched "$MW/p2.md" --patched "$MW/p3.md" --date 2026-12-03 --work-dir "$MW"
check "M-5 overwrite exits 0" 0 "$RC"
check "M-5 record replaced" 1 "$(jq -r .median.raw.total "$REC")"
check "M-5 one record" 1 "$(ls "$P/.squad/readiness"/measure-12-* | wc -l | tr -d ' ')"
run measure-write 12 --raw "$TMP/w1/r1.md" --raw "$TMP/w1/r2.md" --raw "$TMP/w1/r3.md" \
  --patched "$TMP/w1/r1.md" --patched "$TMP/w1/r2.md" --patched "$TMP/w1/r3.md"
check "M-5 default date is today" 0 "$([ -f "$P/.squad/readiness/measure-12-$(date +%Y%m%d).json" ] && echo 0 || echo 1)"

# M-6 usage and bad input
run measure-write 12 --raw "$TMP/w1/r1.md" --patched "$TMP/w1/r1.md"
check "M-6 wrong run count exits 2" 2 "$RC"
run measure-write 12 --raw "$TMP/w1/r1.md" --raw "$TMP/w1/r2.md" --raw "$TMP/w1/r3.md" \
  --patched "$TMP/w1/r1.md" --patched "$TMP/w1/r2.md" --patched "$TMP/w1/r3.md" --date 12-03
check "M-6 bad date exits 2" 2 "$RC"
run measure-write ../x --raw a --raw b --raw c --patched a --patched b --patched c
check "M-6 bad key exits 2" 2 "$RC"
printf 'no block here\n' > "$TMP/w1/bad.md"
run measure-write 12 --raw "$TMP/w1/bad.md" --raw "$TMP/w1/r2.md" --raw "$TMP/w1/r3.md" \
  --patched "$TMP/w1/r1.md" --patched "$TMP/w1/r2.md" --patched "$TMP/w1/r3.md" --date 2026-12-04
check "M-6 Reader text without block exits 10" 10 "$RC"
[ ! -e "$P/.squad/readiness/measure-12-20261204.json" ]; check "M-6 nothing written on bad text" 0 $?
run measure-write 12 --raw "$TMP/w1/nope.md" --raw "$TMP/w1/r2.md" --raw "$TMP/w1/r3.md" \
  --patched "$TMP/w1/r1.md" --patched "$TMP/w1/r2.md" --patched "$TMP/w1/r3.md"
check "M-6 unreadable file exits 20" 20 "$RC"

# M-7 no tracker write: every gh call is a read
if grep -Eq 'issue (edit|comment|close)|--method (POST|PATCH|PUT)' "$GH_SHIM_LOG"; then bad "M-7 gh write call seen"; else ok "M-7 no tracker write"; fi

# M-8 a result with an empty patch: patched and raw tickets are identical, the record is written (#563)
run prepare 12; W8="$(kv WORK_DIR "$OUT")"
reader "$W8/reader.md" 0 0 1
: > "$W8/clar.md"
run write 12 --reader "$W8/reader.md" --clarifications "$W8/clar.md" --work-dir "$W8"
check "M-8 setup write exits 0" 0 "$RC"
check "M-8 patch is empty" '[]' "$(jq -c .patch "$P/.squad/readiness/12/result.json")"
run measure-prepare 12
check "M-8 measure-prepare exits 0" 0 "$RC"
MW8="$(kv WORK_DIR "$OUT")"
cmp -s "$(kv RAW_FILE "$OUT")" "$(kv PATCHED_FILE "$OUT")"; check "M-8 raw and patched tickets are identical" 0 $?
for i in 1 2 3; do reader "$MW8/r$i.md" 2 1 0; reader "$MW8/p$i.md" 2 1 0; done
run measure-write 12 --raw "$MW8/r1.md" --raw "$MW8/r2.md" --raw "$MW8/r3.md" \
  --patched "$MW8/p1.md" --patched "$MW8/p2.md" --patched "$MW8/p3.md" --date 2026-12-05 --work-dir "$MW8"
check "M-8 measure-write exits 0" 0 "$RC"
REC8="$P/.squad/readiness/measure-12-20261205.json"
check "M-8 record holds the raw variant" 3 "$(jq '.runs.raw | length' "$REC8")"
check "M-8 record holds the patched variant" 3 "$(jq '.runs.patched | length' "$REC8")"
check "M-8 medians equal" "$(jq -c .median.raw "$REC8")" "$(jq -c .median.patched "$REC8")"
[ ! -e "$MW8" ]; check "M-8 work dir removed" 0 $?

# M-8b a bad --work-dir is a usage error; nothing is removed
mkdir -p "$TMP/ready-work.x/sub" "$TMP/victim" "$TMP/target" "$TMP/plain"; : > "$TMP/target/f"
ln -s "$TMP/target" "$TMP/ready-work.link"
for WD in "$TMP/plain" "$TMP/ready-work.x/.." "$TMP/ready-work.x/../victim" "$TMP/ready-work.x/sub" "$TMP/ready-work.link"; do
  run measure-write 12 --raw "$TMP/w1/r1.md" --raw "$TMP/w1/r2.md" --raw "$TMP/w1/r3.md" \
    --patched "$TMP/w1/r1.md" --patched "$TMP/w1/r2.md" --patched "$TMP/w1/r3.md" --work-dir "$WD"
  check "M-8b bad --work-dir '${WD#$TMP/}' exits 2" 2 "$RC"
done
[ -d "$TMP/plain" ] && [ -d "$TMP/ready-work.x/sub" ] && [ -d "$TMP/victim" ] && [ -f "$TMP/target/f" ] && [ -d "$TMP" ]; check "M-8b nothing removed" 0 $?

# M-9 a final failure removes the work dir; the first measure-write exit 10 keeps it (#563)
PT="$TMP/pt"; mkdir -p "$PT"
leftover() { find "$PT" -maxdepth 1 -name 'ready-work.*' | wc -l | tr -d ' '; }
for i in 1 2 3; do reader "$TMP/w1/g$i.md" 1 0 0; done
G="$TMP/w1/g"
TMPDIR="$PT" run measure-prepare 12; MW9="$(kv WORK_DIR "$OUT")"
check "M-9 measure-prepare made one work dir" 1 "$(leftover)"
TMPDIR="$PT" run measure-write 12 --raw "${G}1.md" --raw "${G}2.md" --raw "$TMP/w1/nope.md" \
  --patched "${G}1.md" --patched "${G}2.md" --patched "${G}3.md" --work-dir "$MW9"
check "M-9 unreadable file exits 20" 20 "$RC"
check "M-9 no ready-work.* left after exit 20" 0 "$(leftover)"
TMPDIR="$PT" run measure-prepare 12; MW9="$(kv WORK_DIR "$OUT")"
TMPDIR="$PT" run measure-write 12 --raw "$TMP/w1/bad.md" --raw "${G}2.md" --raw "${G}3.md" \
  --patched "${G}1.md" --patched "${G}2.md" --patched "${G}3.md" --date 2026-12-06 --work-dir "$MW9"
check "M-9 first exit 10" 10 "$RC"
[ -d "$MW9" ]; check "M-9 work dir kept after the first exit 10" 0 $?
TMPDIR="$PT" run measure-write 12 --raw "$TMP/w1/bad.md" --raw "${G}2.md" --raw "${G}3.md" \
  --patched "${G}1.md" --patched "${G}2.md" --patched "${G}3.md" --date 2026-12-06 --work-dir "$MW9"
check "M-9 second exit 10" 10 "$RC"
check "M-9 no ready-work.* left after the second exit 10" 0 "$(leftover)"

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" -eq 0 ]
