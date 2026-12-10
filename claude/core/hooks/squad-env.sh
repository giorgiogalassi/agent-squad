#!/usr/bin/env bash
# Squad SessionStart env export. Runs `squad-lore resolve` once and appends the six
# resolved values to $CLAUDE_ENV_FILE as shell-quoted `export` lines, so every
# later Bash call in the session (skills and subagents included) sees
# SQUAD_VAULT_PATH, SQUAD_PROJECT_ROOT, SQUAD_DISPLAY_NAME, SQUAD_DIR and
# SQUAD_TRACKER_MODE, SQUAD_STATE_DIR and LORE_STATE_DIR (same value: the
# per-project vault state directory) and LORE_BIN (the dispatcher shim path, installed by the lore plugin)
# without re-running the script. Lore owns the algorithm (PATH_RESOLUTION.md);
# this hook only transports the output of `squad-lore resolve`.
#
# Registered by hooks/hooks.json (SessionStart), matcher startup|clear|compact|resume,
# in its own entry: lore-orient early-exits on resume, so it cannot share one.
# A resumed session likely gets a fresh env file, hence resume is included.
# CwdChanged is deliberately not registered: `lore resolve` resolves a linked
# worktree to its main project, so the values do not change when the session
# works inside a `claude -w` worktree, and a Bash `cd` never changes the project.
#
# Idempotent: earlier SQUAD_* export lines are removed before the new ones are
# appended, so clear/compact never leave duplicates. Never blocks: always exit 0;
# no CLAUDE_ENV_FILE or no usable resolution is a silent no-op.

[ -n "${CLAUDE_ENV_FILE:-}" ] || exit 0

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

# The session's own directory comes from the hook input (cwd), when given.
HOOK_INPUT=""
if [ ! -t 0 ]; then
  IFS= read -r -t 2 -d '' HOOK_INPUT || true
fi
if [ -n "$HOOK_INPUT" ]; then
  if command -v jq >/dev/null 2>&1; then
    HOOK_CWD="$(printf '%s' "$HOOK_INPUT" | jq -r '.cwd // empty' 2>/dev/null)"
  else
    HOOK_CWD="$(printf '%s' "$HOOK_INPUT" | sed -n 's/.*"cwd"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
  fi
  [ -n "$HOOK_CWD" ] && cd "$HOOK_CWD" 2>/dev/null
fi

# squote <value>: single-quoted shell word, safe for spaces and quotes.
squote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

# Dispatcher shim: the lore plugin installs and owns it (its own SessionStart hook, #597).
# This hook only computes its fixed path for LORE_BIN and never writes it. Nothing is
# added to PATH.
LORE_BIN_PATH=""
if [ -n "${XDG_DATA_HOME:-}" ]; then LORE_BIN_PATH="$XDG_DATA_HOME/lore/bin/lore"
elif [ -n "${HOME:-}" ]; then LORE_BIN_PATH="$HOME/.local/share/lore/bin/lore"; fi

# First session: the SessionStart hooks of both plugins run in parallel, so the shim may
# not exist yet. Retry `squad-lore resolve` for up to SQUAD_ENV_SHIM_WAIT seconds (default
# 5); this blocks only this hook. Still missing: export nothing and print the fix message
# as SessionStart context (stdout). No late export: the skills' fallback line runs
# `squad-lore resolve` on the next Bash call.
WAIT_SECS="${SQUAD_ENV_SHIM_WAIT:-5}"
case "$WAIT_SECS" in ''|*[!0-9]*) WAIT_SECS=5 ;; esac
WAIT_TENTHS=$(( WAIT_SECS * 10 ))
ERRF="$(mktemp "${TMPDIR:-/tmp}/squad-env-err.XXXXXX" 2>/dev/null)" || exit 0
while :; do
  RESOLVE_OUT="$("$HOOK_DIR/squad-lore" resolve 2>"$ERRF")"; RESOLVE_RC=$?
  [ "$RESOLVE_RC" = 20 ] && [ "$WAIT_TENTHS" -gt 0 ] || break
  sleep 0.1; WAIT_TENTHS=$((WAIT_TENTHS - 1))
done
if [ "$RESOLVE_RC" = 20 ]; then
  cat "$ERRF"; rm -f "$ERRF"
  exit 0
fi
rm -f "$ERRF" 2>/dev/null
# Parsed line by line, never eval'd: the output is not shell-quoted.
V_VAULT=""; V_ROOT=""; V_NAME=""; V_DIR=""; V_MODE=""; V_STATE=""; GOT_ROOT=0
while IFS='=' read -r _k _v; do
  case "$_k" in
    VAULT_PATH) V_VAULT="$_v" ;;
    PROJECT_ROOT) V_ROOT="$_v"; GOT_ROOT=1 ;;
    DISPLAY_NAME) V_NAME="$_v" ;;
    SQUAD_DIR) V_DIR="$_v" ;;
    TRACKER_MODE) V_MODE="$_v" ;;
    STATE_DIR) V_STATE="$_v" ;;
  esac
done <<EOF_RESOLVE
$RESOLVE_OUT
EOF_RESOLVE
[ "$GOT_ROOT" = 1 ] || exit 0

# Drop earlier lines for our own keys (idempotence), keep everything else.
TMP="$(mktemp "${TMPDIR:-/tmp}/squad-env.XXXXXX" 2>/dev/null)" || exit 0
if [ -f "$CLAUDE_ENV_FILE" ]; then
  grep -Ev '^export (SQUAD_(VAULT_PATH|PROJECT_ROOT|DISPLAY_NAME|DIR|TRACKER_MODE|STATE_DIR)|LORE_(STATE_DIR|BIN))=' "$CLAUDE_ENV_FILE" > "$TMP" 2>/dev/null || true
fi
{
  printf 'export SQUAD_VAULT_PATH=%s\n' "$(squote "$V_VAULT")"
  printf 'export SQUAD_PROJECT_ROOT=%s\n' "$(squote "$V_ROOT")"
  printf 'export SQUAD_DISPLAY_NAME=%s\n' "$(squote "$V_NAME")"
  printf 'export SQUAD_DIR=%s\n' "$(squote "$V_DIR")"
  printf 'export SQUAD_TRACKER_MODE=%s\n' "$(squote "$V_MODE")"
  printf 'export SQUAD_STATE_DIR=%s\n' "$(squote "$V_STATE")"
  printf 'export LORE_STATE_DIR=%s\n' "$(squote "$V_STATE")"
  [ -z "$LORE_BIN_PATH" ] || printf 'export LORE_BIN=%s\n' "$(squote "$LORE_BIN_PATH")"
} >> "$TMP"
cat "$TMP" > "$CLAUDE_ENV_FILE" 2>/dev/null
rm -f "$TMP"
exit 0
