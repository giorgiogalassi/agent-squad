#!/usr/bin/env bash
# Tests `lore event` and `lore fold` (#423): inbox write contract, one-commit
# idempotent fold, concurrency, dead-pid adoption, quarantine, note replacement.
# Plain bash 3.2; fixture vaults only.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-fold TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off
LORE="$REPO_ROOT/lore/hooks/lore"

mkvault() {  # mkvault <dir>: vault with project p (state dir .lore)
  mkdir -p "$1/projects/p"
  git -C "$1" init -q
  git -C "$1" config user.name t; git -C "$1" config user.email t@t
  printf '# Status\n\n## Last checkpoint\n\n## Context refs\n- x\n' > "$1/projects/p/status.md"
  echo seed > "$1/seed.md"; git -C "$1" add -A; git -C "$1" commit -qm init
}
ev() { SECOND_BRAIN_PATH="$V" bash "$LORE" event "$@"; }
fold() { SECOND_BRAIN_PATH="$V" bash "$LORE" fold "$@"; }
count() { git -C "$V" rev-list --count HEAD; }

# --- event ---
V="$TMP/v1"; mkvault "$V"
out="$(ev --project p --source forge --kind log --line "x")"; rc=$?
check "event exits 0" 0 "$rc"
has "event emits ID" "ID=" "$out"
has "event emits OUTCOME" "OUTCOME=applied" "$out"
IN="$V/projects/p/.lore/inbox"
check "one .ev in the inbox" 1 "$(ls "$IN"/*.ev | wc -l | tr -d ' ')"
check "no temp file remains" 0 "$(ls -A "$IN" | grep -c '^\.tmp')"
f="$(ls "$IN"/*.ev)"
has "event file has V=1" "V=1" "$(cat "$f")"
has "event file has KIND" "KIND=log" "$(cat "$f")"
check "inbox is excluded locally" 1 "$(grep -cxF 'projects/*/.lore/inbox/' "$V/.git/info/exclude")"
check "inbox not seen by git" "" "$(git -C "$V" status --porcelain | grep inbox)"

ev --project nope --source forge --kind log --line x >/dev/null 2>&1; check "unmapped project exits 10" 10 "$?"
check "unmapped project writes nothing" 1 "$(ls "$IN"/*.ev | wc -l | tr -d ' ')"
ev --project p --source forge --kind log >/dev/null 2>&1; check "missing --line exits 2" 2 "$?"
ev --project p --source forge --kind bogus --line x >/dev/null 2>&1; check "bad kind at write exits 2" 2 "$?"
SECOND_BRAIN_PATH="$TMP/none" bash "$LORE" event --project p --source s --kind log --line x >/dev/null 2>&1
check "no vault exits 10" 10 "$?"

# --- fold: 3 events, one commit, idempotent ---
V="$TMP/v2"; mkvault "$V"
ev --project p --source forge --kind log --line "log one" >/dev/null
ev --project p --source cody --kind checkpoint --line "cp one" >/dev/null
ev --project p --source ralph --kind progress --line "[1] progress one" >/dev/null
b="$(count)"
out="$(fold 2>&1)"; rc=$?
check "fold exits 0" 0 "$rc"
has "fold applied" "OUTCOME=applied" "$out"
has "fold APPLIED=3" "APPLIED=3" "$out"
check "fold is one commit" $((b+1)) "$(count)"
has "session.log has the log line" "[forge] log one" "$(cat "$V/projects/p/.lore/session.log")"
has "progress.txt has the line" "[1] progress one" "$(cat "$V/projects/p/.lore/progress.txt")"
has "status.md has the checkpoint" "[cody] cp one" "$(cat "$V/projects/p/status.md")"
check "checkpoint is inside its section" "[cody] cp one" "$(awk '/^## Last checkpoint/{f=1;next}/^## /{f=0}f' "$V/projects/p/status.md" | sed 's/^\[[^]]*\] //')"
has "Context refs kept last" "## Context refs" "$(tail -n 2 "$V/projects/p/status.md")"
check "inbox emptied" 0 "$(ls "$V/projects/p/.lore/inbox" | wc -l | tr -d ' ')"
check "tree clean" "" "$(git -C "$V" status --porcelain)"
out="$(fold 2>&1)"
has "second fold unchanged" "OUTCOME=unchanged" "$out"
check "no second commit" $((b+1)) "$(count)"

