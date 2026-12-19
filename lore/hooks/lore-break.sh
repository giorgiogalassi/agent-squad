#!/usr/bin/env bash
# lore-break.sh -- `lore break` (#817): the user is leaving. Saves everything and leaves a resume
# point, then reports whether closing is safe. The skill interprets the user's words (short break,
# end of day, unclear) and passes the result as flags; this script is deterministic. Contract:
# SCRIPT_CONTRACT.md. Bash 3.2.
#
# Usage: lore-break.sh [--vault <dir>] [--timeout <s>] [--close] [--resume <project>=<text>]...
#                      [--merge [<repo>#]<n>]...
#   --timeout  seconds a worker has to answer (default 60). No answer = unknown, never closed.
#   --close    end of day: a worker that answered SAVED is stopped (runner `stop`). Without it
#              (short break) no session is touched.
#   --resume   the touched project and its resume point ("Next session: ..."): exactly one
#              checkpoint line per project per run; a second run in the same minute adds none.
#   --merge    passed to `lore tidy` (PRs the user named; tidy merges only a ready one).
# Steps: 1. ask every worker session (lore-runner.sh) to save and answer; 2. `lore tidy`
# (settled state only); 3. one checkpoint event per --resume project, folded and pushed;
# 4. with --close, stop the workers that answered SAVED; 5. safe-to-close from the vault state.
# Probes (`--help`, unknown flags) exit 2 before anything is read or written.
# Stdout KEY=value: BREAK_WORKER=<session>|saved|unsaved|unknown|<detail>|open|closed
#   BREAK_CHECKPOINT=<project>|written|skipped|failed|<reason>   TIDY_* (from lore tidy)
#   BREAK_VAULT=<uncommitted files>|<unpushed commits>   BREAK_NEEDS=<what is left>
#   BREAK_SAFE=yes|no   then OUTCOME=applied|unchanged and CHANGED=yes|no.
# BREAK_SAFE=yes only when the vault (checkout and worktrees) has no uncommitted files, no commit
# on a local branch that no remote has, and no worker is unsaved or unknown.
# Exit: 0 done (findings are not failures), 2 usage, 20 vault resolution failed.
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"
USAGE="usage: lore break [--vault <dir>] [--timeout <s>] [--close] [--resume <project>=<text>]... [--merge [<repo>#]<n>]..."

