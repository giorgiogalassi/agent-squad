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

# Register agent-squad's event sources as first-party with Lore (drop-in file, one per plugin).
_fp="${XDG_DATA_HOME:-${HOME:-/nonexistent}/.local/share}/lore/first-party.d"
mkdir -p "$_fp" 2>/dev/null && printf 'agent-squad cody ralph reven archy atlas chisel forge retro seed\n' > "$_fp/agent-squad" 2>/dev/null
# Vault root files the squad owns, so Lore's stray-root-file check does not flag them.
_rf="${XDG_DATA_HOME:-${HOME:-/nonexistent}/.local/share}/lore/root-files.d"
mkdir -p "$_rf" 2>/dev/null && printf 'squad-incidents.tsv\n' > "$_rf/agent-squad" 2>/dev/null

# Orientation block: every line starts with `agent-squad:`, so it does not depend on the
# order of the lore hook output (the two SessionStart hooks run in parallel). Not on resume.
HOOKS_DIR="$(cd "$HOOK_DIR/../../hooks" 2>/dev/null && pwd)" # claude/hooks beside core/
case "$HOOK_INPUT" in *'"source"'*'"resume"'*) exit 0 ;; esac
say() { printf 'agent-squad: %s\n' "$1"; }

# Recurring incidents (one awk pass inside the store script); silent when script or store is missing.
if [ -f "$HOOKS_DIR/squad-incidents.sh" ]; then
  _rec="$(bash "$HOOKS_DIR/squad-incidents.sh" summary 2>/dev/null | sed -n 's/^RECURRING=//p')"
  case "$_rec" in ''|*[!0-9]*|0) ;; *) say "$_rec recurring incidents: run $HOOKS_DIR/squad-incidents.sh summary" ;; esac
fi

# Architecture drift (#404): architecture.md older than N days with more than M structural commits.
if [ -n "$V_DIR" ] && [ -f "$HOOK_DIR/squad-arch-drift.sh" ]; then
  _drift="$(bash "$HOOK_DIR/squad-arch-drift.sh" "$V_DIR/architecture.md" "$V_ROOT" "$V_STATE/chisel-config.json" 2>/dev/null)"
  case "$_drift" in
    [0-9]*,[0-9]*) say "architecture.md is ${_drift%%,*} days old with ${_drift##*,} structural commits since; re-run /seed" ;;
  esac
fi

# Stale run-state rows: a batch branch renamed or squashed leaves a row naming a branch that
# exists nowhere. At most 5 rows; skipped rows are ignored; resolved rows only with a likely new
# branch (name starts with the issue key, else same tree as the Reviewed commit).
if [ -n "$V_STATE" ] && [ -f "$V_STATE/ralph-run.md" ] && git -C "$V_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  _stale=""; _sn=0
  _refs="$(git -C "$V_ROOT" for-each-ref --format='%(refname:short) %(tree)' refs/heads refs/remotes/origin 2>/dev/null)"
  while IFS='|' read -r _iss _br _rev _st; do
    [ "$_sn" -ge 5 ] && break
    [ "$_st" = skipped ] && continue
    [ -n "$_br" ] && [ "$_br" != "-" ] || continue
    git -C "$V_ROOT" rev-parse --verify -q "refs/heads/$_br" >/dev/null 2>&1 && continue
    git -C "$V_ROOT" rev-parse --verify -q "refs/remotes/origin/$_br" >/dev/null 2>&1 && continue
    _key="${_iss#\#}"; _cand=""; _why=""
    while read -r _r _t; do
      _r="${_r#origin/}"; [ "$_r" = "$_br" ] && continue
      case "$_r" in "$_key"|"$_key"-*|"$_key"_*|"$_key"/*) _cand="$_r"; _why="name starts with $_key"; break ;; esac
    done <<< "$_refs"
    if [ -z "$_cand" ] && [ -n "$_rev" ] && [ "$_rev" != "-" ]; then
      _tree="$(git -C "$V_ROOT" rev-parse --verify -q "$_rev^{tree}" 2>/dev/null)"
      if [ -n "$_tree" ]; then
        while read -r _r _t; do
          [ "$_t" = "$_tree" ] && { _cand="${_r#origin/}"; _why="same tree as reviewed $_rev"; break; }
        done <<< "$_refs"
      fi
    fi
    [ -z "$_cand" ] && case "$_st" in pending|running|escalated|needs-review) ;; *) continue ;; esac
    if [ -n "$_cand" ]; then
      say "ralph-run.md row $_iss names branch $_br, which exists neither locally nor on origin; likely renamed to $_cand ($_why). Record it: squad-run.sh run-rename --issue $_iss --branch $_cand"
    else
      say "ralph-run.md row $_iss names branch $_br, which exists neither locally nor on origin; no likely new branch found. Record it: squad-run.sh run-rename --issue $_iss --branch <new>"
    fi
    _sn=$((_sn + 1))
  done < <(awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^\|/ { if (!idx) { for (i = 2; i < NF; i++) { h = trim($i); if (h == "Branch") b = i; if (h == "Reviewed") r = i; if (h == "State") t = i; if (h == "Issue") idx = i }
             next }
             if ($0 ~ /^\|[-| ]+\|[ \t]*$/) next
             print trim($2) "|" trim($b) "|" trim($r) "|" trim($t) }' "$V_STATE/ralph-run.md")
fi

# Per-session resources in a linked worktree: owner = worktree name (stable across resume and
# compaction), released by worktree.sh hook-remove, never at SessionEnd.
_wt="$(git rev-parse --show-toplevel 2>/dev/null)"
_cd="$(cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)"
_wgd="$(git rev-parse --absolute-git-dir 2>/dev/null)"
if [ -n "$_wt" ] && [ -n "$_wgd" ] && [ -n "$_cd" ] && [ "$(cd "$_wgd" && pwd -P)" != "$_cd" ] && [ -f "$HOOKS_DIR/squad-session.sh" ]; then
  _ss="$HOOKS_DIR/squad-session.sh"
  _wtn="$(bash "$_ss" owner --worktree "$_wt" 2>/dev/null | sed -n 's/^OWNER=//p')"
  [ -n "$_wtn" ] || _wtn="$(basename "$_wt")"
  _port="$(bash "$_ss" port --owner "$_wtn" --worktrees "$(dirname "$_wt")" 2>/dev/null | sed -n 's/^PORT=//p')"
  _prof="$(bash "$_ss" profile --owner "$_wtn" --scratch "$_wgd" 2>/dev/null | sed -n 's/^PROFILE_DIR=//p')"
  say "Session: $_wtn"
  if [ -n "$_port" ]; then
    say "Port: $_port (serve your dev server on it; also exported as SQUAD_PORT)"
    grep -qx "export SQUAD_PORT=$_port" "$CLAUDE_ENV_FILE" 2>/dev/null || printf 'export SQUAD_PORT=%s\n' "$_port" >> "$CLAUDE_ENV_FILE" 2>/dev/null
  else
    say "Port: none free in 3100..3149; pick a free port yourself and say which."
  fi
  if [ -n "$_prof" ]; then
    say "Browser profile dir: $_prof"
    say "Browser rule: use a headless Playwright context with that profile by default. Use the shared MCP browser only after \`bash $_ss browser-lock acquire --owner $_wtn\` succeeds (re-acquire before each browser pass, release when done); exit 10 means held, fall back to your own context, never wait."
  fi
  say "Remote test data: name every remote entity you create or mutate in your report and restore it afterwards; do not touch entities another session may be using."
fi
exit 0
