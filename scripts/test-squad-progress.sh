#!/usr/bin/env bash
# Tests the progress writers: `squad-lore progress` and claude/core/hooks/squad-run.sh (#370, #595): Ralph's idempotent progress.txt,
# session.log and ralph-run.md writes, direct and PR-mode vaults. Working state is
# written directly and never committed by the writer (#424): the fold snapshots it;
# session.log lines are events.
# Plain bash 3.2; fixture vaults with a bare origin; never touches ~/second-brain.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-progress
export LORE_GUARD_OFF=1   # the pr and direct loops replay one identical hook payload; the once-per-firing guard (#598) is tested in test-lore-guard.sh
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
mkdir -p "$TMPROOT/hooks"
mkdir -p "$TMPROOT/hooks/" "$TMPROOT/hooks/../core/hooks"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/squad-incidents.sh "$TMPROOT/hooks/"; test_lore_stub "$TMPROOT/hooks"
mkdir -p "$TMPROOT/lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-run.sh,squad-lore,squad-common.sh} "$TMPROOT/hooks/../core/hooks"
# The Lore shim squad-run.sh reaches the vault through (squad_lore): LORE_PLUGIN_DIR is the fixture plugin tree.
export XDG_DATA_HOME="$TMPROOT/xdg"; mkdir -p "$XDG_DATA_HOME/lore/bin"
printf '#!/bin/sh\nLORE_PLUGIN_DIR='"'%s'"'\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$TMPROOT" > "$XDG_DATA_HOME/lore/bin/lore"
chmod 755 "$XDG_DATA_HOME/lore/bin/lore"
cat > "$TMPROOT/lore/hooks/path-resolve.sh" <<'EOP'
#!/usr/bin/env bash
[ "${1:-}" = "--state-name" ] && { echo .squad; exit 0; }
echo "VAULT_PATH=$SECOND_BRAIN_PATH"; echo "PROJECT_ROOT=$PWD"
echo "DISPLAY_NAME=proj"; echo "SQUAD_DIR=$SECOND_BRAIN_PATH/projects/proj/.squad"
echo "TRACKER_MODE=connected"; echo "STATE_DIR=$SECOND_BRAIN_PATH/projects/proj/.squad"
EOP

mkvault() {  # mkvault <name> [config-json]
  git init -q --bare -b main "$TMPROOT/$1-origin.git"
  git init -q -b main "$TMPROOT/$1"
  mkdir -p "$TMPROOT/$1/projects/proj/.squad"
  printf '[#1] resolved. PR: #2 (base: main). Notes: x\n' > "$TMPROOT/$1/projects/proj/.squad/progress.txt"
  [ -n "${2:-}" ] && printf '%s\n' "$2" > "$TMPROOT/$1/lore-config.json"
  git -C "$TMPROOT/$1" add -A && git -C "$TMPROOT/$1" commit -qm init
  git -C "$TMPROOT/$1" remote add origin "$TMPROOT/$1-origin.git"
  git -C "$TMPROOT/$1" push -q -u origin main 2>/dev/null
}
sp_run() {  # append|log|where --file progress|log -> squad-lore progress; run-*|where --file run|env -> squad-run.sh
  case "$1:${3:-}" in
    append:*|log:*|where:progress|where:log) bash "$TMPROOT/core/hooks/squad-lore" progress "$@" ;;
    *) bash "$TMPROOT/core/hooks/squad-run.sh" "$@" ;;
  esac
}
sp() {  # sp <vault> <args...>
  local v="$1"; shift
  (cd "$TMPROOT" && SECOND_BRAIN_PATH="$v" sp_run "$@" >"$TMPROOT/out" 2>"$TMPROOT/err")
  RC=$?; OUT="$(cat "$TMPROOT/out")"
  if [ -n "$OUT" ] && printf '%s\n' "$OUT" | grep -Eqv '^[A-Z_]+='; then bad "stdout has non-KEY=value line"; fi
}
fold() {  # fold <vault>: the fold SessionStart/SessionEnd would run
  SECOND_BRAIN_PATH="$1" bash "$TMPROOT/hooks/lore" fold --vault "$1" >/dev/null 2>&1
}
cnt() { grep -cE "$2" "$1" 2>/dev/null; }
# The hook's own dedupe test (cody-checkpoint.sh), for the Ralph-then-hook order.
hook_would_skip() { grep -F "[$2] " "$1" 2>/dev/null | grep -qE "PR: #$3( |$)"; }
hook_append() { hook_would_skip "$1" "$2" "$3" || printf '[%s] resolved. PR: #%s (base: main). Notes: s\n' "$2" "$3" >> "$1"; }

RUN='Batch: [#5, #6]
Started: 2026-10-28 10:00
Status: running

| Issue | Branch | Base | Attempts | Rounds | Reviewed | Verdict | State |
|-------|--------|------|----------|--------|----------|---------|-------|
| #5 | 5-a | main | 0 | 0 | - | - | pending |
| #6 | 6-b | 5-a | 0 | 0 | - | - | pending |'
printf '%s\n' "$RUN" > "$TMPROOT/run.md"

