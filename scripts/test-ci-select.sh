#!/usr/bin/env bash
# Tests scripts/ci-select.sh: changed files -> test groups (#893). Plain bash 3.2.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
is() {  # is <label> <LORE> <SQUAD> <file>...
  local l="$1" want="LORE=$2 SQUAD=$3" got; shift 3
  got="$(printf '%s\n' "$@" | bash "$REPO_ROOT/scripts/ci-select.sh" | tr '\n' ' ')"
  [ "$got" = "$want " ] && ok "$l" || bad "$l: got '$got', want '$want'"
}
is "claude/ only: squad tests"             false all        claude/hooks/worktree.sh claude/skills/ralph/SKILL.md
is "lore/ only: Lore and its users"        true  lore-users lore/hooks/lore lore/scripts/test-lore-orient.sh
is "both plugins: everything"              true  all        lore/hooks/lore claude/agents/cody.md
is "both plugins, other order"             true  all        claude/agents/cody.md lore/hooks/lore
is "a squad test script: squad tests"      false all        scripts/test-squad-labels.sh
is "label table: squad tests read it"      false all        LABEL_STATE_MACHINE.md
is "docs only: no tests"                   false none       README.md docs/x/y.html CHANGELOG.md
is "docs with lore/"                       true  lore-users README.md lore/README.md
is "shared test library: everything"       true  all        scripts/lib/test-tmp.sh
is "fixtures: everything"                  true  all        scripts/fixtures/make-fixture.sh
is "shard list: everything"                true  all        scripts/ci-shards.txt
is "workflow: everything"                  true  all        .github/workflows/hook-tests.yml
is "the lint: everything"                  true  all        scripts/squad-lint.sh
is "unknown path: everything"              true  all        new-folder/file.txt
is "unknown path next to docs: everything" true  all        README.md examples/lore-client/README.md
is "empty list: everything"                true  all        ""
got="$(printf 'lore/hooks/lore' | bash "$REPO_ROOT/scripts/ci-select.sh" | tr '\n' ' ')"
[ "$got" = "LORE=true SQUAD=lore-users " ] && ok "last line without a newline is read" || bad "no final newline: $got"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
