#!/usr/bin/env bash
# Tests that repo mode is gone (#590): a repo with .squad/config.json {memory:repo} and no
# vault mapping is not special; path-resolve.sh exits 10 with `run /lore start`.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-repo-mode TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
PR="$REPO_ROOT/lore/hooks/path-resolve.sh"

P="$TMP/repoproj"; mkdir -p "$P/.squad"; git -C "$P" init -q -b main
echo '{"schema_version":0,"memory":"repo","project":"rp"}' > "$P/.squad/config.json"
mkdir -p "$TMP/vault"; echo '{"vault_main":"direct","projects":{}}' > "$TMP/vault/lore-config.json"
export SECOND_BRAIN_PATH="$TMP/vault"
OUT="$(cd "$P" && bash "$PR" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
[ "$RC" = 10 ] && ok "memory:repo config, no vault mapping: exit 10" || bad "exit 10 (got $RC)"
case "$ERR" in *"run /lore start"*) ok "hint says run /lore start" ;; *) bad "hint ($ERR)" ;; esac
case "$OUT" in *SQUAD_DIR=*) bad "no SQUAD_DIR on stdout" ;; *) ok "no SQUAD_DIR on stdout" ;; esac

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