# 1. Direct vault: append, dedupe in both orders, formats.
mkvault d; V="$TMPROOT/d"; P="$V/projects/proj/.squad/progress.txt"
sp "$V" append --issue '#5' --line 'resolved. PR: #9 (base: main). Notes: n'
check "direct: append applied" "OUTCOME=applied CHANGED=yes" "$(printf '%s' "$OUT" | tr '\n' ' ' | sed 's/ $//')"
check "direct: written, not committed" "1 init" "$(git -C "$V" status --porcelain | wc -l | tr -d ' ') $(git -C "$V" log --format=%s | tr '\n' ' ' | sed 's/ $//')"
check "direct: tail readable at once" 1 "$(tail -n 1 "$P" | grep -c '^\[#5\] resolved')"
sp "$V" append --issue '#5' --line 'resolved. PR: #9 (base: main). Notes: n'
check "direct: exact repeat unchanged" "unchanged" "$(printf '%s\n' "$OUT" | sed -n 's/^OUTCOME=//p')"
sp "$V" append --issue '#5' --line 'resolved. PR: #9 (base: main). Notes: other text'
check "direct: same PR, other notes: still one line" 1 "$(cnt "$P" '^\[#5\] .*PR: #9')"
printf '[#7] 2026-10-27 resolved. PR: #11 (base: main). Notes: dated\n[8] resolved. PR: #12 (base: main). Notes: bare\n[#13] 2026-10-27 09:15 resolved. PR: #14. Notes: x\n' >> "$P"
sp "$V" append --issue '#7' --line 'resolved. PR: #11 (base: main). Notes: n'
sp "$V" append --issue '8' --line 'resolved. PR: #12 (base: main). Notes: n'
sp "$V" append --issue '#8' --line 'resolved. PR: #12 (base: main). Notes: n'
sp "$V" append --issue '#13' --line 'resolved. PR: #14 (base: main). Notes: n'
check "direct: dated/bare/timestamped lines dedupe" 3 "$(cnt "$P" '^\[#?(7|8|13)\] ')"
sp "$V" append --issue '#5' --line 'resolved. PR: #10 (base: main). Notes: new PR'
check "direct: different PR number appends" 1 "$(cnt "$P" 'PR: #10')"
sp "$V" append --issue '#50' --line 'resolved. PR: #9 (base: main). Notes: n'
check "direct: issue id is not a prefix match" 1 "$(cnt "$P" '^\[#50\]')"
# Ralph then hook, hook then Ralph.
sp "$V" append --issue '#20' --line 'resolved. PR: #21 (base: main). Notes: n'
hook_append "$P" '#20' 21
check "ralph then hook: one line" 1 "$(cnt "$P" '^\[#20\] .*PR: #21')"
hook_append "$P" '#22' 23
sp "$V" append --issue '#22' --line 'resolved. PR: #23 (base: main). Notes: n'
check "hook then ralph: one line" 1 "$(cnt "$P" '^\[#22\] .*PR: #23')"
printf '[#24] 2026-10-28 resolved. PR: #25 (base: main). Notes: new format' >> "$P"
sp "$V" append --issue '#24' --line 'resolved. PR: #25 (base: main). Notes: n'
check "new dated format without final newline dedupes" 1 "$(cnt "$P" '^\[#24\]')"
sp "$V" append --issue '#26' --line 'no-op note'
check "file without final newline: new line on its own line" 1 "$(cnt "$P" '^\[#26\] no-op note$')"
# log
sp "$V" log --line 'start'; check "log without --source: exit 2" 2 "$RC"
sp "$V" log --source forge --line 'start -- batch: [#5], branch: b'
check "log: applied" "OUTCOME=applied CHANGED=yes" "$(printf '%s' "$OUT" | tr '\n' ' ' | sed 's/ $//')"
[ -f "$V/projects/proj/.squad/session.log" ] && bad "log: nothing in session.log before the fold" || ok "log: nothing in session.log before the fold"
check "log: one event in the inbox" 1 "$(ls "$V"/projects/proj/.squad/inbox/*.ev | wc -l | tr -d ' ')"
fold "$V"
check "direct: log line carries the caller's source" 1 "$(cnt "$V/projects/proj/.squad/session.log" '^\[[0-9-]{10} [0-9:]{8}\] \[forge\] start -- batch')"
# #466: non-git project root -> "branch: detached" is logged as "branch: none"
sp "$V" log --source seed --line 'start — branch: detached'
fold "$V"
check "log: non-git root, detached becomes none" 1 "$(cnt "$V/projects/proj/.squad/session.log" '\[seed\] start — branch: none$')"
# a real git root keeps "detached"
(cd "$TMPROOT" && git init -q gitroot) ; mkdir -p "$TMPROOT/gitroot"
(cd "$TMPROOT/gitroot" && SECOND_BRAIN_PATH="$V" bash "$TMPROOT/core/hooks/squad-lore" progress log --source ralph --line 'start — branch: detached' >/dev/null 2>&1)
fold "$V"
check "log: git root keeps detached" 1 "$(cnt "$V/projects/proj/.squad/session.log" '\[ralph\] start — branch: detached$')"
# the ID prefix is never doubled, whether or not the caller passes it
sp "$V" append --issue '#60' --line '[#60] with prefix'
sp "$V" append --issue '#61' --line 'no prefix'
check "append: passed prefix not doubled" 1 "$(cnt "$P" '^\[#60\] with prefix$')"
check "append: no prefix added once" 1 "$(cnt "$P" '^\[#61\] no prefix$')"
sp "$V" append --issue '#60' --line '[#60] with prefix'
check "append: prefixed repeat unchanged" unchanged "$(printf '%s\n' "$OUT" | sed -n 's/^OUTCOME=//p')"
# run state
sp "$V" run-write --from "$TMPROOT/run.md"; check "direct: run-write applied" 0 "$RC"
sp "$V" run-write --from "$TMPROOT/run.md"; check "direct: run-write repeat unchanged" unchanged "$(printf '%s\n' "$OUT" | sed -n 's/^OUTCOME=//p')"
sp "$V" run-row --issue '#5' --set Attempts=1 --set State=running
R="$V/projects/proj/.squad/ralph-run.md"
check "direct: run-row updates only the row" "| #5 | 5-a | main | 1 | 0 | - | - | running |" "$(grep '^| #5 ' "$R")"
check "direct: other row untouched" "| #6 | 6-b | 5-a | 0 | 0 | - | - | pending |" "$(grep '^| #6 ' "$R")"
sp "$V" run-row --issue '#9' --set State=x; check "run-row unknown issue: exit 10" 10 "$RC"
sp "$V" run-row --issue '#5' --set Nope=x; check "run-row unknown column: exit 10" 10 "$RC"
# Contests column (#486): an old 8-column table gains it on first write; a new one takes it as is.
sp "$V" run-row --issue '#5' --set 'Contests=1/B2'; check "run-row Contests on an old table: applied" 0 "$RC"
check "run-row Contests: old table upgraded, row set" "| #5 | 5-a | main | 1 | 0 | - | - | running | 1/B2 |" "$(grep '^| #5 ' "$R")"
check "run-row Contests: other row defaults to 0/-" "| #6 | 6-b | 5-a | 0 | 0 | - | - | pending | 0/- |" "$(grep '^| #6 ' "$R")"
check "run-row Contests: header and separator widened" "2" "$(grep -cE '^\| Issue .*Contests \||^\|-+.*-\|$' "$R" | head -1)"
sp "$V" run-row --issue '#5' --set 'Contests=1/-' --set Verdict=X
check "run-row Contests: second write by name, other column kept" "| #5 | 5-a | main | 1 | 0 | - | X | running | 1/- |" "$(grep '^| #5 ' "$R")"
sp "$V" run-row --issue '#5' --set 'Contests=1/-'; check "run-row Contests: repeat unchanged" unchanged "$(printf '%s\n' "$OUT" | sed -n 's/^OUTCOME=//p')"
sp "$V" run-row --issue '#5' --set 'Contests=1/B2/B2,B3/contest'
check "run-row Contests: four-field value stored" "| #5 | 5-a | main | 1 | 0 | - | X | running | 1/B2/B2,B3/contest |" "$(grep '^| #5 ' "$R")"
sp "$V" run-status --value complete; check "direct: run-status" 1 "$(cnt "$R" '^Status: complete$')"
check "direct: resume reads the counters before any fold" 1 "$(cnt "$R" '^\| #5 .*\| 1 \| 0 \|')"
fold "$V"
check "direct: fold snapshot-commits the working state" "" "$(git -C "$V" status --porcelain)"
sp "$V" append --issue; check "usage error: exit 2" 2 "$RC"
sp "$V" where --file run; check "direct: where is the vault file" "FILE=$R" "$(printf '%s\n' "$OUT" | sed -n 1p)"

