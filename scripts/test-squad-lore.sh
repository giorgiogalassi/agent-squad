#!/usr/bin/env bash
# Tests claude/core/hooks/squad-lore, the squad_lore function and the LORE_OWNER=lore guard
# of install_lore_shim (#592). Temp HOME and XDG_DATA_HOME only. Plain bash 3.2.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-lore
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
SL="$REPO_ROOT/claude/core/hooks/squad-lore"
export HOME="$TMPROOT/home"; mkdir -p "$HOME"
export XDG_DATA_HOME="$TMPROOT/xdg"
SHIM="$XDG_DATA_HOME/lore/bin/lore"
FIX='install or enable the lore plugin, then run /lore start'

# No shim at all.
out="$("$SL" root 2>&1; echo "rc=$?")"
case "$out" in *"$FIX"*"rc=20") ok "no shim: exit 20 and fix message" ;; *) bad "no shim: '$out'" ;; esac
[ "$(printf '%s\n' "$out" | grep -c .)" = 2 ] && ok "no shim: one stderr line" || bad "no shim: line count"

# Broken shim: LORE_PLUGIN_DIR does not exist (bare and quoted forms), event no-op kept.
mkdir -p "$(dirname "$SHIM")"
for form in '/nonexistent' "'/nonexistent'"; do
  { printf '#!/bin/sh\nLORE_PLUGIN_DIR=%s\nLORE_VERSION='"'1.0.0'"'\n' "$form"
    printf 'if [ ! -x "$LORE_PLUGIN_DIR/hooks/lore" ]; then\n  [ "${1:-}" = event ] && exit 0\n  echo "lore: plugin not found at $LORE_PLUGIN_DIR" >&2; exit 20\nfi\n'
    printf 'exec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n'; } > "$SHIM"; chmod 755 "$SHIM"
  out="$("$SL" progress log --source t --line x 2>&1; echo "rc=$?")"
  case "$out" in *"$FIX"*"rc=20") ok "broken shim ($form): progress log exits 20" ;; *) bad "broken shim ($form): '$out'" ;; esac
  out="$("$SL" event --project p --source s --kind log --line x 2>&1; echo "rc=$?")"
  case "$out" in *"$FIX"*"rc=20") ok "broken shim ($form): squad-lore event exits 20" ;; *) bad "broken shim ($form) event: '$out'" ;; esac
  out="$("$SHIM" event --project p --source s --kind log --line x 2>&1; echo "rc=$?")"
  [ "$out" = "rc=0" ] && ok "broken shim ($form): direct shim event exits 0" || bad "direct event: '$out'"
done

# Working shim: stdout and exit code pass through; other exits unchanged.
PD="$TMPROOT/plug"; mkdir -p "$PD/hooks"
printf '#!/bin/sh\nif [ "$1" = version ]; then echo VERSION=9.9; exit 0; fi\necho oops >&2; exit 10\n' > "$PD/hooks/lore"; chmod 755 "$PD/hooks/lore"
printf '#!/bin/sh\nLORE_PLUGIN_DIR='"'%s'"'\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$PD" > "$SHIM"; chmod 755 "$SHIM"
out="$("$SL" version 2>&1; echo "rc=$?")"
[ "$out" = "$(printf 'VERSION=9.9\nrc=0')" ] && ok "working shim: version passes through" || bad "version: '$out'"
out="$("$SL" decide 2>&1; echo "rc=$?")"
[ "$out" = "$(printf 'oops\nrc=10')" ] && ok "working shim: exit 10 and stderr pass through" || bad "exit 10: '$out'"