# working-state snapshot
echo run > "$V/projects/p/.lore/ralph-run.md"
echo cp > "$V/projects/p/.lore/cody-checkpoint.env"
echo other > "$V/projects/p/.lore/any-new-file.txt"
out="$(fold 2>&1)"
has "working state is committed by fold" "OUTCOME=applied" "$out"
check "ralph-run.md tracked" "projects/p/.lore/ralph-run.md" "$(git -C "$V" ls-files projects/p/.lore/ralph-run.md)"
check "cody-checkpoint.env tracked" "projects/p/.lore/cody-checkpoint.env" "$(git -C "$V" ls-files projects/p/.lore/cody-checkpoint.env)"
check "any state-dir file tracked (glob)" "projects/p/.lore/any-new-file.txt" "$(git -C "$V" ls-files projects/p/.lore/any-new-file.txt)"
check "fold commit contains ralph-run.md" 1 "$(git -C "$V" show --name-only --format= HEAD | grep -c 'ralph-run.md')"

# no inbox: the exclude list still applies before the snapshot
V="$TMP/v767"; mkvault "$V"; mkdir -p "$V/projects/p/.lore"
echo local > "$V/projects/p/.lore/graph-cache.json"
fold >/dev/null 2>&1
check "no inbox: an ignored-pattern file is not committed" "" "$(git -C "$V" ls-files projects/p/.lore)"

# checkpoint keeps 3, newest first
V="$TMP/v3"; mkvault "$V"
for i in 1 2 3 4 5; do ev --project p --source s --kind checkpoint --line "cp $i" >/dev/null; sleep 1; done
fold >/dev/null 2>&1
sec="$(awk '/^## Last checkpoint/{f=1;next}/^## /{f=0}f' "$V/projects/p/status.md" | grep .)"
check "three checkpoints kept" 3 "$(printf '%s\n' "$sec" | wc -l | tr -d ' ')"
has "newest first" "cp 5" "$(printf '%s\n' "$sec" | head -n 1)"

# notes: same SOURCE+KEY, newer wins; cap 10 per source
V="$TMP/v4"; mkvault "$V"
ev --project p --source forge --kind note --key k --line "old" >/dev/null
ev --project p --source forge --kind note --key k --line "new" >/dev/null
fold >/dev/null 2>&1
sec="$(awk '/^## Other sources/{f=1;next}/^## /{f=0}f' "$V/projects/p/status.md" | grep .)"
check "one note line remains" 1 "$(printf '%s\n' "$sec" | wc -l | tr -d ' ')"
has "the newer note remains" "new" "$sec"
i=0; while [ $i -lt 12 ]; do ev --project p --source forge --kind note --key "k$i" --line "n$i" >/dev/null; i=$((i+1)); done
fold >/dev/null 2>&1
sec="$(awk '/^## Other sources/{f=1;next}/^## /{f=0}f' "$V/projects/p/status.md" | grep .)"
check "at most 10 notes per source" 10 "$(printf '%s\n' "$sec" | wc -l | tr -d ' ')"
has "newest note kept" "n11" "$sec"