# 2. PR-mode vault: working state is readable at once; the fold lands it on the lore branch.
mkvault p '{"vault_main": "pr"}'; V="$TMPROOT/p"; P="$V/projects/proj/.squad/progress.txt"
B="lore/proj-$(date +%Y-%m-%d)"
HEAD0="$(git -C "$V" rev-parse HEAD)"
sp "$V" run-write --from "$TMPROOT/run.md"
sp "$V" append --issue '#5' --line 'resolved. PR: #9 (base: main). Notes: n'
sp "$V" run-row --issue '#5' --set Attempts=2 --set State=resolved
sp "$V" run-row --issue '#6' --set Attempts=1
sp "$V" log --source ralph --line 'start -- batch: [#5], branch: b'
check "pr: no commit by the writers" "$HEAD0" "$(git -C "$V" rev-parse HEAD)"
sp "$V" where --file run
F="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "pr: resume reads Attempts=2 before any fold" 1 "$(cnt "$F" '^\| #5 .*\| 2 \| 0 \|.*resolved')"
check "pr: second row update did not lose the first" 1 "$(cnt "$F" '^\| #6 .*\| 1 \| 0 \|')"
sp "$V" append --issue '#5' --line 'resolved. PR: #9 (base: main). Notes: again'
check "pr: repeat is unchanged" unchanged "$(printf '%s\n' "$OUT" | sed -n 's/^OUTCOME=//p')"
fold "$V"
check "pr: main level with origin after the fold" "$(git -C "$V" rev-parse origin/main)" "$(git -C "$V" rev-parse main)"
check "pr: main clean after the fold" "" "$(git -C "$V" status --porcelain)"
check "pr: progress line on lore branch" 1 "$(git -C "$V" show "$B:projects/proj/.squad/progress.txt" | grep -c '^\[#5\] resolved')"
check "pr: session.log on lore branch" 1 "$(git -C "$V" show "$B:projects/proj/.squad/session.log" | grep -c '\[ralph\] start')"
check "pr: row update on the branch" "| #5 | 5-a | main | 2 | 0 | - | - | resolved |" "$(git -C "$V" show "$B:projects/proj/.squad/ralph-run.md" | grep '^| #5 ')"
check "pr: ralph-run.md not on main" "no" "$([ -f "$V/projects/proj/.squad/ralph-run.md" ] && echo yes || echo no)"
sp "$V" where --file run
F="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "pr: after the fold where points into the lore worktree" 1 "$(printf '%s\n' "$F" | grep -c '/\.claude/worktrees/lore-proj-')"
check "pr: resume still reads the counters" 1 "$(cnt "$F" '^\| #5 .*\| 2 \| 0 \|')"
sp "$V" append --issue '#5' --line 'resolved. PR: #9 (base: main). Notes: n'
check "pr: repeat after the fold is unchanged (reads the branch copy)" unchanged "$(printf '%s\n' "$OUT" | sed -n 's/^OUTCOME=//p')"
sp "$V" run-status --value complete
sp "$V" run-row --issue '#6' --set Attempts=3
sp "$V" run-row --issue '#5' --set Attempts=4
sp "$V" where --file run; F="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "pr: edits after a fold build on the branch copy" 1 "$(cnt "$F" '^\| #6 .*\| 3 \| 0 \|')"
check "pr: status and rows together" 1 "$(cnt "$F" '^Status: complete$')"
fold "$V"
check "pr: second fold lands them" 1 "$(git -C "$V" show "$B:projects/proj/.squad/ralph-run.md" | grep -c '^| #5 .*| 4 |')"
check "pr: still level and clean" "" "$(git -C "$V" status --porcelain)"

# Values are data: backslashes stay literal, newlines are refused (exit 2).
sp "$V" run-row --issue '#6' --set 'State=a\nb\\c'
sp "$V" where --file run; F="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "run-row: backslashes stay literal" '| #6 | 6-b | 5-a | 3 | 0 | - | - | a\nb\\c |' "$(grep '^| #6 ' "$F")"
sp "$V" run-row --issue '#6' --set "State=x
y"
check "run-row: newline value is exit 2" 2 "$RC"
check "run-row: rows stay one line each" 1 "$(grep -c '^| #6 ' "$F")"
sp "$V" append --issue '#30' --line 'a\nb\\c'
sp "$V" where --file progress; F="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "append: backslashes stay literal" 1 "$(grep -cF '[#30] a\nb\\c' "$F")"
sp "$V" log --source forge --line 'x\ty\\z'
fold "$V"
check "log: backslashes stay literal" 1 "$(git -C "$V" show "$B:projects/proj/.squad/session.log" | grep -cF 'x\ty\\z')"

