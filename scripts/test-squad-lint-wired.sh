#!/usr/bin/env bash
# Tests for check 24 of scripts/squad-lint.sh: every scripts/test-*.sh is run
# by a workflow step or listed in scripts/lint-allowlist-unwired-tests.txt (#647).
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

fixture "$TMP/e"
printf 'on:\n  pull_request:\n    paths:\n      - "scripts/test-x.sh"\n# runs scripts/test-x.sh someday\n' >> "$TMP/e/.github/workflows/ci.yml"
c24 "$TMP/e" | grep -q '\[FAIL\]' && ok "script only in paths: or a comment fails check 24" || bad "script only in paths: or a comment fails check 24"

fixture "$TMP/f"
printf '      - run: bash scripts/test-xsh.sh\n' >> "$TMP/f/.github/workflows/ci.yml"
c24 "$TMP/f" | grep -q '\[FAIL\]' && ok "regex dot is not a wildcard in the workflow match" || bad "regex dot is not a wildcard in the workflow match"

fixture "$TMP/g"
printf 'test-xsh needs a real network\n' > "$TMP/g/scripts/lint-allowlist-unwired-tests.txt"
c24 "$TMP/g" | grep -q '\[FAIL\]' && ok "regex dot is not a wildcard in the allowlist match" || bad "regex dot is not a wildcard in the allowlist match"

fixture "$TMP/c"
printf 'test-x.sh needs a real network\n' > "$TMP/c/scripts/lint-allowlist-unwired-tests.txt"
c24 "$TMP/c" | grep -q '\[FAIL\]' && bad "allowlisted script passes check 24" || ok "allowlisted script passes check 24"

fixture "$TMP/d"
printf 'test-x.sh\n' > "$TMP/d/scripts/lint-allowlist-unwired-tests.txt"
c24 "$TMP/d" | grep -q '\[FAIL\]' && ok "allowlist entry without a reason still fails" || bad "allowlist entry without a reason still fails"

fixture "$TMP/h"
printf '1 scripts/test-x.sh\n' > "$TMP/h/scripts/ci-shards.txt"
c24 "$TMP/h" | grep -q '\[FAIL\]' && bad "script on one shard passes check 24" || ok "script on one shard passes check 24"

fixture "$TMP/i"
printf '1 scripts/test-x.sh\n2 scripts/test-x.sh\n' > "$TMP/i/scripts/ci-shards.txt"
c24 "$TMP/i" | grep -q 'listed 2 times' && ok "script on two shards fails check 24" || bad "script on two shards fails check 24"

fixture "$TMP/j"
printf '# no shards\n1 scripts/test-gone.sh\n' > "$TMP/j/scripts/ci-shards.txt"
c24 "$TMP/j" | grep -q 'test-x.sh' && ok "script on no shard fails check 24" || bad "script on no shard fails check 24"
c24 "$TMP/j" | grep -q 'does not exist' && ok "shard entry for a missing file fails check 24" || bad "shard entry for a missing file fails check 24"

fixture "$TMP/k"
printf '1 scripts/test-x.sh\n' > "$TMP/k/scripts/ci-shards.txt"
printf '      - run: bash scripts/test-x.sh\n' >> "$TMP/k/.github/workflows/ci.yml"
c24 "$TMP/k" | grep -q 'must run once' && ok "script on a shard and in a workflow step fails check 24" || bad "script on a shard and in a workflow step fails check 24"

# lore/scripts/ tests follow the same rules (#783).
fixture "$TMP/l"; mkdir -p "$TMP/l/lore/scripts"; printf 'exit 0\n' > "$TMP/l/lore/scripts/test-y.sh"
printf '1 scripts/test-x.sh\n' > "$TMP/l/scripts/ci-shards.txt"
c24 "$TMP/l" | grep -q 'FAIL.*lore/scripts/test-y.sh' && ok "unlisted lore test fails check 24" || bad "unlisted lore test fails check 24"
printf '1 scripts/test-x.sh\n1 lore/scripts/test-y.sh\n2 lore/scripts/test-y.sh\n' > "$TMP/l/scripts/ci-shards.txt"
c24 "$TMP/l" | grep -q 'lore/scripts/test-y.sh: listed 2 times' && ok "lore test on two shards fails check 24" || bad "lore test on two shards fails check 24"
printf '1 scripts/test-x.sh\n1 lore/scripts/test-y.sh\n' > "$TMP/l/scripts/ci-shards.txt"
c24 "$TMP/l" | grep -q '\[FAIL\]' && bad "listed lore test passes check 24" || ok "listed lore test passes check 24"

c24 "$REPO_ROOT" | grep -q '\[FAIL\]' && bad "this repo passes check 24" || ok "this repo passes check 24"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
