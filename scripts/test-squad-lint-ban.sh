#!/usr/bin/env bash
# Tests for check 25 of scripts/squad-lint.sh: lore/hooks names no squad concept (#740).
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-lint-ban TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

c25() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 25\./,/== summary/p'; }

mkdir -p "$TMP/a/lore/hooks"; printf '# generic\n' > "$TMP/a/lore/hooks/lore-checkpoint.sh"
c25 "$TMP/a" | grep -q '\[FAIL\]' && bad "clean hooks pass" || ok "clean hooks pass"

for w in ralph-run Cody FORGE chisel Archy squad-incidents squad-session; do
  rm -rf "$TMP/b"; mkdir -p "$TMP/b/lore/hooks"
  printf '# %s\n' "$w" > "$TMP/b/lore/hooks/lore-checkpoint.sh"
  out="$(c25 "$TMP/b")"
  printf '%s' "$out" | grep -q '\[FAIL\].*lore-checkpoint.sh' && ok "$w fails and names the file" || bad "$w not caught: $out"
done

out="$(bash "$REPO_ROOT/scripts/squad-lint.sh" 2>&1 | sed -n '/== 25\./,/== summary/p')"
printf '%s' "$out" | grep -q '\[FAIL\]' && bad "the repo passes check 25: $out" || ok "the repo passes check 25"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