# Two writers (the async hook and Ralph) both go through the script: one copy, both lines kept.
sp "$V" append --issue '#40' --line 'hook line'
sp "$V" append --issue '#41' --line 'ralph line'
fold "$V"
LP="$(git -C "$V" show "$B:projects/proj/.squad/progress.txt")"
check "race: hook line kept" 1 "$(printf '%s\n' "$LP" | grep -c '^\[#40\] hook line$')"
check "race: ralph line kept" 1 "$(printf '%s\n' "$LP" | grep -c '^\[#41\] ralph line$')"
check "race: earlier lines not duplicated" 1 "$(printf '%s\n' "$LP" | grep -c '^\[#5\] resolved')"
check "pr: nothing of ours ever dirty in the checkout" "" "$(git -C "$V" status --porcelain)"

# 9. Another session switches the vault checkout while our working state is unfolded (#424 fix round).
mkvault w '{"vault_main": "pr"}'; V="$TMPROOT/w"; D="$(date +%Y-%m-%d)"; RUNREL=projects/proj/.squad/ralph-run.md
printf '%s\n' "$RUN" > "$V/$RUNREL"; git -C "$V" add -A; git -C "$V" commit -qm run; git -C "$V" push -q origin main 2>/dev/null
sp "$V" run-row --issue '#5' --set Attempts=2
sp "$V" append --issue '#7' --line 'resolved. PR: #8 (base: main). Notes: n'
check "switch: our files not dirty in the checkout" "" "$(git -C "$V" status --porcelain)"
git -C "$V" switch -qc lore/other-2026-11-03; check "switch: other session's switch succeeds" 0 "$?"
sp "$V" where --file run; F="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "switch: where reads Attempts=2" 1 "$(grep -c '^| #5 .*| 2 | 0 |' "$F")"
sp "$V" where --file progress; F="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "switch: where reads the appended line" 1 "$(grep -c '^\[#7\] .*PR: #8' "$F")"
fold "$V"
check "switch: session branch has the row" 1 "$(git -C "$V" show "lore/proj-$D:$RUNREL" | grep -c '^| #5 .*| 2 | 0 |')"
check "switch: session branch has the line" 1 "$(git -C "$V" show "lore/proj-$D:projects/proj/.squad/progress.txt" | grep -c '^\[#7\]')"
check "switch: other branch has none of our files" 0 "$(git -C "$V" show lore/other-2026-11-03:projects/proj/.squad/progress.txt 2>/dev/null | grep -c '^\[#7\]')"
check "switch: checkout still clean after the fold" "" "$(git -C "$V" status --porcelain)"
# a fold off the default branch in a direct-mode vault applies nothing
mkvault fd '{"vault_main": "direct"}'; V2="$TMPROOT/fd"
sp "$V2" log --source forge --line 'wait'
git -C "$V2" switch -qc feature/y; fold "$V2"
[ -f "$V2/projects/proj/.squad/session.log" ] && bad "direct off main: fold leaves the checkout alone" || ok "direct off main: fold leaves the checkout alone"
check "direct off main: event waits" 1 "$(ls "$V2"/projects/proj/.squad/inbox/*.ev | wc -l | tr -d ' ')"

# 10. Vault checkout off its default branch (#422): another session's branch.
mkdir -p "$TMPROOT/bin"; printf '#!/bin/sh\nexit 0\n' > "$TMPROOT/bin/gh"; chmod +x "$TMPROOT/bin/gh"
PRCFG='{"vault_main": "pr"}'
D="$(date +%Y-%m-%d)"
mkvault o "$PRCFG"; V="$TMPROOT/o"; RUNREL=projects/proj/.squad/ralph-run.md
printf '%s\n' "$RUN" > "$V/$RUNREL"; git -C "$V" add -A; git -C "$V" commit -qm run; git -C "$V" push -q origin main 2>/dev/null
git -C "$V" switch -qc lore/other-2026-11-03
printf 'other session wip\n' >> "$V/projects/proj/.squad/progress.txt"   # dirty, same path
sp "$V" where --file run
WT="$V/.claude/worktrees/lore-proj-$D"
check "off main: where returns the session worktree path" "$WT/$RUNREL" "$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
sp "$V" run-row --issue '#5' --set 'State=building'
check "off main: run-row applied" "OUTCOME=applied" "$(printf '%s\n' "$OUT" | sed -n 1p)"
sp "$V" where --file run
check "off main: row reads back from where's path" 1 "$(grep -c '^| #5 .*building' "$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')")"
fold "$V"
check "off main: row committed on the session branch" 1 "$(git -C "$V" show "lore/proj-$D:$RUNREL" | grep -c '^| #5 .*building')"
check "off main: checkout run file untouched" 0 "$(grep -c building "$V/$RUNREL")"
sp "$V" append --issue '#30' --line 'resolved. PR: #31 (base: main). Notes: n'
sp "$V" append --issue '#30' --line 'resolved. PR: #31 (base: main). Notes: n'
check "off main: append dedupes on the session copy" "unchanged" "$(printf '%s\n' "$OUT" | sed -n 's/^OUTCOME=//p')"
check "off main: other session's uncommitted edit survives" 1 "$(grep -c 'other session wip' "$V/projects/proj/.squad/progress.txt")"
check "off main: other session's edit not in our commit" 0 "$(git -C "$V" show "lore/proj-$D:projects/proj/.squad/progress.txt" | grep -c 'other session wip')"
fold "$V"
check "off main: our line on the session branch" 1 "$(git -C "$V" show "lore/proj-$D:projects/proj/.squad/progress.txt" | grep -c '^\[#30\]')"
check "off main: our line not in the checkout" 0 "$(grep -c '^\[#30\]' "$V/projects/proj/.squad/progress.txt")"
check "off main: other branch has no new commit" "run" "$(git -C "$V" log -1 --format=%s lore/other-2026-11-03)"
# finish pushes the session branch although the checkout is off main
(PATH="$TMPROOT/bin:$PATH"; . "$TMPROOT/lore/hooks/lore-common.sh"; lore_vault_finish "$V" >/dev/null 2>&1)
check "off main: finish pushed the session branch" 1 "$(git -C "$TMPROOT/o-origin.git" branch --list "lore/proj-$D" | wc -l | tr -d ' ')"
# direct mode off main: exit 10, never "applied"
mkvault od '{"vault_main": "direct"}'; V="$TMPROOT/od"; git -C "$V" switch -qc feature/x
sp "$V" append --issue '#40' --line 'resolved. PR: #41 (base: main). Notes: n'
check "off main direct: append exits 10" 10 "$RC"
check "off main direct: no applied outcome" 0 "$(printf '%s\n' "$OUT" | grep -c 'OUTCOME=applied')"
check "off main direct: nothing written" "" "$(git -C "$V" status --porcelain)"