# Byte identity (#623): stdout, stderr and exit pass through unchanged, including no trailing
# newline, blank lines, a leading dash, binary-ish bytes and an exit code other than 0/10/20.
printf '#!/bin/sh\nprintf "A=1\\n\\n-n x\\ttab\\001\\nlast-no-newline"\nprintf "e1\\n\\ne2" >&2\nexit 7\n' > "$PD/hooks/lore"; chmod 755 "$PD/hooks/lore"
"$PD/hooks/lore" anyverb --flag >"$TMPROOT/w.out" 2>"$TMPROOT/w.err"; w_rc=$?
"$SL" anyverb --flag >"$TMPROOT/s.out" 2>"$TMPROOT/s.err"; s_rc=$?
cmp -s "$TMPROOT/w.out" "$TMPROOT/s.out" && ok "byte identity: stdout" || bad "byte identity: stdout differs"
cmp -s "$TMPROOT/w.err" "$TMPROOT/s.err" && ok "byte identity: stderr" || bad "byte identity: stderr differs"
[ "$w_rc" = 7 ] && [ "$s_rc" = 7 ] && ok "byte identity: exit 7 passes through" || bad "byte identity: exit $w_rc vs $s_rc"
printf '#!/bin/sh\nfor a in "$@"; do printf "[%%s]" "$a"; done\n' > "$PD/hooks/lore"; chmod 755 "$PD/hooks/lore"
out="$("$SL" "a b" "" "--x=\$HOME" "*" 2>&1)"
[ "$out" = '[a b][][--x=$HOME][*]' ] && ok "byte identity: arguments passed verbatim" || bad "arguments: '$out'"
printf '#!/bin/sh\nif [ "$1" = version ]; then echo VERSION=9.9; exit 0; fi\necho oops >&2; exit 10\n' > "$PD/hooks/lore"; chmod 755 "$PD/hooks/lore"

# squad_lore function.
out="$(. "$REPO_ROOT/claude/core/hooks/squad-common.sh"; squad_lore version; echo "rc=$?")"
[ "$out" = "$(printf 'VERSION=9.9\nrc=0')" ] && ok "squad_lore: calls the script" || bad "squad_lore: '$out'"

# XDG_DATA_HOME unset: shim under ~/.local/share.
mkdir -p "$HOME/.local/share/lore/bin"; cp "$SHIM" "$HOME/.local/share/lore/bin/lore"
out="$(env -u XDG_DATA_HOME "$SL" version 2>&1; echo "rc=$?")"
[ "$out" = "$(printf 'VERSION=9.9\nrc=0')" ] && ok "XDG unset: shim under HOME/.local/share" || bad "XDG unset: '$out'"
out="$(env -u XDG_DATA_HOME HOME="$TMPROOT/empty" "$SL" version 2>&1; echo "rc=$?")"
case "$out" in *"$FIX"*"rc=20") ok "XDG unset, empty HOME: exit 20" ;; *) bad "empty HOME: '$out'" ;; esac

# LORE_OWNER=lore: install_lore_shim leaves the shim byte-identical.
mkdir -p "$TMPROOT/core/hooks" "$TMPROOT/hooks" "$TMPROOT/.claude-plugin"
cp "$REPO_ROOT"/claude/core/hooks/squad-env.sh "$REPO_ROOT"/claude/core/hooks/squad-common.sh "$TMPROOT/core/hooks/"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; test_lore_stub "$TMPROOT/hooks"; cp "$REPO_ROOT/claude/.claude-plugin/plugin.json" "$TMPROOT/.claude-plugin/"
printf '#!/bin/sh\nLORE_OWNER=lore\nLORE_VERSION='"'1.0.0'"'\nexec true\n' > "$SHIM"; before="$(cat "$SHIM")"
printf '{"cwd":"%s"}' "$TMPROOT" | CLAUDE_ENV_FILE="$TMPROOT/envf" bash "$TMPROOT/core/hooks/squad-env.sh" >/dev/null 2>&1
[ "$(cat "$SHIM")" = "$before" ] && ok "LORE_OWNER=lore: shim unchanged" || bad "LORE_OWNER=lore: shim rewritten"
printf '#!/bin/sh\nLORE_VERSION='"'1.0.0'"'\nexec true\n' > "$SHIM"
printf '{"cwd":"%s"}' "$TMPROOT" | CLAUDE_ENV_FILE="$TMPROOT/envf" bash "$TMPROOT/core/hooks/squad-env.sh" >/dev/null 2>&1
grep -q '^LORE_PLUGIN_DIR=' "$SHIM" && ok "no LORE_OWNER: shim replaced as before" || bad "no LORE_OWNER: not replaced"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
