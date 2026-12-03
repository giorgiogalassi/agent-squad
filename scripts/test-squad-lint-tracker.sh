#!/usr/bin/env bash
# Tests for check 18 (tracker access only through core/hooks verbs) of scripts/squad-lint.sh.
# Copies the repo's claude/ tree and lint inputs into a fixture and mutates it.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-lint-tracker TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }

fixture() {  # fixture <dir>
  mkdir -p "$1/scripts"
  cp -R "$REPO_ROOT/claude" "$1/claude"
  cp "$REPO_ROOT/scripts/lint-allowlist-1b.txt" "$REPO_ROOT/scripts/test-squad-labels.sh" "$REPO_ROOT/scripts/test-squad-readiness.sh" "$1/scripts/"
  cp -R "$REPO_ROOT/scripts/lib" "$1/scripts/lib"
  cp "$REPO_ROOT"/*.md "$1/" 2>/dev/null
  return 0
}
run() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1; }
c18() { sed -n '/== 18\./,/== summary/p'; }
SK=claude/modules/readiness/skills/ready/SKILL.md
AG=claude/modules/readiness/agents/reader.md

fixture "$TMP/a"
run "$TMP/a" | c18 | grep -q '\[FAIL\]' && bad "pristine tree passes check 18" || ok "pristine tree passes check 18"
run "$TMP/a" | c18 | grep -q '\[ok\]' && ok "check 18 ran" || bad "check 18 ran"

# a seeded direct gh call (even a read form) in the skill fails
fixture "$TMP/b"
printf '\nRun gh issue view 12 to read it.\n' >> "$TMP/b/$SK"
out="$(run "$TMP/b" | c18)"
printf '%s\n' "$out" | grep -q 'SKILL.md:.*names a tracker CLI' && ok "seeded gh call in the skill is reported" || bad "seeded gh call in the skill is reported"
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/b" >/dev/null 2>&1 && bad "seeded gh call exits non-zero" || ok "seeded gh call exits non-zero"

# curl in an agent, an MCP tool name, and a Jira CLI at a command position fail
fixture "$TMP/c"; printf '\ncurl -s https://example.test/rest/api\n' >> "$TMP/c/$AG"
run "$TMP/c" | c18 | grep -q 'reader.md:.*names a tracker CLI' && ok "curl in an agent is reported" || bad "curl in an agent is reported"
fixture "$TMP/d"; printf '\nUse mcp__atlassian__getIssue for it.\n' >> "$TMP/d/$SK"
run "$TMP/d" | c18 | grep -q 'SKILL.md:.*names a tracker CLI' && ok "an mcp__ tool is reported" || bad "an mcp__ tool is reported"
fixture "$TMP/e"; printf '\n```\njira issue view PROJ-1\n```\n' >> "$TMP/e/$SK"
run "$TMP/e" | c18 | grep -q 'SKILL.md:.*names a tracker CLI' && ok "a Jira CLI call is reported" || bad "a Jira CLI call is reported"

# prose that names the tracker is fine; the escape silences a line
fixture "$TMP/f"; printf '\nPass --tracker jira --site <url> to init.\n' >> "$TMP/f/$SK"
run "$TMP/f" | c18 | grep -q '\[FAIL\]' && bad "prose '--tracker jira --site' passes" || ok "prose '--tracker jira --site' passes"
fixture "$TMP/g"; printf '\nRun gh issue view 12. <!-- lint:tracker-ok -->\n' >> "$TMP/g/$SK"
run "$TMP/g" | c18 | grep -q '\[FAIL\]' && bad "lint:tracker-ok silences a line" || ok "lint:tracker-ok silences a line"

# files outside module skills and agents are not scanned
fixture "$TMP/h"; printf '\ngh issue view 1\n' >> "$TMP/h/claude/modules/readiness/hooks/squad-readiness.sh"
run "$TMP/h" | c18 | grep -q '\[FAIL\]' && bad "module hooks are not scanned by check 18" || ok "module hooks are not scanned by check 18"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
