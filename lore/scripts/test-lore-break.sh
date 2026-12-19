#!/usr/bin/env bash
# Tests `lore break` (#817) on a fixture vault with a stub tmux and gh (no network): one checkpoint
# per project per run (a second run in the same minute adds none), probes (--help, dry runs) write
# nothing to session.log or the inbox, an unanswered worker is unknown and never closed, and
# "safe to close" is yes only for a clean, pushed vault. Plain bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-break TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null SQUAD_INCIDENTS=off
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset TMUX
BREAK="$REPO_ROOT/lore/hooks/lore-break.sh"; LORE="$REPO_ROOT/lore/hooks/lore"

# Stub gh: no PRs, nothing to merge.
mkdir -p "$TMP/bin"
printf '#!/bin/sh\n[ "$1 $2" = "pr list" ] && echo "[]"\nexit 0\n' > "$TMP/bin/gh"

# Stub tmux. PANES/<session> is the pane text; PANES/<session>.mode: saved | unsaved | silent | attached.
export PANES="$TMP/panes" TMUXLOG="$TMP/tmux.log"; mkdir -p "$PANES"; : > "$TMUXLOG"
cat > "$TMP/bin/tmux" <<'T'
#!/bin/sh
echo "$*" >> "$TMUXLOG"
cmd="$1"; shift
t=""; txt=""
while [ $# -gt 0 ]; do
  case "$1" in -t) t="$2"; shift 2 ;; -l) shift ;; --) txt="$2"; shift 2 ;; -F|-S) shift 2 ;; -p|-J) shift ;; *) [ -z "$txt" ] && txt="$1"; shift ;; esac
done
case "$cmd" in
  list-sessions) for f in "$PANES"/*.mode; do [ -f "$f" ] && basename "$f" .mode; done ;;
  display-message) [ "$(cat "$PANES/$t.mode")" = attached ] && echo 1 || echo 0 ;;
  send-keys)
    case "$txt" in
      /exit) [ "$(cat "$PANES/$t.mode" 2>/dev/null)" = exits ] && rm -f "$PANES/$t.mode" "$PANES/$t" ;;
      *BREAK-*)
        tok="$(printf '%s' "$txt" | sed -n 's/.*\(BREAK-[A-Za-z0-9]*\).*/\1/p')"
        printf '> %s\n' "$txt" >> "$PANES/$t"
        case "$(cat "$PANES/$t.mode")" in
          saved) echo "$tok SAVED" >> "$PANES/$t" ;;
          unsaved) echo "$tok UNSAVED 2 files not pushed" >> "$PANES/$t" ;;
        esac ;;
    esac ;;
  capture-pane) cat "$PANES/$t" 2>/dev/null ;;
  has-session) [ -f "$PANES/$t.mode" ]; exit $? ;;
  kill-session) rm -f "$PANES/$t.mode" "$PANES/$t" ;;
esac
exit 0
T
chmod +x "$TMP/bin/gh" "$TMP/bin/tmux"; PATH="$TMP/bin:$PATH"
export LORE_RUNNER_SETTLE=0

mkvault() {  # mkvault <dir>: vault with origin and projects p and q
  git init -q --bare -b main "$1.origin"
  git init -q -b main "$1"; git -C "$1" remote add origin "$1.origin"
  for p in p q; do
    mkdir -p "$1/projects/$p"
    printf -- '---\ntitle: s\n---\n# Status\n\n## Last checkpoint\n\n## Context refs\n- x\n' > "$1/projects/$p/status.md"
    : > "$1/projects/$p/session.log"
  done
  git -C "$1" add -A; git -C "$1" commit -qm init; git -C "$1" push -q origin main
}
V="$TMP/vault"; mkvault "$V"
run() { ( cd "$TMP" && SECOND_BRAIN_PATH="$V" bash "$BREAK" --vault "$V" "$@" 2>"$TMP/err" ); }
snap() { ( cd "$V" && { cat projects/p/session.log projects/q/session.log; find projects -path '*/inbox/*' -type f | sort; } | cksum ); }

# AC2: probes write nothing to session.log or the inbox.
S0="$(snap)"
for verb in checkpoint event fold progress break; do
  ( cd "$V" && SECOND_BRAIN_PATH="$V" bash "$LORE" $verb --help >/dev/null 2>&1 </dev/null )
  ( cd "$V" && SECOND_BRAIN_PATH="$V" bash "$LORE" $verb --dry-run >/dev/null 2>&1 </dev/null )
