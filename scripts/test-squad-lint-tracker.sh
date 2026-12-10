#!/usr/bin/env bash
# Tests for checks 18 and 19 (tracker access only through core/hooks verbs; module agent web tools) of scripts/squad-lint.sh.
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
  cp -R "$REPO_ROOT/lore" "$1/lore"; mkdir -p "$1/.claude-plugin"; cp "$REPO_ROOT/.claude-plugin/marketplace.json" "$1/.claude-plugin/"
  cp "$REPO_ROOT/scripts/lint-allowlist-1b.txt" "$REPO_ROOT/scripts/test-squad-labels.sh" "$REPO_ROOT/scripts/test-squad-readiness.sh" "$1/scripts/"
  cp -R "$REPO_ROOT/scripts/lib" "$1/scripts/lib"
  cp "$REPO_ROOT"/*.md "$1/" 2>/dev/null
  return 0
}
run() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1; }
c18() { sed -n '/== 18\./,/== summary/p'; }
SK=claude/modules/readiness/skills/archy/SKILL.md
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

# path-qualified tracker CLIs are reported too
n=0
for L in '/usr/bin/gh issue view 1' '/opt/homebrew/bin/gh issue view 1' 'X=$(which gh)' './curl -s http://x.test' 'run ~/bin/wget http://x.test' \
  '"/usr/bin/gh" issue view 1' '"$HOME/bin/gh" issue view 1' '$HOME/bin/gh issue view 1' '${HOME}/bin/curl -s http://x.test' "'/usr/bin/gh' issue view 1"; do
  n=$((n+1)); fixture "$TMP/p$n"; printf '\n%s\n' "$L" >> "$TMP/p$n/$SK"
  run "$TMP/p$n" | c18 | grep -q 'SKILL.md:.*names a tracker CLI' && ok "path-qualified '$L' is reported" || bad "path-qualified '$L' is reported"
done
fixture "$TMP/q"; printf '\nSee claude/core/hooks/trackers/github/create-ticket.sh and docs/gh-notes.md.\n' >> "$TMP/q/$SK"
run "$TMP/q" | c18 | grep -q '\[FAIL\]' && bad "plain paths in prose pass" || ok "plain paths in prose pass"

# check 19: web tools in module agents need a lint:web-ok marker with a reason
c19() { sed -n '/== 19\./,/== summary/p'; }
run "$TMP/a" | c19 | grep -q '\[FAIL\]' && bad "pristine tree passes check 19" || ok "pristine tree passes check 19"
run "$TMP/a" | c19 | grep -q '\[ok\]' && ok "check 19 ran" || bad "check 19 ran"
fixture "$TMP/w1"; sed -i.bak 's/^tools: .*/tools: Read, WebFetch/' "$TMP/w1/$AG"
run "$TMP/w1" | c19 | grep -q 'reader.md:.*WebFetch' && ok "WebFetch without marker is reported" || bad "WebFetch without marker is reported"
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/w1" >/dev/null 2>&1 && bad "unmarked web tool exits non-zero" || ok "unmarked web tool exits non-zero"
fixture "$TMP/w2"; sed -i.bak 's/^tools: .*/tools: Read, WebSearch/' "$TMP/w2/$AG"
run "$TMP/w2" | c19 | grep -q 'reader.md:.*WebSearch' && ok "WebSearch without marker is reported" || bad "WebSearch without marker is reported"
fixture "$TMP/w3"; sed -i.bak 's/^tools: .*/tools: Read, WebFetch/' "$TMP/w3/$AG"; printf '\n<!-- lint:web-ok fetches the vendor docs -->\n' >> "$TMP/w3/$AG"
run "$TMP/w3" | c19 | grep -q '\[FAIL\]' && bad "marker with a reason passes" || ok "marker with a reason passes"
fixture "$TMP/w4"; sed -i.bak 's/^tools: .*/tools: Read, WebFetch/' "$TMP/w4/$AG"; printf '\n<!-- lint:web-ok -->\n' >> "$TMP/w4/$AG"
run "$TMP/w4" | c19 | grep -q 'reader.md:.*WebFetch' && ok "marker without a reason is reported" || bad "marker without a reason is reported"
fixture "$TMP/w4b"; sed -i.bak 's/^tools: .*/tools: Read, WebFetch/' "$TMP/w4b/$AG"; printf '\n<!-- lint:web-ok --->\n' >> "$TMP/w4b/$AG"
run "$TMP/w4b" | c19 | grep -q 'reader.md:.*WebFetch' && ok "marker whose reason has no letter or digit is reported" || bad "marker whose reason has no letter or digit is reported"
fixture "$TMP/w4c"; sed -i.bak 's/^tools: .*/tools: Read, WebFetch/' "$TMP/w4c/$AG"; printf '\n<!-- lint:web-ok - -->\n' >> "$TMP/w4c/$AG"
run "$TMP/w4c" | c19 | grep -q 'reader.md:.*WebFetch' && ok "marker with a punctuation-only reason is reported" || bad "marker with a punctuation-only reason is reported"
# list-form tools: frontmatter
LISTF='tools:\n  - Read\n  - WebFetch'
fixture "$TMP/l1"; sed -i.bak "s/^tools: .*/$LISTF/" "$TMP/l1/$AG"
run "$TMP/l1" | c19 | grep -q 'reader.md:.*WebFetch' && ok "list-form WebFetch without marker is reported" || bad "list-form WebFetch without marker is reported"
fixture "$TMP/l2"; sed -i.bak "s/^tools: .*/$LISTF/" "$TMP/l2/$AG"; printf '\n<!-- lint:web-ok fetches the vendor docs -->\n' >> "$TMP/l2/$AG"
run "$TMP/l2" | c19 | grep -q '\[FAIL\]' && bad "list-form WebFetch with a marker passes" || ok "list-form WebFetch with a marker passes"
fixture "$TMP/l3"; sed -i.bak 's/^tools: .*/tools:\n  - Read\n  - Grep/' "$TMP/l3/$AG"
run "$TMP/l3" | c19 | grep -q '\[FAIL\]' && bad "list-form without web tools passes" || ok "list-form without web tools passes"
fixture "$TMP/w5"; printf '\nThe agent never uses WebFetch.\n' >> "$TMP/w5/$AG"
run "$TMP/w5" | c19 | grep -q '\[FAIL\]' && bad "prose mention outside tools: passes" || ok "prose mention outside tools: passes"
grep -q 'lint:web-ok' "$REPO_ROOT/claude/modules/readiness/agents/challenge.md" && ok "challenge carries the web-ok marker" || bad "challenge carries the web-ok marker"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
