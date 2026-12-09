#!/usr/bin/env bash
# Tests the OKF frontmatter every Lore writer emits (#652): `lore status-seed` and `lore decide`
# write x-lore-project and stamp; a failing stamp keeps the write, prints stderr, exits 20.
# Plain bash 3.2; fixture vault in a temp dir.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-lore-okf-writers
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
HK="$TMPROOT/lore/hooks"
mkdir -p "$HK" "$TMPROOT/core/hooks"
cp "$REPO_ROOT"/claude/lore/hooks/* "$HK/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-run.sh,squad-lore,squad-common.sh} "$TMPROOT/core/hooks/"
cat > "$HK/path-resolve.sh" <<'EOP'
#!/usr/bin/env bash
[ "${1:-}" = "--state-name" ] && { echo .squad; exit 0; }
echo "VAULT_PATH=$SECOND_BRAIN_PATH"; echo "PROJECT_ROOT=$PWD"
echo "DISPLAY_NAME=p"; echo "SQUAD_DIR=$SECOND_BRAIN_PATH/projects/p/.squad"
echo "TRACKER_MODE=connected"; echo "STATE_DIR=$SECOND_BRAIN_PATH/projects/p/.squad"
EOP
LORE="$HK/lore"
RE_AT='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$'
gat() { sed -n 's/^generated: .*at: "\([^"]*\)".*/\1/p' "$1"; }

newvault() {  # newvault <name> -> $V, an initialized vault with one commit
  V="$TMPROOT/$1"; git init -q -b main "$V"; mkdir -p "$V/projects/p"
  printf '# Second Brain\n' > "$V/INDEX.md"; git -C "$V" add -A && git -C "$V" commit -qm init
}
decide() { OUT="$(cd "$TMPROOT" && SECOND_BRAIN_PATH="$V" bash "$LORE" decide "$@" 2>"$TMPROOT/err")"; RC=$?; }

