#!/usr/bin/env bash
# Tests `lore stamp` and `lore_generated_at` (#651). Plain bash 3.2; fixture vault in a temp dir.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-stamp
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMPROOT/vault"
git init -q -b main "$V"; mkdir -p "$V/projects/p" "$V/preferences"
S="$V/projects/p/status.md"
HUMAN='  - {by: "human:giorgio", at: "2026-12-01T09:00:00+01:00"}'
OLDPROC='  - {by: "process:lore-checkpoint", at: "2026-12-01T10:00:00+01:00"}'
GEN='generated: {by: "lore/0.0.1", at: "2026-12-01T10:00:00+01:00"}'
mkstatus() {  # mkstatus <with-x-test yes|no>
  { echo "---"; echo "type: Project Status"; [ "$1" = yes ] && echo "x-test: 1"; echo "title: S"; echo "$GEN"
    echo "verified:"; echo "$HUMAN"; echo "$OLDPROC"; echo "---"; printf '# Status\n\nbody\n'; } > "$S"
}
mkstatus yes
git -C "$V" add -A && git -C "$V" commit -qm init
RE_AT='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$'
gat() { sed -n 's/^generated: .*at: "\([^"]*\)".*/\1/p' "$1"; }
run() { OUT="$(bash "$LORE" stamp "$@" 2>"$TMPROOT/err")"; RC=$?; }

# 1. headless with actor on an unchanged tracked file: x-test and human event byte-identical.
sleep 1
run --file "$S" --context headless --actor process:lore-checkpoint
check "exit 0" 0 "$RC"
check "x-test kept" 1 "$(grep -c '^x-test: 1$' "$S")"
check "human event byte-identical" 1 "$(grep -cxF "$HUMAN" "$S")"
check "process event replaced" 1 "$(grep -c 'by: "process:lore-checkpoint"' "$S")"
check "old process event gone" 0 "$(grep -cxF "$OLDPROC" "$S")"
check "unchanged body keeps generated" "2026-12-01T10:00:00+01:00" "$(gat "$S")"
case "$OUT" in *GENERATED_MOVED=no*) ok "GENERATED_MOVED=no" ;; *) bad "GENERATED_MOVED=no ($OUT)" ;; esac
check "type first" "type: Project Status" "$(sed -n 2p "$S")"

# 2. writer dropped x-test: restored from HEAD.
mkstatus no
run --file "$S" --context headless
check "x-test restored from HEAD" 1 "$(grep -c '^x-test: 1$' "$S")"
check "headless without actor: verified unchanged" 1 "$(grep -cxF "$OLDPROC" "$S")"