# 10b. Content branch checked out (#502): a branch that carries real commits of its own.
# Neither the writers nor the SessionEnd hook may add a commit to it, in PR mode
# (session worktree) or direct mode (refusal, exit 10).
# Local-only vaults (no origin) are out of scope here by design (#427).
# The fixture must reach the writers: every sourced helper copied, path-resolve.sh executable.
:
chmod +x "$TMPROOT/lore/hooks/path-resolve.sh"
mkdir -p "$TMPROOT/cpbin"; printf '#!/bin/sh\ncat >/dev/null\nexit 1\n' > "$TMPROOT/cpbin/claude"; chmod +x "$TMPROOT/cpbin/claude"
for MODE502 in pr direct; do
  mkvault c-$MODE502 "{\"vault_main\": \"$MODE502\"}"; V="$TMPROOT/c-$MODE502"
  printf -- '---\ntitle: s\n---\n# Status\nLast updated: 2020-01-01 00:00 by x\n\n## Goal\n\n## Last checkpoint\n\n## Context refs\n' > "$V/projects/proj/status.md"
  printf '# Index\n\n## Projects\n\n| Project | Status | Last updated |\n|---|---|---|\n| [proj](/projects/proj/status.md) | active | 2019-01-01 |\n' > "$V/INDEX.md"
  git -C "$V" add -A; git -C "$V" commit -qm status; git -C "$V" push -q origin main 2>/dev/null
  git -C "$V" switch -qc content/x; echo c > "$V/c.txt"; git -C "$V" add c.txt; git -C "$V" commit -qm content
  TIP="$(git -C "$V" rev-parse content/x)"
  sp "$V" append --issue '#1' --line 't'
  if [ "$MODE502" = pr ]; then check "content branch $MODE502: append exits 0" 0 "$RC"; else check "content branch $MODE502: append exits 10" 10 "$RC"; fi
  sp "$V" log --source seed --line x
  if [ "$MODE502" = pr ]; then check "content branch $MODE502: log exits 0" 0 "$RC"; else check "content branch $MODE502: log exits 10" 10 "$RC"; fi
  fold "$V"
  printf '{"cwd":"%s","session_id":"s502"}' "$TMPROOT" | SECOND_BRAIN_PATH="$V" PATH="$TMPROOT/cpbin:$PATH" bash "$TMPROOT/lore/hooks/lore-checkpoint.sh" >"$TMPROOT/hook-out" 2>&1
  sleep 1.5
  # Positive signal that the hook reached its writers (a guard bail would pass the
  # "no commit" checks trivially): PR mode lands the INDEX sync on the vault-level
  # session branch, direct mode refuses at the off-default guard and logs it.
  if [ "$MODE502" = pr ]; then
    check "content branch pr: INDEX sync committed on the vault-level session branch" 1 \
      "$(git -C "$V" log --format=%s --branches='lore/_vault-*' | grep -c '^lore: index proj')"
  else
    check "content branch direct: hook refused at the off-default guard" 1 \
      "$(grep -c 'not on its default branch' "$V/projects/proj/.lore-checkpoint.log" 2>/dev/null)"
  fi
  check "content branch $MODE502: no commit on content/x" "$TIP" "$(git -C "$V" rev-parse content/x)"
  check "content branch $MODE502: no lore: commit on content/x" 0 "$(git -C "$V" log --format=%s main..content/x | grep -c '^lore:')"
  check "content branch $MODE502: checkout files not modified by us" "" "$(git -C "$V" status --porcelain --untracked-files=no)"
done

# run-rename (#479): a batch branch renamed/squashed after Ralph
mkvault rn; V="$TMPROOT/rn"; RRF="$V/projects/proj/.squad/ralph-run.md"
cp "$TMPROOT/run.md" "$RRF"; sed -i.bak 's/| - | - | pending |/| abc1234 | APPROVED | resolved |/' "$RRF"; rm -f "$RRF.bak"
sp "$V" run-rename --issue '#5' --branch 5-renamed --head def5678
check "run-rename: exits 0" 0 "$RC"
check "run-rename: applied" 1 "$(printf '%s\n' "$OUT" | grep -c 'OUTCOME=applied')"
check "run-rename: Branch updated" 1 "$(cnt "$RRF" '^\| #5 \| 5-renamed \| main \|')"
check "run-rename: Head column added with the sha" 1 "$(cnt "$RRF" '^\| #5 .*\| abc1234 \| APPROVED \| resolved \| def5678 \|$')"
check "run-rename: other rows get the Head default" 1 "$(cnt "$RRF" '^\| #6 .*\| - \|$')"
check "run-rename: stacked row's Base follows" 1 "$(cnt "$RRF" '^\| #6 \| 6-b \| 5-renamed \|')"
check "run-rename: progress line appended" 1 "$(cnt "$V/projects/proj/.squad/progress.txt" '^\[#5\] branch renamed: 5-a -> 5-renamed \(base: main, head: def5678, reviewed: abc1234\)')"
sp "$V" run-rename --issue '#5' --branch 5-renamed --head def5678
check "run-rename: repeat is unchanged" 1 "$(printf '%s\n' "$OUT" | grep -c 'OUTCOME=unchanged')"
sp "$V" run-rename --issue '#5' --branch 5-renamed --head 0000aaa --base other
check "run-rename: re-squash updates Head and Base, keeps Reviewed" 1 "$(cnt "$RRF" '^\| #5 \| 5-renamed \| other \|.*\| abc1234 \|.*\| 0000aaa \|$')"
check "run-rename: rewrite line says rewritten" 1 "$(cnt "$V/projects/proj/.squad/progress.txt" '^\[#5\] branch rewritten: 5-renamed \(base: other, head: 0000aaa')"
sp "$V" run-rename --issue '#99' --branch x
check "run-rename: unknown row exits 10" 10 "$RC"
sp "$V" run-rename --issue '#5'
check "run-rename: missing --branch exits 2" 2 "$RC"

# run-rename (#888): rows of a group share a branch; all of them follow. A third row is untouched.
mkvault rg; V="$TMPROOT/rg"; RRF="$V/projects/proj/.squad/ralph-run.md"
cat > "$RRF" <<'EOR'
Status: running

