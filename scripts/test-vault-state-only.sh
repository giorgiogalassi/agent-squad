#!/usr/bin/env bash
# Tests #677: lore_vault_state_only reads vault_auto_merge from origin/<default>:lore-config.json
# and says whether a local branch changed only allowlisted paths. Fixture vault + bare origin.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-vault-state-only TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

N=0
mkenv() {  # mkenv <config-json|-> : vault on main with origin; config committed and pushed
  N=$((N+1)); V="$TMP/$N/vault"; mkdir -p "$V"
  git init -q --bare -b main "$TMP/$N/origin.git"
  git -C "$V" init -q -b main; git -C "$V" remote add origin "$TMP/$N/origin.git"
  [ "$1" = - ] || printf '%s\n' "$1" > "$V/lore-config.json"
  mkdir -p "$V/projects/a" "$V/projects/b"
  echo s > "$V/seed.md"; echo s > "$V/INDEX.md"; echo s > "$V/projects/a/status.md"; echo s > "$V/projects/b/status.md"
  git -C "$V" add -A; git -C "$V" commit -qm init; git -C "$V" push -q origin main
  git -C "$V" fetch -q origin
}
branch() {  # branch <name> <path>...: local branch off main changing (or deleting) the paths
  local n="$1"; shift
  git -C "$V" checkout -q -b "$n" main
  for p in "$@"; do
    case "$p" in
      -*) git -C "$V" rm -q "${p#-}" ;;
      *) mkdir -p "$V/$(dirname "$p")"; echo "$n" >> "$V/$p"; git -C "$V" add "$p" ;;
    esac
  done
  git -C "$V" commit -qm "$n"; git -C "$V" checkout -q main
}
run() {  # run <branch> -> prints rc
  bash -c '. "$1/claude/lore/hooks/lore-common.sh"; lore_vault_state_only "$2" "$3"; echo $?' _ "$REPO_ROOT" "$V" "$1" 2>/dev/null
}

LIST='{"vault_auto_merge": ["projects/*/status.md", "digests/**", "squad-incidents.tsv"]}'
mkenv "$LIST"
branch only-status projects/a/status.md
branch with-index projects/a/status.md INDEX.md
branch deep projects/a/b/status.md
branch dig digests/2026/12/x.md
branch dig1 digests/x.md
branch digroot digests
branch base-name other/status.md
branch del -projects/b/status.md
branch del-seed -seed.md
check "single allowlisted path" 0 "$(run only-status)"
check "one path outside the list" 1 "$(run with-index)"
check "* stops at /" 1 "$(run deep)"
check "** crosses segments" 0 "$(run dig)"
check "** one segment" 0 "$(run dig1)"
check "** needs at least one segment" 1 "$(run digroot)"
check "anchored, no basename match" 1 "$(run base-name)"
check "deleted allowlisted path" 0 "$(run del)"
check "deleted path outside the list" 1 "$(run del-seed)"
git -C "$V" branch empty main
check "no changed path" 1 "$(run empty)"
check "unknown branch" 1 "$(run nope)"

# main moved on another allowlisted path after the branch point: merge-base diff, not two-dot
git -C "$V" checkout -q main; echo m >> "$V/projects/b/status.md"; git -C "$V" commit -qam moved; git -C "$V" push -q origin main
git -C "$V" fetch -q origin
check "main moved after the branch point" 0 "$(run only-status)"

# working copy and branch config have no effect; only origin's
git -C "$V" checkout -q main
printf '%s\n' '{"vault_auto_merge": ["INDEX.md"]}' > "$V/lore-config.json"
git -C "$V" commit -qam "local widen"
check "local main config ignored (INDEX.md)" 1 "$(bash -c '. "$1/claude/lore/hooks/lore-common.sh"; lore_vault_state_only "$2" idx; echo $?' _ "$REPO_ROOT" "$V" 2>/dev/null)"

