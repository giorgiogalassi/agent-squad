#!/usr/bin/env bash
# Tests for claude/modules/readiness/hooks/ste.sh (STE lint with the project glossary, #587).
# Same cases the `ready.sh lint` verb had (R-10, R-11), plus the Archy command line.
# Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# TREE_ROOT: the directory whose claude/ is under test. test-core-standalone.sh points
# STE_TEST_TREE at a copy of core/ + modules/readiness/ with no hooks/ (#564).
TREE_ROOT="${STE_TEST_TREE:-$REPO_ROOT}"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-ste-sh TMP
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; test_lore_shim "$REPO_ROOT/claude" "$TMP/xdg"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/vault"
S="$TREE_ROOT/claude/modules/readiness/hooks/ste.sh"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

mkdir -p "$TMP/p"; git -C "$TMP/p" init -q -b main; P="$(cd "$TMP/p" && pwd -P)"
# A vault-mapped project (repo mode was removed, #590): config and glossary in the vault .squad.
Q="$SECOND_BRAIN_PATH/projects/p/.squad"; mkdir -p "$Q"
jq -n --arg k "$P" '{projects:{($k):"p"}}' > "$SECOND_BRAIN_PATH/lore-config.json"
printf '{"schema_version":0,"tracker":"github","apply":false,"glossary":"glossary.md"}\n' > "$Q/config.json"
: > "$Q/glossary.md"
run() { OUT="$(cd "$P" && bash "$S" "$@" 2>"$TMP/err")"; RC=$?; }

cat > "$TMP/long.md" <<'EOS'
## Proposed clarifications

- The flag will be utilized by the loader to decide whether the new behaviour is active for every user of the system at start up time and during every later reload of the full configuration.
EOS
printf '## Proposed clarifications\n\n- The loader reads the flag at start up.\n' > "$TMP/clean.md"

# usage
run; check "usage: no verb exits 2" 2 "$RC"
run prepare; check "usage: unknown verb exits 2" 2 "$RC"
run lint; check "usage: no --file exits 2" 2 "$RC"
run lint --file; check "usage: --file without a path exits 2" 2 "$RC"
run lint --file "$TMP/nope.md"; check "unreadable file exits 20" 20 "$RC"

# R-10: findings and clean text
run lint --file "$TMP/long.md"
check "R-10 lint exits 10 on findings" 10 "$RC"
printf '%s\n' "$OUT" | grep -q '^FINDING='; check "R-10 FINDING lines passed through" 0 $?
printf '%s\n' "$OUT" | grep -q '^FINDINGS=[1-9]'; check "R-10 FINDINGS counted" 0 $?
check "R-10 glossary path passed (empty glossary is a file)" "$Q/glossary.md" "$(kv GLOSSARY "$OUT")"
run lint --file "$TMP/clean.md"
check "R-10 clean text exits 0" 0 "$RC"

# R-11: glossary synonym is found; a missing file omits the flag
printf -- '- thing: the feature flag | avoid: gizmo\n' > "$Q/glossary.md"
printf '## Proposed clarifications\n\n- The gizmo is off.\n' > "$TMP/gl.md"
run lint --file "$TMP/gl.md"
printf '%s\n' "$OUT" | grep -q '^FINDING=glossary-synonym'; check "R-11 glossary synonym found" 0 $?
rm -f "$Q/glossary.md"
run lint --file "$TMP/gl.md"
check "R-11 missing glossary: GLOSSARY none" none "$(kv GLOSSARY "$OUT")"
check "R-11 missing glossary: still lints (exit 0)" 0 "$RC"

# same findings as ste-lint.py run directly
OUT2="$(python3 "$TREE_ROOT/claude/core/hooks/ste-lint.py" --file "$TMP/long.md" 2>/dev/null)"
: > "$Q/glossary.md"
run lint --file "$TMP/long.md"
check "findings equal ste-lint.py's own" "$(printf '%s\n' "$OUT2" | grep '^FINDING=')" "$(printf '%s\n' "$OUT" | grep '^FINDING=')"

# not configured: no config, no vault
mkdir -p "$TMP/bare"; git -C "$TMP/bare" init -q -b main
OUT="$(cd "$TMP/bare" && env -u SECOND_BRAIN_PATH bash "$S" lint --file "$TMP/clean.md" 2>"$TMP/err")"; RC=$?
check "unmapped project exits 10" 10 "$RC"
check "unmapped project reason" not-configured "$(kv REASON "$OUT")"

# Archy documents the command line, and it runs on a stub (needs the repo checkout)
if [ -f "$REPO_ROOT/claude/modules/readiness/skills/archy/SKILL.md" ] && [ -z "${STE_TEST_TREE:-}" ]; then
  CMD="$(grep -o 'bash \${CLAUDE_PLUGIN_ROOT}/modules/readiness/hooks/ste.sh lint [^`]*' "$REPO_ROOT/claude/modules/readiness/skills/archy/SKILL.md" | head -n 1)"
  [ -n "$CMD" ] && ok "Archy SKILL.md documents the ste.sh lint command" || bad "Archy SKILL.md documents the ste.sh lint command"
  CMD="${CMD//\$\{CLAUDE_PLUGIN_ROOT\}/$REPO_ROOT/claude}"; CMD="${CMD//<stub>/$TMP/clean.md}"
  (cd "$P" && eval "$CMD" >/dev/null 2>&1); check "Archy's documented lint exits 0 on a clean stub" 0 $?
  ! grep -rq 'ready\.sh' "$REPO_ROOT/claude/modules/readiness/skills/archy/SKILL.md"; check "Archy no longer names ready.sh" 0 $?
fi

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