| Issue | Branch | Base | Attempts | Rounds | Reviewed | Verdict | State | Contests |
|-------|--------|------|----------|--------|----------|---------|-------|----------|
| #12 | 12-a | main | 1 | 0 | - | - | running | 0/- |
| #14 | 12-a | main | 0 | 0 | - | - | pending | 0/- |
| #15 | 15-c | main | 0 | 0 | - | - | pending | 0/- |
EOR
sp "$V" run-rename --issue '#14' --branch 12-new --head def5678 --base other
check "run-rename shared: applied" 1 "$(printf '%s\n' "$OUT" | grep -c 'OUTCOME=applied')"
check "run-rename shared: both rows renamed, with Base and Head" 2 "$(cnt "$RRF" '^\| #1[24] \| 12-new \| other \|.*\| def5678 \|$')"
check "run-rename shared: third row unchanged" 1 "$(cnt "$RRF" '^\| #15 \| 15-c \| main \| 0 \| 0 \| - \| - \| pending \| 0/- \| - \|$')"
check "run-rename shared: one progress line" 1 "$(cnt "$V/projects/proj/.squad/progress.txt" 'branch renamed: 12-a -> 12-new')"
sp "$V" run-rename --issue '#14' --branch 12-new --head def5678 --base other
check "run-rename shared: repeat is unchanged" 1 "$(printf '%s\n' "$OUT" | grep -c 'OUTCOME=unchanged')"

# run-rename is all-or-nothing and resolves once per invocation (#622): a logging shim in front of
# the real one counts the calls and fails `progress append` on demand.
mkvault rb; V="$TMPROOT/rb"; RRF="$V/projects/proj/.squad/ralph-run.md"
cp "$TMPROOT/run.md" "$RRF"; sed -i.bak 's/| - | - | pending |/| abc1234 | APPROVED | resolved |/' "$RRF"; rm -f "$RRF.bak"
REALSHIM="$XDG_DATA_HOME/lore/bin/lore"; cp "$REALSHIM" "$TMPROOT/real-shim"
cat > "$REALSHIM" <<EOSH
#!/bin/sh
echo "\$*" >> "$TMPROOT/shim.log"
if [ -f "$TMPROOT/fail-append" ] && [ "\$1" = progress ] && [ "\$2" = append ]; then echo "lore: injected failure" >&2; exit 20; fi
exec "$TMPROOT/real-shim" "\$@"
EOSH
chmod 755 "$REALSHIM"
BEFORE="$(cat "$RRF")"; : > "$TMPROOT/fail-append"; : > "$TMPROOT/shim.log"
sp "$V" run-rename --issue '#5' --branch 5-renamed --head def5678
check "run-rename: failed progress append exits 20" 20 "$RC"
check "run-rename: failed append leaves ralph-run.md unchanged" "$BEFORE" "$(cat "$RRF")"
check "run-rename: failed append leaves no stray file" 0 "$(ls "$(dirname "$RRF")" | grep -c 'bak\.\|tmp\.\|snap\.')"
check "run-rename: failed append wrote no progress line" 0 "$(cnt "$V/projects/proj/.squad/progress.txt" 'branch renamed')"
rm -f "$TMPROOT/fail-append"; : > "$TMPROOT/shim.log"
sp "$V" run-rename --issue '#5' --branch 5-renamed --head def5678
check "run-rename after a failed append: applied" 1 "$(printf '%s\n' "$OUT" | grep -c 'OUTCOME=applied')"
check "run-rename: one 'root --read' call" 1 "$(grep -cx 'root --read' "$TMPROOT/shim.log")"
check "run-rename: one 'root' write-root call" 1 "$(grep -cx 'root' "$TMPROOT/shim.log")"
check "run-rename: no resolve call with --head" 0 "$(grep -c '^resolve' "$TMPROOT/shim.log")"
check "run-rename: stacked row edited in the same invocation" 1 "$(cnt "$RRF" '^\| #6 \| 6-b \| 5-renamed \|')"
: > "$TMPROOT/shim.log"
sp "$V" run-row --issue '#5' --set Reviewed=zzz9999
check "run-row: one 'root --read' call" 1 "$(grep -cx 'root --read' "$TMPROOT/shim.log")"
check "run-row: one 'root' call" 1 "$(grep -cx 'root' "$TMPROOT/shim.log")"
check "run-row: no resolve call" 0 "$(grep -c '^resolve' "$TMPROOT/shim.log")"
cp "$TMPROOT/real-shim" "$REALSHIM"

# no project (#441): exit 10 with the reason, never a usage error
mkdir -p "$TMPROOT/hooks-np"
cp "$TMPROOT"/core/hooks/{squad-run.sh,squad-lore,squad-common.sh} "$TMPROOT/hooks-np/"
cat > "$TMPROOT/hooks-np/path-resolve.sh" <<'EOP'
#!/usr/bin/env bash
[ "${1:-}" = "--state-name" ] && { echo .squad; exit 0; }
echo "VAULT_PATH=$SECOND_BRAIN_PATH"; echo "PROJECT_ROOT="; echo "DISPLAY_NAME="
echo "SQUAD_DIR="; echo "TRACKER_MODE=detached"; echo "STATE_DIR="
EOP
mkvault np
# (log/append are Lore verbs now: `lore progress` owns their no-project exit.)
for args in "run-status --value Done" "run-write --from /dev/null"; do
  NPX="$TMPROOT/hooks-np/squad-run.sh"
  (cd "$TMPROOT" && SECOND_BRAIN_PATH="$TMPROOT/np" bash $NPX $args >/dev/null 2>"$TMPROOT/err"); RC=$?
  check "no project: ${args%% *} exits 10" 10 "$RC"
