#!/usr/bin/env bash
# Tests the target resolution of `lore decide` (#820) on a fixture vault: TARGET and its source
# are printed before the write, an unknown --project exits 2 with the closest slugs and writes
# nothing, --project B from a checkout mapped to A writes B and prints NOTE=cwd maps to A, and the
# vault root without --project exits 2 (second-brain only by an explicit --project).
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-decide-target TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null SQUAD_INCIDENTS=off
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMP/vault"; A="$TMP/alpha"; B="$TMP/beta"
mkdir -p "$V/projects/alpha" "$V/projects/beta-app" "$V/projects/second-brain" "$A" "$B"
git init -q -b main "$V"; git init -q -b main "$A"; git init -q -b main "$B"
A="$(cd "$A" && pwd -P)"; B="$(cd "$B" && pwd -P)"
printf '{"projects":{"%s":"alpha","%s":"beta-app"}}\n' "$A" "$B" > "$V/lore-config.json"
printf -- '# Decisions\n' > "$V/projects/alpha/decisions.md"
git -C "$V" add -A && git -C "$V" commit -qm init

run() { local d="$1"; shift; OUT="$(cd "$d" && SECOND_BRAIN_PATH="$V" bash "$LORE" decide "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
snap() { find "$V/projects" -type f | sort | xargs cat | cksum; }

# AC1: mapped cwd.
run "$A" "One: body"
check "mapped cwd exits 0" 0 "$RC"
has "TARGET printed" "TARGET=projects/alpha/decisions.md" "$OUT"
has "resolved by mapped cwd" "TARGET_SOURCE=mapped-cwd" "$OUT"
check "TARGET precedes the outcome" "TARGET=projects/alpha/decisions.md" "$(printf '%s\n' "$OUT" | head -n 1)"
hasnt "no NOTE when cwd and target agree" "NOTE=" "$OUT"
has "entry written" "## [$(date +%Y-%m-%d)] One" "$(cat "$V/projects/alpha/decisions.md")"

# AC1 + AC3: --project flag, cwd maps elsewhere.
run "$A" "Two: body" --project beta-app
check "flag to another project exits 0" 0 "$RC"
has "flag target" "TARGET=projects/beta-app/decisions.md" "$OUT"
has "flag source" "TARGET_SOURCE=flag" "$OUT"
has "NOTE names the cwd project" "NOTE=cwd maps to alpha" "$OUT"
has "written to B" "Two" "$(cat "$V/projects/beta-app/decisions.md")"
hasnt "not written to A" "Two" "$(cat "$V/projects/alpha/decisions.md")"
run "$A" "Three: body" --project alpha
hasnt "no NOTE when flag equals cwd project" "NOTE=" "$OUT"

# AC2: unknown project.
before="$(snap)"; head="$(git -C "$V" rev-parse HEAD)"
run "$A" "Four: body" --project beta
check "unknown project exits 2" 2 "$RC"
has "message names the slug" "lore: unknown project: beta" "$ERR"
has "closest slug listed" "beta-app" "$ERR"
has "message says closest known" "closest known:" "$ERR"
check "nothing written" "$before" "$(snap)"
check "no commit" "$head" "$(git -C "$V" rev-parse HEAD)"
check "no stdout key written" "" "$OUT"
run "$A" "Five: body" --project ../etc
check "path-like slug exits 2" 2 "$RC"

# AC4: vault root.
run "$V" "Six: body"
check "vault root without --project exits 2" 2 "$RC"
has "message asks for --project" "--project" "$ERR"
check "vault root wrote nothing" "$before" "$(snap)"
run "$V" "Seven: body" --project second-brain
check "--project second-brain exits 0" 0 "$RC"
has "second-brain target" "TARGET=projects/second-brain/decisions.md" "$OUT"
run "$V" "Eight: body" --project alpha
check "vault root with a mapped --project exits 0" 0 "$RC"
has "no NOTE at the vault root" "TARGET=projects/alpha/decisions.md" "$OUT"

# Directory fallback: a bare projects/<slug>/ not in lore-config.json is accepted (PR-mode vaults).
mkdir -p "$V/projects/dironly"
run "$V" "Nine: body" --project dironly
check "directory-only project is accepted" 0 "$RC"

echo "---"; echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" = 0 ]
