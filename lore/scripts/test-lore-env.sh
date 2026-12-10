#!/usr/bin/env bash
# Tests lore/hooks/lore-env.sh (#597): Lore installs and owns the dispatcher shim.
# Temp HOME and XDG_DATA_HOME only. Plain bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-env
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

export HOME="$TMPROOT/home"; mkdir -p "$HOME"
export XDG_DATA_HOME="$TMPROOT/xdg"
SHIM="$XDG_DATA_HOME/lore/bin/lore"

# plugin_at <version>: a fixture plugin dir with that version, running the real hook.
plugin_at() {
  local d="$TMPROOT/plugin-$1"
  mkdir -p "$d/hooks" "$d/.claude-plugin"
  cp "$REPO_ROOT/lore/hooks/lore-env.sh" "$d/hooks/"
  printf '#!/bin/sh\necho "VERSION=%s"\n' "$1" > "$d/hooks/lore"; chmod 755 "$d/hooks/lore"
  printf '{"name":"lore","version":"%s"}\n' "$1" > "$d/.claude-plugin/plugin.json"
}
run_env() { bash "$TMPROOT/plugin-$1/hooks/lore-env.sh" </dev/null >/dev/null 2>&1; }
real_version() { sed -n "s/^LORE_REAL_VERSION='\(.*\)'/\1/p" "$SHIM"; }
for v in 1.1.0 1.2.0 1.3.0; do plugin_at "$v"; done

# 1. Fresh install: owner, sentinel, real version; executable; runs the plugin.
run_env 1.2.0
grep -q '^LORE_OWNER=lore$' "$SHIM" && ok "shim: LORE_OWNER=lore" || bad "shim: no owner line"
grep -q "^LORE_VERSION='99.0.0'$" "$SHIM" && ok "shim: LORE_VERSION=99.0.0" || bad "shim: sentinel"
[ "$(real_version)" = 1.2.0 ] && ok "shim: LORE_REAL_VERSION=1.2.0" || bad "shim: real version '$(real_version)'"
[ "$("$SHIM" 2>&1)" = "VERSION=1.2.0" ] && ok "shim: execs the plugin's hooks/lore" || bad "shim: exec '$("$SHIM" 2>&1)'"
ls "$XDG_DATA_HOME/lore/bin" | grep -qv '^lore$' && bad "temp file left behind" || ok "no temp file left behind"

# 2. Between Lore-owned shims the higher LORE_REAL_VERSION wins.
before="$(cat "$SHIM")"; run_env 1.1.0
[ "$(cat "$SHIM")" = "$before" ] && ok "older lore (1.1.0) leaves the 1.2.0 shim unchanged" || bad "older lore replaced the shim"
run_env 1.3.0
[ "$(real_version)" = 1.3.0 ] && ok "newer lore (1.3.0) replaces the shim" || bad "newer lore: '$(real_version)'"
printf '#!/bin/sh\nLORE_OWNER=lore\nLORE_REAL_VERSION=1.10.0\nexit 0\n' > "$SHIM"; before="$(cat "$SHIM")"; run_env 1.3.0
[ "$(cat "$SHIM")" = "$before" ] && ok "numeric compare: 1.10.0 beats 1.3.0" || bad "lexical compare"

# 3. A Lore-owned shim without LORE_REAL_VERSION counts as 0: replaced.
printf '#!/bin/sh\nLORE_OWNER=lore\nexit 0\n' > "$SHIM"; run_env 1.1.0
[ "$(real_version)" = 1.1.0 ] && ok "owned shim without real version is replaced" || bad "owned shim without real version kept"

# 4. A shim from agent-squad 1.26.1 (no owner), any version, is replaced on the first session.
for old in "'1.26.1'" "'99.9.9'"; do
  printf '#!/bin/sh\nLORE_PLUGIN_DIR=/nonexistent\nLORE_VERSION=%s\nexit 0\n' "$old" > "$SHIM"; run_env 1.1.0
  grep -q '^LORE_OWNER=lore$' "$SHIM" && [ "$(real_version)" = 1.1.0 ] && ok "foreign shim $old replaced by a Lore-owned shim" || bad "foreign shim $old kept"
