#!/usr/bin/env bash
# Tests for check 26 of scripts/squad-lint.sh: the legacy upper-case vault index literal (#657).
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-lint-index TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
LIT="INDEX"".md"

c26() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 26\./,/== 27\./p' | sed '$d'; }

mkdir -p "$TMP/a/lore/hooks"; printf '# index.md\n' > "$TMP/a/lore/hooks/x.sh"
c26 "$TMP/a" | grep -q '\[FAIL\]' && bad "clean tree passes" || ok "clean tree passes"

mkdir -p "$TMP/b/lore/hooks" "$TMP/b/lore/scripts"
printf '# reads %s\n' "$LIT" > "$TMP/b/lore/hooks/new-hook.sh"
printf '# %s\n' "$LIT" > "$TMP/b/lore/hooks/lore-common.sh"
printf '# %s\n' "$LIT" > "$TMP/b/CHANGELOG.md"
printf '# %s\n' "$LIT" > "$TMP/b/lore/scripts/test-x.sh"
out="$(c26 "$TMP/b")"
printf '%s' "$out" | grep -q '\[FAIL\].*lore/hooks/new-hook.sh' && ok "a new hook holding the literal fails and is named" || bad "not caught: $out"
printf '%s' "$out" | grep -q '\(lore/hooks/lore-common.sh\|CHANGELOG.md\|lore/scripts/test-x.sh\): holds' && bad "allowlisted file flagged: $out" || ok "allowlisted files pass"

out="$(bash "$REPO_ROOT/scripts/squad-lint.sh" 2>&1 | sed -n '/== 26\./,/== 27\./p' | sed '$d')"
printf '%s' "$out" | grep -q '\[FAIL\]' && bad "the repo passes check 26: $out" || ok "the repo passes check 26"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