# quarantine
V="$TMP/v5"; mkvault "$V"
IN="$V/projects/p/.lore/inbox"; mkdir -p "$IN"
printf 'V=1\nID=a\nSOURCE=s\nKIND=bogus\nTS=2026-01-01 00:00:00\nLINE=zzz\n' > "$IN/1-1-1.ev"
printf 'garbage\n' > "$IN/2-1-1.ev"
b="$(count)"
out="$(fold 2>&1)"
has "quarantined count" "QUARANTINED=2" "$out"
check "bogus event quarantined" 1 "$(ls "$IN/quarantine/1-1-1.ev" 2>/dev/null | wc -l | tr -d ' ')"
check ".why file written" 1 "$(ls "$IN/quarantine/1-1-1.ev.why" 2>/dev/null | wc -l | tr -d ' ')"
check "nothing committed for quarantine" "$b" "$(count)"
check "quarantine never tracked" "" "$(git -C "$V" ls-files | grep quarantine)"

# dead pid claim adopted exactly once
V="$TMP/v6"; mkvault "$V"
IN="$V/projects/p/.lore/inbox"; mkdir -p "$IN/.claimed-99999"
printf 'V=1\nID=a\nSOURCE=s\nKIND=log\nTS=2026-01-01 00:00:00\nLINE=dead one\n' > "$IN/.claimed-99999/1-1-1.ev"
printf 'V=1\nID=b\nSOURCE=s\nKIND=log\nTS=2026-01-01 00:00:01\nLINE=dead two\n' > "$IN/.claimed-99999/2-1-1.ev"
fold >/dev/null 2>&1
check "both dead-claim events applied" 2 "$(grep -c 'dead' "$V/projects/p/.lore/session.log")"
check "claimed dir removed" 0 "$(ls -A "$IN" | grep -c claimed)"
fold >/dev/null 2>&1
check "applied once" 2 "$(grep -c 'dead' "$V/projects/p/.lore/session.log")"
# live pid claim is left alone
mkdir -p "$IN/.claimed-$$"
printf 'V=1\nID=c\nSOURCE=s\nKIND=log\nTS=2026-01-01 00:00:02\nLINE=live one\n' > "$IN/.claimed-$$/3-1-1.ev"
fold >/dev/null 2>&1
check "live claim untouched" 0 "$(grep -c 'live one' "$V/projects/p/.lore/session.log")"

# concurrent folds over 50 events (spread over 5 sources: one source keeps at most 20 per fold, #425)
V="$TMP/v7"; mkvault "$V"
i=1; while [ $i -le 50 ]; do ev --project p --source "s$((i % 5))" --kind log --line "line-$i" >/dev/null; i=$((i+1)); done
fold >/dev/null 2>"$TMP/e1" & P1=$!
fold >/dev/null 2>"$TMP/e2" & P2=$!
wait $P1; r1=$?; wait $P2; r2=$?
check "concurrent folds exit 0" "0 0" "$r1 $r2"
check "50 lines applied" 50 "$(grep -c 'line-' "$V/projects/p/.lore/session.log")"
check "no duplicates" 50 "$(grep 'line-' "$V/projects/p/.lore/session.log" | sort -u | wc -l | tr -d ' ')"
check "no index.lock error" 0 "$(cat "$TMP/e1" "$TMP/e2" | grep -c index.lock)"
check "tree clean after folds" "" "$(git -C "$V" status --porcelain)"

# lock timeout: events stay claimed, then a later fold applies them
V="$TMP/v8"; mkvault "$V"
ev --project p --source s --kind log --line "late" >/dev/null
mkdir "$V/.git/lore.lock"; sleep 30 & H=$!
printf 'PID=%s\nAT=%s\n' "$H" "$(date +%s)" > "$V/.git/lore.lock/owner"
LORE_LOCK_WAIT=1 fold >/dev/null 2>&1; check "busy lock exits 20" 20 "$?"
kill $H 2>/dev/null; wait $H 2>/dev/null; rm -rf "$V/.git/lore.lock"
fold >/dev/null 2>&1
check "claimed events applied by the next fold" 1 "$(grep -c late "$V/projects/p/.lore/session.log")"