VAULT=""; TIMEOUT=60; CLOSE=no; RESUMES=""; MERGES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --vault) [ $# -ge 2 ] || lore_fail 2 "$USAGE"; VAULT="$2"; shift 2 ;;
    --timeout) [ $# -ge 2 ] || lore_fail 2 "$USAGE"
               case "$2" in ''|*[!0-9]*) lore_fail 2 "--timeout takes whole seconds" ;; esac
               TIMEOUT="$2"; shift 2 ;;
    --close) CLOSE=yes; shift ;;
    --resume) [ $# -ge 2 ] || lore_fail 2 "$USAGE"
              case "$2" in [A-Za-z0-9_.-]*=?*) ;; *) lore_fail 2 "--resume takes <project>=<text>" ;; esac
              case "${2%%=*}" in */*|.*) lore_fail 2 "invalid project name: ${2%%=*}" ;; esac
              RESUMES="${RESUMES}${2}
"; shift 2 ;;
    --merge) [ $# -ge 2 ] || lore_fail 2 "$USAGE"; MERGES="${MERGES}${2}
"; shift 2 ;;
    *) lore_fail 2 "$USAGE" ;;
  esac
done
if [ -z "$VAULT" ]; then lore_resolve || exit 20; VAULT="$VAULT_PATH"; fi
[ -d "$VAULT" ] || lore_fail 20 "vault not found: $VAULT"

LORE="$HOOK_DIR/lore"
RUNNER="${LORE_RUNNER:-$HOOK_DIR/lore-runner.sh}"
CHANGED=no; NEEDS=0; UNKNOWN_OR_UNSAVED=0
need() { lore_emit BREAK_NEEDS "$1"; NEEDS=$((NEEDS + 1)); }
SN="$(lore_state_name "$VAULT")"; [ -n "$SN" ] || SN=.squad

# 1. Ask every worker session. Asks go out one after another; each waits its own timeout.
TOKEN="b$(date +%s)$$"
ASK="Lore break: the user is leaving. Commit and push your repo changes and update your project status, then reply with one line: BREAK-$TOKEN followed by SAVED, or by UNSAVED and what is left. Do nothing else."
SAVED_LIST=""; WORKERS=""
while IFS= read -r s; do
  [ -n "$s" ] || continue
  WORKERS="${WORKERS}${s}
"
  ans="$(bash "$RUNNER" ask "$s" "$TOKEN" "$TIMEOUT" "$ASK" 2>/dev/null)"
  case "$ans" in
    saved) SAVED_LIST="${SAVED_LIST}${s}
" ;;
    unsaved*) UNKNOWN_OR_UNSAVED=$((UNKNOWN_OR_UNSAVED + 1)); lore_emit BREAK_WORKER "$s|unsaved|${ans#unsaved }|open"
              need "worker $s has unsaved work: ${ans#unsaved }" ;;
    *) UNKNOWN_OR_UNSAVED=$((UNKNOWN_OR_UNSAVED + 1)); lore_emit BREAK_WORKER "$s|unknown||open"
       need "worker $s did not answer: state unknown, left open" ;;
  esac
done < <(bash "$RUNNER" list 2>/dev/null)

# 2. Tidy settled state; its rows pass through.
TARGS=()
while IFS= read -r m; do [ -n "$m" ] && TARGS+=(--merge "$m"); done <<EOM
$MERGES
EOM
tout="$(bash "$HOOK_DIR/lore-tidy.sh" --vault "$VAULT" ${TARGS[@]+"${TARGS[@]}"} 2>/dev/null)"
printf '%s\n' "$tout" | grep -E '^TIDY_' | grep -v '^TIDY_NOTE=' | while IFS= read -r l; do printf '%s\n' "$l"; done
printf '%s\n' "$tout" | grep -q '^CHANGED=yes' && CHANGED=yes

# 3. One checkpoint per project per minute.
MIN="$(date '+%Y-%m-%d %H:%M')"
break_logged() {  # break_logged <project>: 0 when this minute's break line is already written or waiting
  local p="$1" root d
  root="$(SECOND_BRAIN_PATH="$VAULT" bash "$LORE" root --vault "$VAULT" --project "$p" --read 2>/dev/null | sed -n 's/^ROOT=//p')"
  for d in "$VAULT/projects/$p" ${root:+"$root/projects/$p"}; do
    grep -qF "break $MIN: " "$d/status.md" "$d/$SN/events.log" 2>/dev/null && return 0
    grep -lF "LINE=break $MIN: " "$d/$SN/inbox"/*.ev >/dev/null 2>&1 && return 0
  done
  return 1
}
checkpoint_all() {
  local p t
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    p="${r%%=*}"; t="${r#*=}"
    if [ ! -d "$VAULT/projects/$p" ]; then lore_emit BREAK_CHECKPOINT "$p|failed|no such project in the vault"; need "no checkpoint for $p: not a vault project"; continue; fi
    if break_logged "$p"; then lore_emit BREAK_CHECKPOINT "$p|skipped|already written this minute"; continue; fi
    if SECOND_BRAIN_PATH="$VAULT" bash "$LORE" event --vault "$VAULT" --project "$p" --source lore-break --kind checkpoint \
         --line "break $MIN: $t" >/dev/null 2>&1; then
      lore_emit BREAK_CHECKPOINT "$p|written|"; CHANGED=yes
    else
      lore_emit BREAK_CHECKPOINT "$p|failed|event not written"; need "no checkpoint for $p: event not written"
    fi
  done <<EOR
$RESUMES
EOR
}
fold_push() {
  SECOND_BRAIN_PATH="$VAULT" LORE_LOCK_WAIT=10 bash "$LORE" fold --vault "$VAULT" >/dev/null 2>&1 </dev/null \
    || need "the vault fold failed: pending events are not applied"
  SECOND_BRAIN_PATH="$VAULT" bash "$LORE" push --vault "$VAULT" >/dev/null 2>&1 </dev/null || true
}
checkpoint_all
fold_push

# 4. End of day: stop the workers that said SAVED (never an unsaved or unknown one).
while IFS= read -r s; do
  [ -n "$s" ] || continue
  if [ "$CLOSE" = yes ]; then
    if [ "$(bash "$RUNNER" stop "$s" 2>/dev/null)" = stopped ]; then
      lore_emit BREAK_WORKER "$s|saved||closed"; CHANGED=yes
    else
      lore_emit BREAK_WORKER "$s|saved||open"; need "worker $s is saved but could not be closed"
    fi
  else
    lore_emit BREAK_WORKER "$s|saved||open"
  fi
done <<EOS
$SAVED_LIST
EOS
# Closing fires SessionEnd hooks that may leave events behind.
[ "$CLOSE" = yes ] && [ -n "$SAVED_LIST" ] && fold_push

# 5. Safe to close: from the vault state, read after everything above.
DIRTY=0; UNPUSHED=0
while IFS= read -r l; do
  case "$l" in "worktree "*) n="$(lore_wt_dirty_count "${l#worktree }")"; DIRTY=$((DIRTY + ${n:-0})) ;; esac
done < <(git -C "$VAULT" worktree list --porcelain 2>/dev/null)
if git -C "$VAULT" remote | grep -qx origin; then
  UNPUSHED="$(git -C "$VAULT" rev-list --count --branches --not --remotes 2>/dev/null)"; UNPUSHED="${UNPUSHED:-0}"
fi
lore_emit BREAK_VAULT "$DIRTY|$UNPUSHED"
[ "$DIRTY" -gt 0 ] && need "the vault has $DIRTY uncommitted files"
[ "$UNPUSHED" -gt 0 ] && need "the vault has $UNPUSHED unpushed commits"
if [ "$DIRTY" = 0 ] && [ "$UNPUSHED" = 0 ] && [ "$UNKNOWN_OR_UNSAVED" = 0 ]; then lore_emit BREAK_SAFE yes; else lore_emit BREAK_SAFE no; fi

if [ "$CHANGED" = yes ]; then lore_emit OUTCOME applied; else lore_emit OUTCOME unchanged; fi
lore_emit CHANGED "$CHANGED"
exit 0