mkenv '{"vault_auto_merge": ["projects/*/status.md"]}'
branch idx INDEX.md
git -C "$V" checkout -q idx
printf '%s\n' '{"vault_auto_merge": ["INDEX.md"]}' > "$V/lore-config.json"; git -C "$V" commit -qam "branch widen"
git -C "$V" checkout -q main
printf '%s\n' '{"vault_auto_merge": ["INDEX.md"]}' > "$V/lore-config.json"
check "working copy and branch config ignored" 1 "$(run idx)"

# no list: absent key, empty, malformed, not a list, no config file, no origin ref
for c in '{"projects": {}}' '{"vault_auto_merge": []}' '{"vault_auto_merge": ' '{"vault_auto_merge": "INDEX.md"}' '{"vault_auto_merge": {"a": "INDEX.md"}}' '{"vault_auto_merge": [1, null, true, ["INDEX.md"]]}' -; do
  mkenv "$c"; branch b1 INDEX.md
  check "no usable list: $c" 1 "$(run b1)"
done
mkenv '{"vault_auto_merge": [1, "INDEX.md", null]}'; branch b1 INDEX.md
check "non-string entries ignored" 0 "$(run b1)"
mkenv '{"vault_auto_merge": ["", "INDEX.md"]}'; branch b1 seed.md
check "empty entry matches nothing" 1 "$(run b1)"
mkenv '{"vault_auto_merge": ["INDEX.md"]}'; branch b1 INDEX.md
git -C "$V" update-ref -d refs/remotes/origin/main
check "no origin ref" 1 "$(run b1)"

# _lore_glob_path keeps the caller's set -f / set +f state (#710)
out="$(bash -c '. "$1/claude/lore/hooks/lore-common.sh"; set -f; _lore_glob_path "a/*/c" "a/b/c"; case $- in *f*) echo f;; *) echo nof;; esac' _ "$REPO_ROOT")"
check "set -f survives _lore_glob_path" f "$out"
out="$(bash -c '. "$1/claude/lore/hooks/lore-common.sh"; set +f; _lore_glob_path "a/*/c" "a/b/c"; case $- in *f*) echo f;; *) echo nof;; esac' _ "$REPO_ROOT")"
check "set +f survives _lore_glob_path" nof "$out"

# several ** segments against a 12-segment path stay fast (#710), match and non-match
P12="a/b/c/d/e/f/g/h/i/j/k/l"
out="$(bash -c '. "$1/claude/lore/hooks/lore-common.sh"; _lore_glob_path "**/c/**/h/**/l" "$2"; echo $?; _lore_glob_path "**/**/**/z" "$2"; echo $?' _ "$REPO_ROOT" "$P12" | tr '\n' ' ')"
check "three ** segments match and reject" "0 1 " "$out"
# Time only the two matcher calls, inside one bash process (the shell's own `time`,
# so no interpreter startup is counted); budget 100 ms.
ms="$(bash -c '. "$1/claude/lore/hooks/lore-common.sh"; TIMEFORMAT=%3R; time { _lore_glob_path "**/c/**/h/**/l" "$2"; _lore_glob_path "**/**/**/z" "$2"; }' _ "$REPO_ROOT" "$P12" 2>&1 >/dev/null | tail -n1 | tr -d '.' | sed 's/^0*//')"
case "$ms" in
  ''|*[!0-9]*) [ "$ms" = "" ] && ms=0 || ms="" ;;
esac
if [ -z "$ms" ]; then echo "skip: three ** segments timing (no usable timer output)"
elif [ "$ms" -lt 100 ]; then ok "three ** segments under 100 ms (${ms} ms for both)"
else bad "three ** segments too slow (${ms} ms)"; fi

# no jq on PATH
mkenv '{"vault_auto_merge": ["INDEX.md"]}'; branch b1 INDEX.md
mkdir -p "$TMP/nojq"; for t in git bash dirname cat sed grep tr; do ln -sf "$(command -v $t)" "$TMP/nojq/$t"; done
check "without jq" 1 "$(PATH="$TMP/nojq" run b1)"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