# identical lines are real events: lock timeout then adoption appends the repeat
V="$TMP/v9"; mkvault "$V"
mkdir -p "$V/projects/p/.lore"; echo "[2] same line" > "$V/projects/p/.lore/progress.txt"
git -C "$V" add -A; git -C "$V" commit -qm prog
ev --project p --source s --kind progress --line "[2] same line" >/dev/null
mkdir "$V/.git/lore.lock"; sleep 30 & H=$!
printf 'PID=%s\nAT=%s\n' "$H" "$(date +%s)" > "$V/.git/lore.lock/owner"
LORE_LOCK_WAIT=1 fold >/dev/null 2>&1
kill $H 2>/dev/null; wait $H 2>/dev/null; rm -rf "$V/.git/lore.lock"
fold >/dev/null 2>&1
check "identical progress line after lock timeout is appended" 2 "$(grep -c 'same line' "$V/projects/p/.lore/progress.txt")"

# the same line twice in one batch: both appended
V="$TMP/v10"; mkvault "$V"
ev --project p --source s --kind progress --line "[3] twice" >/dev/null
ev --project p --source s --kind progress --line "[3] twice" >/dev/null
fold >/dev/null 2>&1
check "identical lines in one batch both appended" 2 "$(grep -c twice "$V/projects/p/.lore/progress.txt")"

# crash after k of n: next fold applies exactly the remaining
V="$TMP/v11"; mkvault "$V"
i=1; while [ $i -le 5 ]; do ev --project p --source s --kind progress --line "[4] e$i" >/dev/null; i=$((i+1)); done
LORE_TEST_DIE_AFTER=2 fold >/dev/null 2>&1
check "crashed fold applied 2" 2 "$(grep -c 'e[0-9]' "$V/projects/p/.lore/progress.txt")"
fold >/dev/null 2>&1
check "recovery applied all 5" 5 "$(grep -c 'e[0-9]' "$V/projects/p/.lore/progress.txt")"
check "no duplicates after recovery" 5 "$(sort -u "$V/projects/p/.lore/progress.txt" | grep -c 'e[0-9]')"
# crash between effect and removal: the ledger skips the event by ID
V="$TMP/v12"; mkvault "$V"
IN="$V/projects/p/.lore/inbox"; mkdir -p "$IN/.claimed-99999"
printf 'V=1\nID=x1\nSOURCE=s\nKIND=progress\nTS=2026-01-01 00:00:00\nLINE=[5] done\n' > "$IN/.claimed-99999/1-1-1.ev"
printf 'V=1\nID=x2\nSOURCE=s\nKIND=progress\nTS=2026-01-01 00:00:00\nLINE=[5] todo\n' > "$IN/.claimed-99999/2-1-1.ev"
printf 'x1\n' > "$IN/.claimed-99999/applied"; echo "[5] done" > "$V/projects/p/.lore/progress.txt"
fold >/dev/null 2>&1
check "ledgered event not re-applied" 1 "$(grep -c '\[5\] done' "$V/projects/p/.lore/progress.txt")"
check "unledgered event applied" 1 "$(grep -c '\[5\] todo' "$V/projects/p/.lore/progress.txt")"

