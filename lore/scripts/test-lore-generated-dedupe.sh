#!/usr/bin/env bash
# Tests #824: a repeated write leaves one `generated` key, and `lore check --fix` removes a
# duplicated one, keeping the latest. Plain bash 3.2; every vault is a fixture.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-generated-dedupe TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null SQUAD_INCIDENTS=off
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMP/vault"; D="$V/projects/p/decisions.md"
mkdir -p "$V/projects/p"; git init -q -b main "$V"
printf '{"projects":{}}\n' > "$V/lore-config.json"
printf -- '---\ntitle: p\ntags: [decisions]\n---\n\n# Decisions\n' > "$D"
git -C "$V" add -A && git -C "$V" commit -qm init
ngen() { grep -c '^generated:' "$1"; }
gat() { sed -n 's/^generated: .*at: "\([^"]*\)".*/\1/p' "$1"; }

# 1. Two `lore decide` runs: exactly one generated key, with the latest value.
export SECOND_BRAIN_PATH="$V"
bash "$LORE" decide --project p "first: body" >/dev/null 2>&1
G1="$(gat "$D")"
sleep 1
bash "$LORE" decide --project p "second: body" >/dev/null 2>&1
check "one generated after two decides" 1 "$(ngen "$D")"
[ "$(gat "$D")" != "$G1" ] && ok "generated holds the latest value" || bad "generated did not move ($G1)"

# 2. A stamp over an already duplicated file keeps one generated (the last), not both.
dup() {  # dup <file>: two generated lines, the later one is the latest
  { echo "---"; echo "type: Decision Log"; echo "title: p"
    echo 'generated: {by: "lore/0.0.1", at: "2026-01-01T00:00:00+01:00"}'
    echo 'generated: {by: "lore/0.0.2", at: "2026-02-02T00:00:00+01:00"}'
    echo "---"; printf '\n# Decisions\n'; } > "$1"
}
dup "$D"; git -C "$V" add -A && git -C "$V" commit -qm dup0
bash "$LORE" stamp --file "$D" --context in-session >/dev/null 2>&1
check "stamp leaves one generated" 1 "$(ngen "$D")"
check "stamp keeps the latest" "2026-02-02T00:00:00+01:00" "$(gat "$D")"

# 3. lore check --fix removes the duplicate, keeps the latest, and commits it.
dup "$D"; git -C "$V" add -A && git -C "$V" commit -qm dup
OUT="$(bash "$LORE" check --fix --project p 2>&1)"
check "check --fix: one generated" 1 "$(ngen "$D")"
check "check --fix: latest kept" "2026-02-02T00:00:00+01:00" "$(gat "$D")"
case "$OUT" in *FIXED_FRONTMATTER_GENERATED=p\ decisions.md*) ok "FIXED line emitted" ;; *) bad "FIXED line missing: $OUT" ;; esac
case "$OUT" in *duplicate-key*) bad "duplicate-key still reported: $OUT" ;; *) ok "no duplicate-key finding left" ;; esac
check "fix committed" "" "$(git -C "$V" status --porcelain -- projects/p/decisions.md)"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
