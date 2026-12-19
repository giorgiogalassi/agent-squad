#!/usr/bin/env bash
# lore-runner.sh -- the worker-session runner interface Lore uses (#817). Lore code asks sessions
# to save and closes them only through this file; no other Lore script calls tmux. #815 replaces
# the implementation behind these three verbs (state file and inbox instead of typed text); the
# callers do not change. Contract: SCRIPT_CONTRACT.md. Bash 3.2.
#
#   lore-runner.sh list                         one worker session name per line (never the caller's own)
#   lore-runner.sh ask <session> <token> <timeout> <text>
#                                               send <text>, wait up to <timeout> seconds for the reply
#                                               `BREAK-<token> SAVED` or `BREAK-<token> UNSAVED <detail>`;
#                                               prints `saved`, `unsaved <detail>` or `unknown`
#   lore-runner.sh stop <session>               end the session (its SessionEnd hooks run); prints `stopped`
#                                               or `failed`
# Current implementation (until #815): tmux. A session is a tmux session; `ask` types the text and
# reads the pane. It never types over a client attached to that session: an attached session is
# `unknown` (a human is there). No tmux, or no server: `list` prints nothing.
# Exit: 0 done (a refused or unanswered ask is not a failure), 2 usage.
set -u
TMUX_BIN="${LORE_TMUX:-tmux}"

usage() { echo "usage: lore-runner.sh list | ask <session> <token> <timeout> <text> | stop <session>" >&2; exit 2; }
have_tmux() { command -v "$TMUX_BIN" >/dev/null 2>&1; }

VERB="${1:-}"; [ $# -gt 0 ] && shift
case "$VERB" in
  list)
    have_tmux || exit 0
    self=""; [ -n "${TMUX:-}" ] && self="$("$TMUX_BIN" display-message -p '#S' 2>/dev/null)"
    "$TMUX_BIN" list-sessions -F '#{session_name}' 2>/dev/null | while IFS= read -r s; do
      [ -n "$s" ] && [ "$s" != "$self" ] && printf '%s\n' "$s"
    done
    exit 0 ;;
  ask)
    [ $# -eq 4 ] || usage
    S="$1"; TOK="$2"; TMO="$3"; TXT="$4"
    case "$TOK" in ''|*[!A-Za-z0-9]*) usage ;; esac
    case "$TMO" in ''|*[!0-9]*) usage ;; esac
    have_tmux || { echo unknown; exit 0; }
    # A human attached to the session may be typing: never type over them.
    att="$("$TMUX_BIN" display-message -p -t "$S" '#{session_attached}' 2>/dev/null)"
    case "${att:-0}" in 0|'') ;; *) echo unknown; exit 0 ;; esac
    "$TMUX_BIN" send-keys -t "$S" -l -- "$TXT" 2>/dev/null && "$TMUX_BIN" send-keys -t "$S" Enter 2>/dev/null \
      || { echo unknown; exit 0; }
    end=$(( $(date +%s) + TMO ))
    while :; do
      rep="$("$TMUX_BIN" capture-pane -p -J -t "$S" -S -200 2>/dev/null | sed -n -E "s/^.*BREAK-$TOK[[:space:]]+(SAVED|UNSAVED)/\\1/p" | tail -n 1)"
      case "$rep" in
        SAVED*) echo saved; exit 0 ;;
        UNSAVED*) d="${rep#UNSAVED}"; d="$(printf '%s' "$d" | sed 's/^[[:space:]]*//' | tr '|\n' '/ ')"; echo "unsaved ${d:-unspecified}"; exit 0 ;;
      esac
      [ "$(date +%s)" -ge "$end" ] && break
      sleep 1
    done
    echo unknown; exit 0 ;;
  stop)
    [ $# -eq 1 ] || usage
    have_tmux || { echo failed; exit 0; }
    # /exit first so Claude Code runs its SessionEnd hooks. Poll for the session to end on its own (every 0.5 s,
    # up to LORE_RUNNER_SETTLE seconds, default 3, the upper bound) and kill it only if it is still there.
    "$TMUX_BIN" send-keys -t "$1" -l -- "/exit" 2>/dev/null && "$TMUX_BIN" send-keys -t "$1" Enter 2>/dev/null
    polls=$(( ${LORE_RUNNER_SETTLE:-3} * 2 ))
    while [ "$polls" -gt 0 ] && "$TMUX_BIN" has-session -t "$1" 2>/dev/null; do sleep 0.5; polls=$(( polls - 1 )); done
    if ! "$TMUX_BIN" has-session -t "$1" 2>/dev/null || "$TMUX_BIN" kill-session -t "$1" 2>/dev/null; then echo stopped; else echo failed; fi
    exit 0 ;;
  *) usage ;;
esac