# SessionStart with a held lock: orientation is delayed by the short wait only
V="$TMP/v13"; mkvault "$V"; R="$TMP/r13"; mkdir -p "$R"; git -C "$R" init -q
printf '{"projects":{"%s":"p"}}\n' "$(cd "$R" && pwd -P)" > "$V/lore-config.json"
ev --project p --source s --kind log --line "held" >/dev/null
mkdir "$V/.git/lore.lock"; sleep 30 & H=$!
printf 'PID=%s\nAT=%s\n' "$H" "$(date +%s)" > "$V/.git/lore.lock/owner"
t0="$(date +%s)"
(cd "$R" && SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-orient.sh" >/dev/null 2>&1 </dev/null)
t1="$(date +%s)"
kill $H 2>/dev/null; wait $H 2>/dev/null; rm -rf "$V/.git/lore.lock"
[ $((t1 - t0)) -le 6 ] && ok "orientation delayed at most a few seconds by a held lock" || bad "orientation took $((t1 - t0)) s"
fold >/dev/null 2>&1
check "event left for the next fold" 1 "$(grep -c held "$V/projects/p/.lore/session.log")"

# A non-git vault is refused before any fold work: `cd ""` on a failed rev-parse
# once made the guard pass and ran the whole fold against a plain directory.
NG="$TMP/nongit"; mkdir -p "$NG/projects/p/.lore/inbox"
(cd "$TMP" && SECOND_BRAIN_PATH="$NG" bash "$LORE" fold --project p >/dev/null 2>&1); rc=$?
check "non-git vault: fold exits 20" 20 "$rc"
check "non-git vault: no lock directory created" no "$([ -e "$NG/lore.lock" ] && echo yes || echo no)"
(cd "$TMP" && bash "$LORE" commit --vault "$NG" --project p --message m --paths projects/p/x >/dev/null 2>&1); rc=$?
check "non-git vault: commit exits 20" 20 "$rc"

# --- stamp after a fold that changed status.md (#653) ---
mkvault53() {  # mkvault53 <dir>: status.md with provenance frontmatter, an x- key and a Next section
  mkvault "$1"
  printf -- '---\ntype: Project Status\nx-lore-project: p\nx-test: 1\ngenerated: {by: "lore/0", at: "2026-01-01T00:00:00+00:00"}\nverified:\n  - {by: "human:a", at: "2026-01-01T00:00:00+00:00"}\n  - {by: "human:b", at: "2026-01-02T00:00:00+00:00"}\n---\n# Status\n\n## Next\nACTION: one\nCONTEXT: c1\nACTION: two\nCONTEXT: c2\n\n## Last checkpoint\n\n## Context refs\n- x\n' > "$1/projects/p/status.md"
  git -C "$1" add -A; git -C "$1" commit -qm status
}
nextsec() { awk '/^## Next/{on=1;print;next} /^## /{on=0} on' "$1"; }
gen_at() { sed -n 's/^generated: .*at: "\([^"]*\)".*/\1/p' "$1"; }
V="$TMP/v53"; mkvault53 "$V"; S="$V/projects/p/status.md"
NEXT0="$(nextsec "$S")"; GEN0="$(gen_at "$S")"
VER0="$(grep -c '^  - {by:' "$S")"
sleep 1
ev --project p --source forge --kind note --key k --line "a note" >/dev/null
ev --project p --source other --kind checkpoint --line "a checkpoint" >/dev/null
out="$(fold 2>&1)"; rc=$?
check "stamped fold exits 0" 0 "$rc"
has "fold applied" "OUTCOME=applied" "$out"
check "Other sources line added" 1 "$(grep -c '^\[forge\] k: a note' "$S")"
check "generated.at moved" 1 "$([ "$(gen_at "$S")" != "$GEN0" ] && echo 1 || echo 0)"
check "fold adds no verified event" "$VER0" "$(grep -c '^  - {by:' "$S")"
check "x-test kept" 1 "$(grep -cx 'x-test: 1' "$S")"
check "human events byte-identical" 2 "$(grep -cE '^  - \{by: "human:[ab]", at: "2026-01-0[12]T00:00:00\+00:00"\}$' "$S")"
check "P8: Next byte-identical after note and checkpoint" "$NEXT0" "$(nextsec "$S")"
check "stamped status committed" "" "$(git -C "$V" status --porcelain)"

# a failing stamp: the note is committed, STAMP=failed, stderr line, exit 20
V="$TMP/v54"; mkvault53 "$V"
HK54="$TMP/hk54/lore/hooks"; mkdir -p "$HK54" "$TMP/hk54/core/hooks"; cp "$REPO_ROOT"/lore/hooks/* "$HK54/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-run.sh,squad-lore,squad-common.sh} "$TMP/hk54/core/hooks/"
mv "$HK54/lore" "$HK54/lore-real.sh"
cat > "$HK54/lore" <<'EOW'
#!/usr/bin/env bash
if [ "${1:-}" = stamp ]; then echo "lore: stamp stub failure" >&2; exit 20; fi
exec bash "$(dirname "${BASH_SOURCE[0]}")/lore-real.sh" "$@"
EOW
ev --project p --source forge --kind note --key k --line "stub note" >/dev/null
out="$(SECOND_BRAIN_PATH="$V" bash "$HK54/lore" fold 2>"$TMP/err54")"; rc=$?
check "stamp failure: fold exits 20" 20 "$rc"
has "stamp failure: STAMP=failed" "STAMP=failed" "$out"
has "stamp failure: OUTCOME=applied" "OUTCOME=applied" "$out"
has "stamp failure: CHANGED=yes" "CHANGED=yes" "$out"
check "stamp failure: note committed" 1 "$(git -C "$V" show HEAD:projects/p/status.md | grep -c 'stub note')"
check "stamp failure: stderr line printed" 1 "$(grep -c 'stamp stub failure' "$TMP/err54")"
has "stamp failure: says events were applied (#666)" "stamp of status.md failed; its events were applied" "$(cat "$TMP/err54")"
check "stamp failure: does not say events stay claimed" 0 "$(grep -c 'stay claimed' "$TMP/err54")"

# stamp failure and a commit failure (stale index.lock): both facts are said (#666)
V="$TMP/v666"; mkvault53 "$V"
ev --project p --source forge --kind note --key k --line "mixed note" >/dev/null
: > "$V/.git/index.lock"
out="$(SECOND_BRAIN_PATH="$V" bash "$HK54/lore" fold 2>"$TMP/err666")"; rc=$?
check "mixed failure: fold exits 20" 20 "$rc"
has "mixed failure: STAMP=failed" "STAMP=failed" "$out"
check "mixed failure: stamp fact said" 1 "$(grep -c 'its events were applied' "$TMP/err666")"
check "mixed failure: claimed fact said" 1 "$(grep -c 'unapplied events stay claimed' "$TMP/err666")"
# a commit failure alone keeps its message
ev --project p --source forge --kind note --key k2 --line "again" >/dev/null
out="$(fold 2>&1)"; rc=$?
check "commit failure alone: fold exits 20" 20 "$rc"
has "commit failure alone: events stay claimed" "unapplied events stay claimed" "$out"
check "commit failure alone: no stamp message" 0 "$(printf '%s\n' "$out" | grep -c 'stamp of status.md failed;')"

# --- events.log (#599): fold persists each applied event, capped at 200 lines ---
V="$TMP/v599"; mkvault "$V"
ev --project p --source ralph --kind progress --key '#5' --line "row done" >/dev/null
ev --project p --source forge --kind note --key fk --line "wrote plan.md" >/dev/null
fold >/dev/null 2>&1
EL="$V/projects/p/.lore/events.log"
check "events.log: ralph progress line" 1 "$(grep -cE '^\[[0-9: -]+\] \[ralph\] \[progress\] #5 row done$' "$EL")"
check "events.log: forge note line" 1 "$(grep -cE '\[forge\] \[note\] fk wrote plan.md$' "$EL")"
check "events.log: in the fold commit" "projects/p/.lore/events.log" "$(git -C "$V" show --name-only --format= HEAD | grep events.log)"
i=0; while [ "$i" -lt 210 ]; do printf '[2026-01-01 00:00:00] [x] [log] - old %s\n' "$i" >> "$EL"; i=$((i+1)); done
ev --project p --source ralph --kind progress --key '#6' --line "newest" >/dev/null
fold >/dev/null 2>&1
check "events.log: capped at 200 lines" 200 "$(wc -l < "$EL" | tr -d ' ')"
check "events.log: newest kept" 1 "$(tail -n 1 "$EL" | grep -c '#6 newest')"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