# 3. body change moves generated.
git -C "$V" checkout -q -- "$S"
printf 'more\n' >> "$S"
sleep 1
run --file "$S" --context headless
case "$OUT" in *GENERATED_MOVED=yes*) ok "body change: GENERATED_MOVED=yes" ;; *) bad "body change moved ($OUT)" ;; esac
G1="$(gat "$S")"
check "generated.at format" 1 "$(printf '%s' "$G1" | grep -Ec "$RE_AT")"
check "generated.by is lore/<version>" "lore/$(bash "$LORE" version | sed -n 's/^VERSION=//p')" "$(sed -n 's/^generated: {by: "\([^"]*\)".*/\1/p' "$S")"
# a second stamp that only replaces a verified event never moves it
git -C "$V" commit -qam body
sleep 1
run --file "$S" --context headless --actor process:other
run --file "$S" --context headless --actor process:other
check "second stamp keeps generated" "$G1" "$(gat "$S")"
check "one process:other event" 1 "$(grep -c 'by: "process:other"' "$S")"

# 4. in-session: human from lore-config.json; two stamps leave one event.
git -C "$V" checkout -q -- "$S"
run --file "$S" --context in-session
check "no human key: no new event" 2 "$(grep -c '^  - {' "$S")"
printf '{"human": "giorgio2"}\n' > "$V/lore-config.json"
run --file "$S" --context in-session
sleep 1
run --file "$S" --context in-session
check "one human:giorgio2 event" 1 "$(grep -c 'by: "human:giorgio2"' "$S")"
HA="$(sed -n 's/.*by: "human:giorgio2", at: "\([^"]*\)".*/\1/p' "$S")"
case "$HA" in "$G1"|"$(gat "$S")"|*) ok "human event at present: $HA" ;; esac
[ "$HA" \> "$(gat "$S")" ] || [ "$HA" = "$(gat "$S")" ] && ok "human at >= generated.at" || bad "human at before generated.at"
rm -f "$V/lore-config.json"

# 5. two stamps before one commit keep both events (resolved at Chisel).
git -C "$V" checkout -q -- "$S"
run --file "$S" --context headless --actor process:lore-checkpoint
printf '{"human": "giorgio"}\n' > "$V/lore-config.json"
run --file "$S" --context in-session
check "both events survive" 2 "$(grep -cE 'by: "(process:lore-checkpoint|human:giorgio)"' "$S")"
rm -f "$V/lore-config.json"

# 6. usage errors write nothing.
git -C "$V" checkout -q -- "$S"; cp "$S" "$TMPROOT/before"
run --file "$S" --context in-session --actor process:x
check "in-session with actor: exit 2" 2 "$RC"
check "nothing written" 0 "$(cmp -s "$S" "$TMPROOT/before" && echo 0 || echo 1)"
run --file "$S"
check "missing context: exit 2" 2 "$RC"
run --file "$V/projects/p/missing.md" --context headless
check "missing file: exit 10" 10 "$RC"
printf 'x\n' > "$V/projects/p/notes.md"
run --file "$V/projects/p/notes.md" --context headless
check "path outside the table: exit 2" 2 "$RC"
check "notes.md untouched" "x" "$(cat "$V/projects/p/notes.md")"

# 7. no frontmatter: a block is created above the unchanged body; type per path.
D="$V/projects/p/decisions.md"; printf '# Decisions\n\n## [2026-01-01] x\n' > "$D"
cp "$D" "$TMPROOT/dbody"
run --file "$D" --context headless
check "no-frontmatter exit 0" 0 "$RC"
check "line 1" "---" "$(sed -n 1p "$D")"
check "type Decision Log" "type: Decision Log" "$(sed -n 2p "$D")"
check "generated line 3" 1 "$(sed -n 3p "$D" | grep -c '^generated: ')"
check "body unchanged" 0 "$(tail -n +5 "$D" | cmp -s - "$TMPROOT/dbody" && echo 0 || echo 1)"
G="$V/projects/p/golden.md"; printf 'g\n' > "$G"; run --file "$G" --context headless
check "type Golden Set" "type: Golden Set" "$(sed -n 2p "$G")"
P="$V/preferences/development.md"; printf 'p\n' > "$P"; run --file "$P" --context headless
check "type Preferences" "type: Preferences" "$(sed -n 2p "$P")"

# 8. bad base frontmatter: exit 20, nothing written.
printf -- '---\nnot a key line\n---\nbody\n' > "$G"; cp "$G" "$TMPROOT/before"
run --file "$G" --context headless
check "bad frontmatter: exit 20" 20 "$RC"
check "bad frontmatter: nothing written" 0 "$(cmp -s "$G" "$TMPROOT/before" && echo 0 || echo 1)"

# 9. not a git repository: always moves.
N="$TMPROOT/plain/projects/q"; mkdir -p "$N"; printf '# s\n' > "$N/status.md"
run --file "$N/status.md" --context headless
check "non-git exit 0" 0 "$RC"
case "$OUT" in *GENERATED_MOVED=yes*) ok "non-git moves generated" ;; *) bad "non-git moves ($OUT)" ;; esac

# 10. lore_generated_at.
. "$REPO_ROOT/lore/hooks/lore-common.sh"
printf 'Last updated: 2026-12-07 10:05 by x\n' > "$TMPROOT/old.md"
OFF="$(date -j -f '%Y-%m-%d %H:%M' '2026-12-07 10:05' +%z 2>/dev/null || date -d '2026-12-07 10:05' +%z)"
EXP="2026-12-07T10:05:00${OFF%??}:${OFF: -2}"
check "fallback from Last updated" "$EXP" "$(lore_generated_at "$TMPROOT/old.md")"
printf -- '---\ntype: Project Status\ngenerated: {by: "lore/1", at: "%s"}\n---\nLast updated: 2026-12-07 10:05\n' "$EXP" > "$TMPROOT/new.md"
check "migrated file gives the same instant" "$EXP" "$(lore_generated_at "$TMPROOT/new.md")"
printf 'nothing\n' > "$TMPROOT/none.md"
check "no instant: nothing" "" "$(lore_generated_at "$TMPROOT/none.md")"

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" = 0 ]
