#!/usr/bin/env bash
# Tests for check 24 of scripts/squad-lint.sh: every scripts/test-*.sh is named
# in a workflow or listed in scripts/lint-allowlist-unwired-tests.txt (#647).
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-lint-wired TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

# A tiny repo: one workflow, one test script. Other checks may complain about
# such a tree; only the check 24 section is read.
fixture() {  # fixture <dir>
  mkdir -p "$1/scripts" "$1/.github/workflows"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$1/scripts/test-x.sh"
  printf 'name: t\njobs: {}\n' > "$1/.github/workflows/ci.yml"
}
c24() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 24\./,/== summary/p'; }

fixture "$TMP/a"
c24 "$TMP/a" | grep -q 'test-x.sh' && ok "unwired script is reported" || bad "unwired script is reported"
c24 "$TMP/a" | grep -q '\[FAIL\]' && ok "unwired script fails check 24" || bad "unwired script fails check 24"

fixture "$TMP/b"
printf '      - run: bash scripts/test-x.sh\n' >> "$TMP/b/.github/workflows/ci.yml"
c24 "$TMP/b" | grep -q '\[FAIL\]' && bad "wired script passes check 24" || ok "wired script passes check 24"

fixture "$TMP/c"
printf 'test-x.sh needs a real network\n' > "$TMP/c/scripts/lint-allowlist-unwired-tests.txt"
c24 "$TMP/c" | grep -q '\[FAIL\]' && bad "allowlisted script passes check 24" || ok "allowlisted script passes check 24"

fixture "$TMP/d"
printf 'test-x.sh\n' > "$TMP/d/scripts/lint-allowlist-unwired-tests.txt"
c24 "$TMP/d" | grep -q '\[FAIL\]' && ok "allowlist entry without a reason still fails" || bad "allowlist entry without a reason still fails"

c24 "$REPO_ROOT" | grep -q '\[FAIL\]' && bad "this repo passes check 24" || ok "this repo passes check 24"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