done
# run-* verbs: `lore root` exit 10 (no project) passes through as exit 10 with REASON=no-project.
mkdir -p "$TMPROOT/xdg-np/lore/bin" "$TMPROOT/plug-np/hooks"
printf '#!/bin/sh\necho "lore: no project for this root" >&2; exit 10\n' > "$TMPROOT/plug-np/hooks/lore"; chmod 755 "$TMPROOT/plug-np/hooks/lore"
printf '#!/bin/sh\nLORE_PLUGIN_DIR='"'%s'"'\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$TMPROOT/plug-np" > "$TMPROOT/xdg-np/lore/bin/lore"; chmod 755 "$TMPROOT/xdg-np/lore/bin/lore"
for args in "run-status --value Done" "run-write --from /dev/null" "run-row --issue 1 --set A=b" "env-write --from /dev/null" "where --file run"; do
  out="$(cd "$TMPROOT" && XDG_DATA_HOME="$TMPROOT/xdg-np" bash "$TMPROOT/hooks-np/squad-run.sh" $args 2>/dev/null; echo "rc=$?")"
  case "$out" in *REASON=no-project*rc=10) ok "no project: ${args%% *} exits 10 REASON=no-project" ;; *) bad "no project ${args%% *}: $out" ;; esac
done
# lore event with an empty --project: precondition (10), not the usage line (2)
(SECOND_BRAIN_PATH="$TMPROOT/np" bash "$TMPROOT/hooks/lore" event --vault "$TMPROOT/np" --project "" --source s --kind log --line x >/dev/null 2>"$TMPROOT/err"); RC=$?
check "lore event: empty project exits 10" 10 "$RC"
grep -q 'no project mapped' "$TMPROOT/err" && ok "lore event: empty project reason" || bad "lore event reason"
(SECOND_BRAIN_PATH="$TMPROOT/np" bash "$TMPROOT/hooks/lore" event --vault "$TMPROOT/np" --project p >/dev/null 2>&1); RC=$?
check "lore event: missing fields still exit 2" 2 "$RC"

