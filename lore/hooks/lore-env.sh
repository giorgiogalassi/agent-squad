#!/usr/bin/env bash
# Lore SessionStart: install and own the dispatcher shim (#597), and export LORE_BIN.
#
# The shim lives at the fixed path ${XDG_DATA_HOME:-$HOME/.local/share}/lore/bin/lore, a few
# lines that `exec` this plugin's hooks/lore, so other plugins' hooks and headless runs reach
# Lore without the session env. It carries:
#   LORE_OWNER=lore         agent-squad's old installer (1.26.x) leaves such a shim untouched
#   LORE_VERSION=99.0.0     sentinel above every agent-squad version (an old installer that
#                           ignores the owner line still never replaces it)
#   LORE_REAL_VERSION=<v>   this plugin's version: the comparison key between Lore-owned shims
# Replacement rule: a shim without LORE_OWNER=lore is replaced whatever its version; between
# Lore-owned shims the higher LORE_REAL_VERSION wins (equal refreshes; missing counts as 0).
# Written to a temp file in the same directory, then mv -f (atomic). Nothing is added to PATH.
# Never blocks: always exit 0; every failure is silent. Bash 3.2 compatible.

LORE_SENTINEL_VERSION=99.0.0

# Once per firing (#598): a second registered copy with the same stdin does nothing.
ENV_INPUT=""
if [ ! -t 0 ]; then IFS= read -r -t 2 -d '' ENV_INPUT || true; fi
if [ -n "$ENV_INPUT" ] && [ -f "$(dirname "${BASH_SOURCE[0]:-$0}")/lore-common.sh" ]; then
  . "$(dirname "${BASH_SOURCE[0]:-$0}")/lore-common.sh" >/dev/null 2>&1
  lore_guard env "$ENV_INPUT" || exit 0
fi

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

# ver_ge <a> <b>: 0 when dotted numeric version a >= b (missing parts are 0).
ver_ge() {
  local a="$1" b="$2" x y
  while [ -n "$a" ] || [ -n "$b" ]; do
    x="${a%%.*}"; y="${b%%.*}"
    case "$a" in *.*) a="${a#*.}" ;; *) a="" ;; esac
    case "$b" in *.*) b="${b#*.}" ;; *) b="" ;; esac
    x="${x%%[!0-9]*}"; y="${y%%[!0-9]*}"
    [ "${x:-0}" -gt "${y:-0}" ] && return 0
    [ "${x:-0}" -lt "${y:-0}" ] && return 1
  done
  return 0
}

squote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

LORE_BIN_PATH=""
if [ -n "${XDG_DATA_HOME:-}" ]; then LORE_BIN_PATH="$XDG_DATA_HOME/lore/bin/lore"
elif [ -n "${HOME:-}" ]; then LORE_BIN_PATH="$HOME/.local/share/lore/bin/lore"; fi

install_shim() {
  local plugin_dir pj v cur shim_dir tmp
  [ -n "$LORE_BIN_PATH" ] || return 0
  plugin_dir="$(cd "$HOOK_DIR/.." 2>/dev/null && pwd)" || return 0
  [ -f "$plugin_dir/hooks/lore" ] || return 0
  pj="$plugin_dir/.claude-plugin/plugin.json"
  [ -f "$pj" ] || pj="$plugin_dir/plugin.json"
  v="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$pj" 2>/dev/null | head -n 1)"
  case "$v" in ''|*[!0-9.]*) return 0 ;; esac
  if [ -f "$LORE_BIN_PATH" ] && grep -q '^LORE_OWNER=lore$' "$LORE_BIN_PATH" 2>/dev/null; then
    cur="$(sed -n "s/^LORE_REAL_VERSION=['\"]\{0,1\}\([0-9][0-9.]*\).*/\1/p" "$LORE_BIN_PATH" 2>/dev/null | head -n 1)"
    [ -n "$cur" ] || cur=0
    ver_ge "$v" "$cur" || return 0
  fi
  shim_dir="$(dirname "$LORE_BIN_PATH")"
  mkdir -p "$shim_dir" 2>/dev/null || return 0
  tmp="$(mktemp "$shim_dir/.lore.XXXXXX" 2>/dev/null)" || return 0
  {
    printf '#!/bin/sh\n'
    printf '# Installed and owned by the lore plugin (SessionStart). Do not edit.\n'
    printf 'LORE_OWNER=lore\n'
    printf "LORE_VERSION='%s'\n" "$LORE_SENTINEL_VERSION"
    printf "LORE_REAL_VERSION='%s'\n" "$v"
    printf 'LORE_PLUGIN_DIR=%s\n' "$(squote "$plugin_dir")"
    printf 'if [ ! -x "$LORE_PLUGIN_DIR/hooks/lore" ]; then\n'
    printf '  [ "${1:-}" = event ] && exit 0\n'
    printf '  echo "lore: plugin not found at $LORE_PLUGIN_DIR" >&2; exit 20\n'
    printf 'fi\n'
    printf 'exec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n'
  } > "$tmp" 2>/dev/null && chmod 755 "$tmp" 2>/dev/null && mv -f "$tmp" "$LORE_BIN_PATH" 2>/dev/null
  rm -f "$tmp" 2>/dev/null
  return 0
}

install_shim

# Export LORE_BIN (idempotent: earlier line removed first; same line squad-env.sh writes).
if [ -n "${CLAUDE_ENV_FILE:-}" ] && [ -n "$LORE_BIN_PATH" ]; then
  TMP="$(mktemp "${TMPDIR:-/tmp}/lore-env.XXXXXX" 2>/dev/null)" || exit 0
  if [ -f "$CLAUDE_ENV_FILE" ]; then
    grep -Ev '^export LORE_BIN=' "$CLAUDE_ENV_FILE" > "$TMP" 2>/dev/null || true
  fi
  printf 'export LORE_BIN=%s\n' "$(squote "$LORE_BIN_PATH")" >> "$TMP"
  cat "$TMP" > "$CLAUDE_ENV_FILE" 2>/dev/null
  rm -f "$TMP"
fi
exit 0