# 1. status-seed.
newvault v1
OUT="$(SECOND_BRAIN_PATH="$V" bash "$LORE" status-seed --vault "$V" --project p --goal g 2>"$TMPROOT/err")"; RC=$?
S="$V/projects/p/status.md"
check "status-seed exit 0" 0 "$RC"
check "status type" 1 "$(grep -cx 'type: Project Status' "$S")"
check "status x-lore-project" 1 "$(grep -cx 'x-lore-project: p' "$S")"
check "status has no project: key" 0 "$(grep -c '^project:' "$S")"
check "status generated.by" "lore/$(bash "$LORE" version | sed -n 's/^VERSION=//p')" "$(sed -n 's/^generated: {by: "\([^"]*\)".*/\1/p' "$S")"
check "status generated.at is RFC 3339" 1 "$(gat "$S" | grep -Ec "$RE_AT")"
check "status has no Last updated line" 0 "$(grep -c '^Last updated: ' "$S")"

# 2. decide: new file, no human key.
newvault v2
decide "Pick X: because" --project p
D="$V/projects/p/decisions.md"
check "decide exit 0" 0 "$RC"
check "decisions type" 1 "$(grep -cx 'type: Decision Log' "$D")"
check "decisions x-lore-project" 1 "$(grep -cx 'x-lore-project: p' "$D")"
check "decisions has no project: key" 0 "$(grep -c '^project:' "$D")"
check "no verified without human key" 0 "$(grep -c '^verified:' "$D")"
check "decisions committed (clean tree)" "" "$(git -C "$V" status --porcelain)"

# 3. decide with a human key: verified event at or after generated.at; foreign key kept.
newvault v3
printf '{"human": "giorgio"}\n' > "$V/lore-config.json"; git -C "$V" add -A && git -C "$V" commit -qm cfg
decide "First: a" --project p
D="$V/projects/p/decisions.md"
sed -i.bak 's/^tags: \[decisions\]$/tags: [decisions]\nx-test: 1/' "$D"; rm -f "$D.bak"
git -C "$V" commit -qam xtest
sleep 1
decide "Second: b" --project p
check "second decide exit 0" 0 "$RC"
check "x-test byte-identical" 1 "$(grep -cx 'x-test: 1' "$D")"
check "human event present" 1 "$(grep -c 'by: "human:giorgio"' "$D")"
VAT="$(sed -n 's/.*by: "human:giorgio", at: "\([^"]*\)".*/\1/p' "$D")"
GAT="$(gat "$D")"
check "verified.at format" 1 "$(printf '%s' "$VAT" | grep -Ec "$RE_AT")"
# RFC 3339 strings with one offset sort lexicographically.
if [ "$VAT" = "$GAT" ] || [ "$(printf '%s\n%s\n' "$GAT" "$VAT" | sort | head -1)" = "$GAT" ]; then ok "verified.at >= generated.at"; else bad "verified.at >= generated.at ($VAT < $GAT)"; fi

# 4. failing stamp: entry written and committed, stderr printed, exit 20.
newvault v4
mv "$HK/lore" "$HK/lore-real.sh"
cat > "$HK/lore" <<'EOW'
#!/usr/bin/env bash
if [ "${1:-}" = stamp ]; then echo "lore: stamp stub failure" >&2; exit 20; fi
exec bash "$(dirname "${BASH_SOURCE[0]}")/lore-real.sh" "$@"
EOW
decide "Stubbed: kept" --project p
mv "$HK/lore-real.sh" "$HK/lore"
check "stamp failure: exit 20" 20 "$RC"
check "stamp failure: entry written" 1 "$(grep -c '^## \[.*\] Stubbed' "$V/projects/p/decisions.md")"
check "stamp failure: entry committed" "" "$(git -C "$V" status --porcelain)"
check "stamp failure: stderr printed" 1 "$(grep -c 'stamp stub failure' "$TMPROOT/err")"

# 5. no writer, template or rebuild prompt emits a bare project: key.
check "lore-status-seed.sh: no bare project:" 0 "$(grep -cE '(^|[^-])project: \$' "$REPO_ROOT/claude/lore/hooks/lore-status-seed.sh")"
check "lore-decide.sh: no bare project:" 0 "$(grep -c 'tags: \[decisions\]\\nproject:' "$REPO_ROOT/claude/lore/hooks/lore-decide.sh")"
PROMPT_LINE="$(grep -F 'Rebuild status.md from the evidence' "$REPO_ROOT/claude/lore/hooks/lore-checkpoint.sh")"
check "rebuild prompt asks for the body only (#653)" 0 "$(printf '%s' "$PROMPT_LINE" | grep -ci 'front matter')"
check "rebuild prompt: no bare project" 0 "$(printf '%s' "$PROMPT_LINE" | sed 's/x-lore-project//g' | grep -cE '[ ,(]project[,)]')"
check "seed template: no bare project:" 0 "$(grep -cE '^project: ' "$REPO_ROOT/claude/skills/seed/SKILL.md")"
check "lore agent template: no bare project:" 0 "$(grep -cE '^project: ' "$REPO_ROOT/claude/lore/agents/lore.md")"

# 5. lore commit answers "nothing to commit" (COMMIT=none, exit 10) in a PR-mode vault with a
# session worktree (#705): decide reports unchanged, exit 0; any other exit 10 still fails.
. "$REPO_ROOT/scripts/lib/lore-commit-stub.sh"
make_commit_stub "$HK" || exit 1
newvault v5
OUT="$(cd "$TMPROOT" && SECOND_BRAIN_PATH="$V" STUB_COMMIT=none bash "$HK/lore-decide.sh" "Same: again" --project p 2>/dev/null)"; RC=$?
check "decide nothing to commit: exit 0" 0 "$RC"
check "decide nothing to commit: OUTCOME=unchanged" 1 "$(printf '%s\n' "$OUT" | grep -cx 'OUTCOME=unchanged')"
check "decide nothing to commit: CHANGED=no" 1 "$(printf '%s\n' "$OUT" | grep -cx 'CHANGED=no')"
newvault v6
(cd "$TMPROOT" && SECOND_BRAIN_PATH="$V" STUB_COMMIT=other bash "$HK/lore-decide.sh" "Other: x" --project p >/dev/null 2>&1); check "decide other exit 10 still fails with 10" 10 "$?"

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" = 0 ]
