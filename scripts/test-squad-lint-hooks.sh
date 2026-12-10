#!/usr/bin/env bash
# Tests for checks 8 (referenced hooks exist) and 9 (plugin layout) of scripts/squad-lint.sh.
set -u
# Never write the real vault incident store.
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-lint-hooks TMP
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
c8() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 8/,/== summary/p'; }

fixture "$TMP/a"
c8 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 8" || ok "pristine copy passes check 8"

fixture "$TMP/b"
printf '\nRun `bash ${CLAUDE_PLUGIN_ROOT}/hooks/nope.sh go`.\n' >> "$TMP/b/claude/skills/seed/SKILL.md"
c8 "$TMP/b" | grep -q 'nope.sh' && ok "skill ref to missing hook is reported" || bad "skill ref to missing hook is reported"
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/b" >/dev/null 2>&1 && bad "missing hook exits non-zero" || ok "missing hook exits non-zero"

fixture "$TMP/c"
printf '\nRun `bash ${CLAUDE_PLUGIN_ROOT}/hooks/nope.sh go`.\n' >> "$TMP/c/claude/agents/cody.md"
c8 "$TMP/c" | grep -q 'nope.sh' && ok "agent ref to missing hook is reported" || bad "agent ref to missing hook is reported"

# Check 9: plugin layout.
c9() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 9/,/== summary/p'; }
c9 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 9" || ok "pristine copy passes check 9"

fixture "$TMP/d"
printf '\nRun `bash ~/.claude/hooks/path-resolve.sh`.\n' >> "$TMP/d/claude/skills/seed/SKILL.md" # lint:claude-hooks-ok
c8 "$TMP/d" | grep -q 'plugin root' && ok "copy-install path is reported" || bad "copy-install path is reported"

fixture "$TMP/e"
sed -i.bak 's#lore-orient.sh#lore-gone.sh#' "$TMP/e/claude/hooks/hooks.json"
c9 "$TMP/e" | grep -q 'lore-orient.sh' && ok "hooks.json missing registration is reported" || bad "hooks.json missing registration is reported"

fixture "$TMP/f"
{ printf -- '---\npermissionMode: plan\n'; sed '1d' "$TMP/f/claude/agents/cody.md"; } > "$TMP/f/cody.new"
mv "$TMP/f/cody.new" "$TMP/f/claude/agents/cody.md"
c9 "$TMP/f" | grep -q "permissionMode" && ok "ignored agent frontmatter key is reported" || bad "ignored agent frontmatter key is reported"

# Check 1: full protocol block forbidden, env fallback line required.
c1() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 1\./,/== 2\./p'; }
c1 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 1" || ok "pristine copy passes check 1"

fixture "$TMP/g"
printf '\nRun `bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/path-resolve.sh`; read\n`VAULT_PATH`, `PROJECT_ROOT`.\n' >> "$TMP/g/claude/modules/readiness/skills/forge/SKILL.md"
c1 "$TMP/g" | grep -q 'full path-resolution protocol block' && ok "full protocol block is reported" || bad "full protocol block is reported"

fixture "$TMP/h"
sed -i.bak 's/SQUAD_PROJECT_ROOT/SQUAD_GONE/g' "$TMP/h/claude/modules/readiness/skills/forge/SKILL.md"
c1 "$TMP/h" | grep -q 'fallback line is missing' && ok "missing env fallback is reported" || bad "missing env fallback is reported"

# Check 16: module boundary (#530).
c16() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 16/,/== 17/p'; }
c16 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 16" || ok "pristine copy passes check 16"
fixture "$TMP/i"
printf '#!/usr/bin/env bash\nbash "${CLAUDE_PLUGIN_ROOT}/hooks/worktree.sh"\n' > "$TMP/i/claude/modules/readiness/hooks/bad.sh"
c16 "$TMP/i" | grep -q 'modules/readiness/hooks/bad.sh' && ok "module ref outside core is reported with the file" || bad "module ref outside core is reported with the file"
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/i" >/dev/null 2>&1 && bad "boundary violation exits non-zero" || ok "boundary violation exits non-zero"
fixture "$TMP/j"
printf '. "$(dirname "$0")/../../../hooks/squad-branch.sh"\n' > "$TMP/j/claude/modules/readiness/hooks/bad.sh"
c16 "$TMP/j" | grep -q 'bad.sh' && ok "module ../ ref outside core is reported" || bad "module ../ ref outside core is reported"
fixture "$TMP/k"
printf 'See claude/skills/forge/SKILL.md\n' > "$TMP/k/claude/modules/readiness/note.md" # lint:moved-path-ok
c16 "$TMP/k" | grep -q 'note.md' && ok "module .md ref to claude/ outside core is reported" || bad "module .md ref to claude/ outside core is reported"

# Check 17: no ~/.claude/hooks outside *.md (#530). # lint:claude-hooks-ok
c17() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 17/,/== summary/p'; }
c17 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 17" || ok "pristine copy passes check 17"
fixture "$TMP/l"
printf 'bash ~/.claude/hooks/x.sh\n' > "$TMP/l/claude/hooks/seeded.sh" # lint:claude-hooks-ok
c17 "$TMP/l" | grep -q 'claude/hooks/seeded.sh' && ok "~/.claude/hooks in a script is reported" || bad "~/.claude/hooks in a script is reported" # lint:claude-hooks-ok
fixture "$TMP/m"
printf 'bash $HOME/.claude/hooks/x.sh\n' > "$TMP/m/scripts/seeded.sh" # lint:claude-hooks-ok
c17 "$TMP/m" | grep -q 'scripts/seeded.sh' && ok "\$HOME/.claude/hooks in scripts/ is reported" || bad "HOME hooks ref in scripts/ is reported" # lint:claude-hooks-ok

