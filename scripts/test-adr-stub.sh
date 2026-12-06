#!/usr/bin/env bash
# Tests for claude/modules/readiness/hooks/adr-stub.sh (#543). Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-adr-stub TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing [$3] in $2)"; fi; }

S="$REPO_ROOT/claude/modules/readiness/hooks/adr-stub.sh"
export SQUAD_ADR_DATE=20261202
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }
run() { OUT="$(bash "$S" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }

cat > "$TMP/prd.md" <<'PRD'
# PRD: Thing

## Summary
Text.

## Architectural decisions

### Use a queue
Decision: Use a queue between the API and the worker.
Rationale: The worker is slow.
The API must answer fast.
Rejected: Direct calls; they block the API.

### Store state in SQLite
Decision: Keep state in SQLite.
Rationale: One file, no server.
Rejected: Postgres; too heavy.

## Scope
In scope.
PRD

# 1 two labelled decisions -> two stubs
run --prd "$TMP/prd.md" --out-dir "$TMP/adr"
check "1 exit 0" 0 "$RC"
check "1 STUBS=2" 2 "$(kv STUBS "$OUT")"
A="$TMP/adr/proposed-20261202-use-a-queue.md"; B="$TMP/adr/proposed-20261202-store-state-in-sqlite.md"
[ -f "$A" ] && ok "1 first stub file" || bad "1 first stub file"
[ -f "$B" ] && ok "1 second stub file" || bad "1 second stub file"
check "1 STUB lines" 2 "$(printf '%s\n' "$OUT" | grep -c '^STUB=')"
has "1 title" "$A" "# Use a queue"
has "1 status" "$A" "Status: Proposed"
has "1 context" "$A" "The worker is slow."
has "1 multi-line rationale" "$A" "The API must answer fast."
has "1 decision" "$A" "Use a queue between the API and the worker."
has "1 consequences" "$A" "Direct calls; they block the API."
check "1 section order" "# Use a queue|Status: Proposed|## Context|## Decision|## Consequences" \
  "$(grep -E '^(# |Status:|## )' "$A" | tr '\n' '|' | sed 's/|$//')"

# 2 same-day re-run overwrites
run --prd "$TMP/prd.md" --out-dir "$TMP/adr"
check "2 re-run exit 0" 0 "$RC"
check "2 still two files" 2 "$(ls "$TMP/adr" | wc -l | tr -d ' ')"

# 3 missing label
cat > "$TMP/prd2.md" <<'PRD'
## Architectural decisions

### No rejected
Decision: Do it.
Rationale: Because.
PRD
run --prd "$TMP/prd2.md" --out-dir "$TMP/adr2"
C="$TMP/adr2/proposed-20261202-no-rejected.md"
check "3 consequences not stated" "Not stated." "$(sed -n '/^## Consequences/,$p' "$C" | grep -v '^## Consequences' | grep -v '^$' | head -n 1)"
check "3 context kept" "Because." "$(sed -n '/^## Context/,/^## Decision/p' "$C" | grep -v '^#' | grep -v '^$' | head -n 1)"

# 4 no decisions section
printf '# PRD\n\n## Summary\nx\n' > "$TMP/prd3.md"
run --prd "$TMP/prd3.md" --out-dir "$TMP/adr3"
check "4 exit 0" 0 "$RC"
check "4 STUBS=0" 0 "$(kv STUBS "$OUT")"
[ ! -e "$TMP/adr3" ] || [ -z "$(ls "$TMP/adr3")" ] && ok "4 no files" || bad "4 no files"

# 5 slug rules and collisions
cat > "$TMP/prd4.md" <<'PRD'
## Architectural decisions

### Same Name!
Decision: a
### Same name?
Decision: b
### Same name
Decision: c
### A very long heading that goes on and on and on past fifty characters
Decision: d
### !!!
Decision: e
PRD
run --prd "$TMP/prd4.md" --out-dir "$TMP/adr4"
check "5 STUBS=5" 5 "$(kv STUBS "$OUT")"
[ -f "$TMP/adr4/proposed-20261202-same-name.md" ] && ok "5 plain slug" || bad "5 plain slug"
[ -f "$TMP/adr4/proposed-20261202-same-name-2.md" ] && ok "5 -2" || bad "5 -2"
[ -f "$TMP/adr4/proposed-20261202-same-name-3.md" ] && ok "5 -3" || bad "5 -3"
L="$(ls "$TMP/adr4" | sed -n 's/^proposed-20261202-\(a-very-long.*\)\.md$/\1/p')"
check "5 slug length 50" 50 "${#L}"
[ -f "$TMP/adr4/proposed-20261202-decision.md" ] && ok "5 empty slug falls back" || bad "5 empty slug falls back"

# 6 usage and failures
run --out-dir "$TMP/x"; check "6 no --prd exits 2" 2 "$RC"
run --prd "$TMP/prd.md"; check "6 no --out-dir exits 2" 2 "$RC"
run --prd "$TMP/missing.md" --out-dir "$TMP/x"; check "6 unreadable prd exits 20" 20 "$RC"
: > "$TMP/file"; run --prd "$TMP/prd.md" --out-dir "$TMP/file/sub"; check "6 unwritable out dir exits 20" 20 "$RC"
run --bogus; check "6 unknown flag exits 2" 2 "$RC"

# 7 the lint command line Archy's SKILL.md documents works on a real stub
for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null SECOND_BRAIN_PATH="$TMP/vault"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; test_lore_shim "$REPO_ROOT/claude" "$TMP/xdg"
mkdir -p "$HOME" "$TMP/proj"; git -C "$TMP/proj" init -q -b main
R="$REPO_ROOT/claude/modules/readiness/hooks/ste.sh"
# A vault-mapped project (repo mode was removed, #590).
Q="$SECOND_BRAIN_PATH/projects/proj/.squad"; mkdir -p "$Q"
jq -n --arg k "$(cd "$TMP/proj" && pwd -P)" '{projects:{($k):"proj"}}' > "$SECOND_BRAIN_PATH/lore-config.json"
printf '{"schema_version":0,"tracker":"github","apply":false,"glossary":"glossary.md"}\n' > "$Q/config.json"; : > "$Q/glossary.md"
CMD="$(grep -o 'bash \${CLAUDE_PLUGIN_ROOT}/modules/readiness/hooks/ste.sh lint [^`]*' "$REPO_ROOT/claude/modules/readiness/skills/archy/SKILL.md" | head -n 1)"
[ -n "$CMD" ] && ok "7 SKILL.md documents a lint command" || bad "7 SKILL.md documents a lint command"
CMD="${CMD//\$\{CLAUDE_PLUGIN_ROOT\}/$REPO_ROOT/claude}"; CMD="${CMD//<stub>/$A}"
OUT="$(cd "$TMP/proj" && eval "$CMD" 2>"$TMP/err")"; RC=$?
case "$RC" in 0|10) ok "7 documented lint exits $RC" ;; *) bad "7 documented lint exits $RC: $(cat "$TMP/err")" ;; esac
check "7 lint reports an outcome" 1 "$(printf '%s\n' "$OUT" | grep -c '^OUTCOME=')"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