done

# 5. The 1.26.1 install_lore_shim body (fixture) leaves a Lore-owned shim byte-identical.
run_env 1.2.0; before="$(cat "$SHIM")"
OLD="$TMPROOT/old-installer.sh"
cat > "$OLD" <<'OLDEOF'
LORE_BIN_PATH="$1"; v=1.26.1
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
if [ -f "$LORE_BIN_PATH" ]; then
  cur="$(sed -n "s/^LORE_VERSION=['\"]\{0,1\}\([0-9][0-9.]*\).*/\1/p" "$LORE_BIN_PATH" 2>/dev/null | head -n 1)"
  if [ -n "$cur" ] && ! ver_ge "$v" "$cur"; then exit 0; fi
fi
printf '#!/bin/sh\nLORE_VERSION=%s\n' "$v" > "$LORE_BIN_PATH"
OLDEOF
bash "$OLD" "$SHIM"
[ "$(cat "$SHIM")" = "$before" ] && ok "1.26.1 installer body leaves the Lore-owned shim byte-identical (no flip-flop)" || bad "1.26.1 installer rewrote the shim"

# 6. Missing plugin dir: event exits 0 silently, other verbs exit 20 with a stderr line.
mv "$TMPROOT/plugin-1.2.0/hooks/lore" "$TMPROOT/plugin-1.2.0/hooks/lore.off"
out="$("$SHIM" event x 2>&1; echo "rc=$?")"; [ "$out" = "rc=0" ] && ok "plugin gone: event exits 0 silently" || bad "event '$out'"
out="$("$SHIM" commit 2>&1; echo "rc=$?")"
case "$out" in "lore: plugin not found at "*"rc=20") ok "plugin gone: other verb exits 20" ;; *) bad "commit '$out'" ;; esac
mv "$TMPROOT/plugin-1.2.0/hooks/lore.off" "$TMPROOT/plugin-1.2.0/hooks/lore"

# 7. CLAUDE_ENV_FILE: LORE_BIN exported once, no PATH line, other lines kept; idempotent.
E="$TMPROOT/envfile"; printf "export KEEP='me'\n" > "$E"
for _ in 1 2; do CLAUDE_ENV_FILE="$E" bash "$TMPROOT/plugin-1.2.0/hooks/lore-env.sh" </dev/null >/dev/null 2>&1; done
[ "$(grep -c '^export LORE_BIN=' "$E")" = 1 ] && ok "env: exactly one LORE_BIN line" || bad "env: LORE_BIN lines"
[ "$(env -i bash -c ". '$E'; printf %s \"\$LORE_BIN\"")" = "$SHIM" ] && ok "env: LORE_BIN is the shim path" || bad "env: LORE_BIN value"
grep -q "^export KEEP='me'$" "$E" && ok "env: other lines kept" || bad "env: KEEP lost"
grep -q '^export PATH=' "$E" && bad "env: PATH line written" || ok "env: no PATH line"

# 8. No HOME and no XDG_DATA_HOME: nothing written, exit 0.
rm -rf "$XDG_DATA_HOME"; N="$TMPROOT/envnone"; : > "$N"
env -u HOME -u XDG_DATA_HOME CLAUDE_ENV_FILE="$N" bash "$TMPROOT/plugin-1.2.0/hooks/lore-env.sh" </dev/null >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ ! -s "$N" ] && ok "no HOME/XDG: exit 0, nothing written" || bad "no HOME/XDG: rc=$rc"

# 9. XDG_DATA_HOME unset: shim under HOME/.local/share.
env -u XDG_DATA_HOME bash "$TMPROOT/plugin-1.2.0/hooks/lore-env.sh" </dev/null >/dev/null 2>&1
[ -x "$HOME/.local/share/lore/bin/lore" ] && ok "XDG unset: shim under HOME/.local/share" || bad "XDG unset: no shim"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