# Check 20: no live reference to a moved path (#565).
c20() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 20/,/== summary/p'; }
c20 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 20" || ok "pristine copy passes check 20"
fixture "$TMP/n"
mkdir -p "$TMP/n/docs"; printf 'Read claude/skills/chisel/SKILL.md first.\n' > "$TMP/n/docs/seeded.md" # lint:moved-path-ok
c20 "$TMP/n" | grep -q 'docs/seeded.md' && ok "stale moved-skill ref is reported with the file" || bad "stale moved-skill ref is reported with the file"
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/n" >/dev/null 2>&1 && bad "stale ref exits non-zero" || ok "stale ref exits non-zero"
fixture "$TMP/o"
printf 'bash claude/hooks/squad-route.sh gate\n' > "$TMP/o/scripts/seeded.sh" # lint:moved-path-ok
c20 "$TMP/o" | grep -q 'scripts/seeded.sh' && ok "stale claude/hooks/<moved file> ref is reported" || bad "stale claude/hooks/<moved file> ref is reported"
fixture "$TMP/o2"; mkdir -p "$TMP/o2/docs"
printf 'bash ${CLAUDE_PLUGIN_ROOT}/hooks/lore-decide.sh "t: b"\n' > "$TMP/o2/docs/seeded.md" # lint:moved-path-ok
c20 "$TMP/o2" | grep -q 'docs/seeded.md' && ok "stale \${CLAUDE_PLUGIN_ROOT}/hooks/<lore script> ref is reported" || bad "stale plugin-root Lore script ref is reported"
fixture "$TMP/o3"; mkdir -p "$TMP/o3/docs"
printf 'bash ${CLAUDE_PLUGIN_ROOT}/hooks/lore start and hooks/batch-audit.sh\n' > "$TMP/o3/docs/seeded.md"
c20 "$TMP/o3" | grep -q '\[FAIL\]' && bad "lore stub and batch-audit refs are not flagged" || ok "lore stub and batch-audit refs are not flagged"
fixture "$TMP/p"
printf 'old layout: claude/skills/forge/SKILL.md\n' > "$TMP/p/JOURNAL.md" # lint:moved-path-ok
c20 "$TMP/p" | grep -q '\[FAIL\]' && bad "JOURNAL.md history is excluded" || ok "JOURNAL.md history is excluded"

# Check 21: no reference to the removed /ready skill (#587).
c21() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 21/,/== summary/p'; }
c21 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 21" || ok "pristine copy passes check 21"
c21 "$TMP/a" | grep -q '\[ok\]' && ok "check 21 ran" || bad "check 21 ran"
n=0
for L in 'See claude/modules/readiness/skills/ready/SKILL.md' 'python3 hooks/ready-build.py' 'python3 hooks/measure-build.py'; do # lint:removed-ready-ok
  n=$((n+1)); fixture "$TMP/r$n"; mkdir -p "$TMP/r$n/docs"; printf '%s\n' "$L" > "$TMP/r$n/docs/seeded.md"
  c21 "$TMP/r$n" | grep -q 'docs/seeded.md' && ok "removed /ready ref '$L' is reported" || bad "removed /ready ref '$L' is reported"
done
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/r1" >/dev/null 2>&1 && bad "removed /ready ref exits non-zero" || ok "removed /ready ref exits non-zero"
fixture "$TMP/s"; printf 'skills/ready was removed (#587)\n' > "$TMP/s/JOURNAL.md" # lint:removed-ready-ok
c21 "$TMP/s" | grep -q '\[FAIL\]' && bad "JOURNAL.md history is excluded from check 21" || ok "JOURNAL.md history is excluded from check 21"

# Check 22: Lore is its own library (#590).
c22() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 22/,/== summary/p'; }
c22 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 22" || ok "pristine copy passes check 22"
c22 "$TMP/a" | grep -q '\[ok\]' && ok "check 22 ran" || bad "check 22 ran"
fixture "$TMP/l"; printf '#!/usr/bin/env bash\nsource "$(dirname "$0")/../../core/hooks/squad-common.sh"\n' > "$TMP/l/lore/hooks/seeded.sh"
c22 "$TMP/l" | grep -q 'lore/hooks/seeded.sh:2' && ok "lore file sourcing squad-common.sh is reported with file and line" || bad "lore file sourcing squad-common.sh is reported with file and line"
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/l" >/dev/null 2>&1 && bad "lore dependency exits non-zero" || ok "lore dependency exits non-zero"

# Check 23: squad files call Lore through squad-lore (#595).
c23() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 23/,/== summary/p'; }
c23 "$TMP/a" | grep -q '\[FAIL\]' && bad "pristine copy passes check 23" || ok "pristine copy passes check 23"
c23 "$TMP/a" | grep -q '\[ok\]' && ok "check 23 ran" || bad "check 23 ran"
n=0
for L in 'bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/path-resolve.sh' 'bash ${CLAUDE_PLUGIN_ROOT}/lore/hooks/lore-core root' 'bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-progress.sh log'; do
  n=$((n+1)); fixture "$TMP/t$n"; printf '\n%s\n' "$L" >> "$TMP/t$n/claude/skills/stats/SKILL.md"
  c23 "$TMP/t$n" | grep -q 'claude/skills/stats/SKILL.md' && ok "by-path Lore call '$L' is reported with the file" || bad "by-path Lore call '$L' is reported with the file"
done
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/t1" >/dev/null 2>&1 && bad "by-path Lore call exits non-zero" || ok "by-path Lore call exits non-zero"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