# 11. squad-run.sh directly (#593): env-write, Lore missing, usage.
SR="$TMPROOT/core/hooks/squad-run.sh"
mkvault r; V="$TMPROOT/r"
sr() { (cd "$TMPROOT" && SECOND_BRAIN_PATH="$V" bash "$SR" "$@" >"$TMPROOT/out" 2>"$TMPROOT/err"); RC=$?; OUT="$(cat "$TMPROOT/out")"; }
sr run-status --value done; check "run-status without ralph-run.md: exit 10" 10 "$RC"
sr run-write --from "$TMPROOT/run.md"; sr run-row --issue 5 --set Status=done
check "run-row --issue 5 (no #): unknown column Status is exit 10" 10 "$RC"
sr run-row --issue 5 --set State=done; check "run-row bare issue id: applied" "OUTCOME=applied" "$(printf '%s\n' "$OUT" | sed -n 1p)"
# 11b (#599): run-state changes are `progress` events from source ralph, key #<issue>.
IBX="$V/projects/proj/.squad/inbox"
evgrep() { grep -l "$1" "$IBX"/*.ev 2>/dev/null | wc -l | tr -d ' '; }
check "run-row: progress event, key #5" 1 "$(grep -l '^KEY=#5$' "$IBX"/*.ev | xargs grep -l '^KIND=progress$' | xargs grep -l '^SOURCE=ralph$' | wc -l | tr -d ' ')"
check "run-write: batch start event" 1 "$(evgrep '^LINE=batch started')"
sr run-status --value finished; check "run-status: batch status event" 1 "$(evgrep '^LINE=batch status: finished')"
sr run-row --issue 5 --set State=done; check "run-row repeat (unchanged): no second event" 1 "$(grep -l '^KEY=#5$' "$IBX"/*.ev | wc -l | tr -d ' ')"
SECOND_BRAIN_PATH="$V" bash "$TMPROOT/hooks/lore" fold --vault "$V" >/dev/null 2>&1
check "run-row event reaches events.log after fold" 1 "$(grep -c '\[ralph\] \[progress\] #5 row #5' "$V/projects/proj/.squad/events.log")"
printf 'A=1\n' > "$TMPROOT/e.env"
sr env-write --from "$TMPROOT/e.env"; check "env-write: applied" "0 OUTCOME=applied CHANGED=yes" "$RC $(printf '%s' "$OUT" | grep -v '^FILE=' | tr '\n' ' ' | sed 's/ $//')"
EF="$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "env-write: content copied" "A=1" "$(cat "$EF")"
sr env-write --from "$TMPROOT/e.env"; check "env-write: repeat unchanged" "OUTCOME=unchanged" "$(printf '%s\n' "$OUT" | grep OUTCOME)"
printf 'A=2\n' > "$TMPROOT/e.env"; sr env-write --from "$TMPROOT/e.env"; check "env-write: replaced" "A=2" "$(cat "$EF")"
sr where --file env; check "where --file env: same path" "$EF" "$(printf '%s\n' "$OUT" | sed -n 's/^FILE=//p')"
check "env-write: no temp file left" 0 "$(ls "$(dirname "$EF")" | grep -c 'tmp\.')"
sr env-write; check "env-write without --from: exit 2" 2 "$RC"
sr env-write --from "$TMPROOT/e.env" extra; check "env-write extra argument: exit 2" 2 "$RC"
sr env-write --from "$TMPROOT/nope"; check "env-write missing source: exit 20" 20 "$RC"
sr where; check "where without --file: exit 2" 2 "$RC"
# Lore missing: every verb exits 20 with the squad-lore fix message.
for args in "run-write --from $TMPROOT/f" "run-row --issue 5 --set State=x" "run-rename --issue 5 --branch b" "run-status --value done" "env-write --from $TMPROOT/f" "where --file run"; do
  (cd "$TMPROOT" && XDG_DATA_HOME="$TMPROOT/none" SECOND_BRAIN_PATH="$V" bash "$SR" $args >/dev/null 2>"$TMPROOT/err"); RC=$?
  check "lore missing: ${args%% *} exits 20" 20 "$RC"
  grep -q 'then run /lore start' "$TMPROOT/err" && ok "lore missing: ${args%% *} fix message" || bad "lore missing message: $(cat "$TMPROOT/err")"
done
# 12 (#765): the event comes before the state file. A shim in front of the real one refuses
# `event` on demand, or removes the scratch copy after `event` / `progress append`, so the final
# rename fails.
cat > "$REALSHIM" <<EOSH
#!/bin/sh
echo "\$*" >> "$TMPROOT/shim.log"
if [ "\$1" = event ] && [ -f "$TMPROOT/fail-event" ]; then echo "lore: injected failure" >&2; exit 20; fi
if [ -f "$TMPROOT/break-after-\$1" ]; then
  "$TMPROOT/real-shim" "\$@"; rc=\$?; rm -f "\$(cat "$TMPROOT/break-after-\$1")".tmp.*; exit \$rc
fi
exec "$TMPROOT/real-shim" "\$@"
EOSH
chmod 755 "$REALSHIM"
mkvault ef; V="$TMPROOT/ef"; SDIR="$V/projects/proj/.squad"; RRF="$SDIR/ralph-run.md"; PRG="$SDIR/progress.txt"
nev() { ls "$SDIR/inbox" 2>/dev/null | grep -c '\.ev$'; }
stray() { ls -A "$SDIR" | grep -c '\.tmp\.'; }
same() { cmp -s "$1" "$2" && echo same || echo differs; }
sp "$V" run-write --from "$TMPROOT/run.md"
sed 's/^Status: running/Status: paused/' "$TMPROOT/run.md" > "$TMPROOT/run2.md"
# failing <label> <verb args...>: refused event = exit 20, both files byte for byte, no scratch
# file; the retry applies and emits one event.
failing() {
  local l="$1" n; shift; n="$(nev)"
  cp "$RRF" "$TMPROOT/before.run"; cp "$PRG" "$TMPROOT/before.prg"
  : > "$TMPROOT/fail-event"; sp "$V" "$@"; rm -f "$TMPROOT/fail-event"
  check "$l: refused event exits 20" 20 "$RC"
  check "$l: ralph-run.md unchanged" same "$(same "$TMPROOT/before.run" "$RRF")"
  check "$l: progress.txt unchanged" same "$(same "$TMPROOT/before.prg" "$PRG")"
  check "$l: no scratch file, no event" "0 $n" "$(stray) $(nev)"
  : > "$TMPROOT/shim.log"; sp "$V" "$@"
  check "$l: retry applies" "0 OUTCOME=applied" "$RC $(printf '%s\n' "$OUT" | sed -n 1p)"
  check "$l: retry emits one event" "$((n+1))" "$(nev)"
  check "$l: one write-root lookup" 1 "$(grep -cx 'root' "$TMPROOT/shim.log")"
  sp "$V" "$@"
  check "$l: repeat is unchanged, no event" "OUTCOME=unchanged $((n+1))" "$(printf '%s\n' "$OUT" | sed -n 1p) $(nev)"
}
failing run-write run-write --from "$TMPROOT/run2.md"
failing run-status run-status --value complete
failing run-row run-row --issue '#5' --set Attempts=7
failing run-rename run-rename --issue '#5' --branch 5-new --head def5678
check "run-rename retry: one progress line" 1 "$(cnt "$PRG" 'branch renamed: 5-a -> 5-new')"

# The mirror case: the event is recorded and the write fails. Exit 20, state as it was; the retry
# applies, and fold keeps one of the two same-key events.
fold "$V"; : > "$SDIR/events.log"
printf '%s' "$RRF" > "$TMPROOT/break-after-event"
cp "$RRF" "$TMPROOT/before.run"
sp "$V" run-row --issue '#6' --set Attempts=8
check "write fails after the event: exit 20" 20 "$RC"
grep -q 'event is recorded, a retry is safe' "$TMPROOT/err" && ok "write fails after the event: says retry" || bad "message: $(cat "$TMPROOT/err")"
check "write fails after the event: state unchanged, event kept" "same 1 0" "$(same "$TMPROOT/before.run" "$RRF") $(nev) $(stray)"
rm -f "$TMPROOT/break-after-event"
sp "$V" run-row --issue '#6' --set Attempts=8
check "write fails after the event: retry applies" "0 2" "$RC $(nev)"
fold "$V"
check "same event twice: fold keeps one line" 1 "$(cnt "$SDIR/events.log" 'row #6: Attempts=8')"
check "same event twice: inbox drained" 0 "$(nev)"

# run-rename: the write fails after the progress line. The retry completes it without a second line.
printf '%s' "$RRF" > "$TMPROOT/break-after-progress"
cp "$RRF" "$TMPROOT/before.run"
sp "$V" run-rename --issue '#5' --branch 5-last --head 1111aaa
check "run-rename, write fails after the progress line: exit 20" 20 "$RC"
check "run-rename, write fails after the progress line: run file unchanged" "same 0" "$(same "$TMPROOT/before.run" "$RRF") $(stray)"
rm -f "$TMPROOT/break-after-progress"
sp "$V" run-rename --issue '#5' --branch 5-last --head 1111aaa
check "run-rename retry: applied" "0 OUTCOME=applied" "$RC $(printf '%s\n' "$OUT" | sed -n 1p)"
check "run-rename retry: rows and stacked base follow" "1 1" "$(cnt "$RRF" '^\| #5 \| 5-last \|') $(cnt "$RRF" '^\| #6 \| 6-b \| 5-last \|')"
check "run-rename retry: no duplicate progress line" 1 "$(cnt "$PRG" '^\[#5\] branch renamed: 5-new -> 5-last ')"

# PR-mode vault with a session worktree: events go to the vault inbox, which the fold reads, never
# to the worktree's own inbox.
mkvault ep '{"vault_main": "pr"}'; V="$TMPROOT/ep"
sp "$V" run-write --from "$TMPROOT/run.md"
sp "$V" run-row --issue '#5' --set Attempts=2
WTS="$(echo "$V"/.claude/worktrees/lore-proj-*)/projects/proj/.squad"
check "pr: both events in the vault inbox" 2 "$(ls "$V/projects/proj/.squad/inbox" | grep -c '\.ev$')"
check "pr: none in the worktree inbox" 0 "$(ls "$WTS/inbox" 2>/dev/null | grep -c '\.ev$')"
fold "$V"
check "pr: the fold applies the row event" 1 "$(cnt "$WTS/events.log" 'row #5: Attempts=2')"
cp "$TMPROOT/real-shim" "$REALSHIM"

# squad-run.sh sources nothing under lore/.
[ "$(grep -cE '^\s*(\.|source|bash) .*lore/' "$REPO_ROOT/claude/core/hooks/squad-run.sh")" = 0 ] && ok "squad-run.sh does not source lore files" || bad "squad-run.sh references lore files"

echo "---"; echo "passed: $PASS failed: $FAIL"
[ "$FAIL" -eq 0 ]