done
( cd "$V" && SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-checkpoint.sh" --help >/dev/null 2>&1 </dev/null; echo "rc=$?" > "$TMP/rc" )
check "checkpoint script --help exits 2" "rc=2" "$(cat "$TMP/rc")"
( cd "$V" && SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-checkpoint.sh" --dry-run >/dev/null 2>&1 </dev/null )
check "probes leave session.log and the inbox unchanged" "$S0" "$(snap)"
check "probes leave the vault clean" "" "$(git -C "$V" status --porcelain)"
run --bogus >/dev/null; rc=$?; check "unknown flag exits 2" 2 "$rc"
run --resume noequals >/dev/null; check "bad --resume exits 2" 2 "$?"

# Workers: one saved, one unsaved, one silent, one with a human attached.
for w in w-ok:saved w-dirty:unsaved w-silent:silent w-human:attached; do echo "${w#*:}" > "$PANES/${w%%:*}.mode"; : > "$PANES/${w%%:*}"; done

# Short break (no --close): nothing is stopped; the silent worker is unknown.
R1="$(run --timeout 2 --resume p="Next session: finish #5" --resume q="Next session: review")"; check "exit 0" 0 "$?"
has "saved worker" "BREAK_WORKER=w-ok|saved||open" "$R1"
has "unsaved worker" "BREAK_WORKER=w-dirty|unsaved|2 files not pushed|open" "$R1"
has "silent worker unknown" "BREAK_WORKER=w-silent|unknown||open" "$R1"
has "attached worker unknown" "BREAK_WORKER=w-human|unknown||open" "$R1"
hasnt "short break stops nothing" "kill-session" "$(cat "$TMUXLOG")"
check "attached session is never typed into" 0 "$(grep -c 'send-keys -t w-human' "$TMUXLOG")"
has "p checkpoint written" "BREAK_CHECKPOINT=p|written|" "$R1"
has "q checkpoint written" "BREAK_CHECKPOINT=q|written|" "$R1"
check "p: one checkpoint line" 1 "$(grep -c 'break .*: Next session: finish #5' "$V/projects/p/status.md")"
check "q: one checkpoint line" 1 "$(grep -c 'break .*: Next session: review' "$V/projects/q/status.md")"
has "unknown worker makes it unsafe" "BREAK_SAFE=no" "$R1"

# AC1: a second run in the same minute adds none (re-run only if the minute did not change).
if [ "$(date '+%Y-%m-%d %H:%M')" = "$(grep -o 'break [0-9-]* [0-9:]*' "$V/projects/p/status.md" | head -n1 | sed 's/^break //')" ]; then
  R2="$(run --timeout 1 --resume p="Next session: finish #5" --resume q="Next session: review")"
  has "second run skips p" "BREAK_CHECKPOINT=p|skipped|" "$R2"
  check "still one line for p" 1 "$(grep -c 'break .*: Next session' "$V/projects/p/status.md")"
  check "still one line for q" 1 "$(grep -c 'break .*: Next session' "$V/projects/q/status.md")"
else
  ok "second run skipped (minute rolled over)"; ok "(minute rolled over)"; ok "(minute rolled over)"
fi

# AC4: safe only when the vault is clean and pushed, and no worker is unsaved or unknown.
git -C "$V" push -q origin main   # a direct-mode vault is never pushed by lore break
for w in w-dirty w-silent w-human; do rm -f "$PANES/$w.mode" "$PANES/$w"; done
R3="$(run --timeout 2 --close)"
has "saved worker closed at end of day" "BREAK_WORKER=w-ok|saved||closed" "$R3"
has "vault clean and pushed" "BREAK_VAULT=0|0" "$R3"
has "safe to close" "BREAK_SAFE=yes" "$R3"
echo scratch > "$V/projects/p/stray.md"
R4="$(run --timeout 1)"
has "uncommitted file counted" "BREAK_VAULT=1|0" "$R4"
has "uncommitted: not safe" "BREAK_SAFE=no" "$R4"
rm -f "$V/projects/p/stray.md"
echo more > "$V/more.md"; git -C "$V" add more.md; git -C "$V" commit -qm local
R5="$(run --timeout 1)"
has "unpushed commit counted" "BREAK_VAULT=0|1" "$R5"
has "unpushed: not safe" "BREAK_SAFE=no" "$R5"
git -C "$V" push -q origin main
has "pushed: safe again" "BREAK_SAFE=yes" "$(run --timeout 1)"

# AC3 at end of day: a silent worker is never closed.
echo silent > "$PANES/w-quiet.mode"; : > "$PANES/w-quiet"
R6="$(run --timeout 1 --close)"
has "silent worker unknown at end of day" "BREAK_WORKER=w-quiet|unknown||open" "$R6"
check "silent worker not killed" 0 "$(grep -c 'kill-session -t w-quiet' "$TMUXLOG")"
[ -f "$PANES/w-quiet.mode" ] && ok "silent session still there" || bad "silent session still there"

# stop: a session that ends on its own after /exit is not killed; one that lingers is killed after the limit.
echo exits > "$PANES/w-exits.mode"; : > "$PANES/w-exits"
: > "$TMUXLOG"
check "stop: self-exiting session reports stopped" "stopped" "$(LORE_RUNNER_SETTLE=2 bash "$REPO_ROOT/lore/hooks/lore-runner.sh" stop w-exits)"
check "stop: self-exiting session not killed" 0 "$(grep -c 'kill-session' "$TMUXLOG")"
echo silent > "$PANES/w-linger.mode"; : > "$PANES/w-linger"
: > "$TMUXLOG"
check "stop: lingering session reports stopped" "stopped" "$(LORE_RUNNER_SETTLE=1 bash "$REPO_ROOT/lore/hooks/lore-runner.sh" stop w-linger)"
check "stop: lingering session killed after the limit" 1 "$(grep -c 'kill-session -t w-linger' "$TMUXLOG")"

echo "---"; echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" = 0 ]
