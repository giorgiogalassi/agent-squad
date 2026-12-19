#!/usr/bin/env bash
# Tests `lore tidy` (#816) on a fixture vault and a mapped project repo, with a stub `gh`
# (no network): worktrees of merged/closed PRs are removed, dirty ones never, open/none kept;
# merges only for named, ready PRs; a second run changes nothing; no status/decisions/log writes.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-tidy TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
TIDY="$REPO_ROOT/lore/hooks/lore-tidy.sh"

# Stub gh. GHDIR/head-<branch>: "STATE oid" lines for `pr list --head`; GHDIR/open-<repo dir>.json:
# the open PRs; `pr merge` is only logged.
export GHDIR="$TMP/gh-data" GHLOG="$TMP/gh.log"; mkdir -p "$GHDIR" "$TMP/bin"; : > "$GHLOG"
cat > "$TMP/bin/gh" <<'GH'
#!/bin/sh
echo "$PWD: $*" >> "$GHLOG"
[ "$1 $2" = "pr merge" ] && exit 0
[ "$1 $2" = "pr list" ] || exit 1
shift 2
head=""; state=""
while [ $# -gt 0 ]; do
  case "$1" in --head) head="$2" ;; --state) state="$2" ;; esac; shift
done
if [ -n "$head" ]; then
  f="$GHDIR/head-$(printf %s "$head" | tr / _)"; [ -f "$f" ] && cat "$f"; exit 0
fi
cat "$GHDIR/open-$(basename "$PWD").json" 2>/dev/null || echo '[]'
GH
chmod +x "$TMP/bin/gh"
PATH="$TMP/bin:$PATH"

mkrepo() {  # mkrepo <dir>: repo with origin, one commit on main
  git init -q --bare -b main "$1.origin"
  git init -q -b main "$1"; git -C "$1" remote add origin "$1.origin"
  echo seed > "$1/seed.txt"; git -C "$1" add -A; git -C "$1" commit -qm init; git -C "$1" push -q origin main
}
mkwt() {  # mkwt <repo> <branch> <state or ->: worktree with a commit; PR state recorded for gh
  git -C "$1" worktree add -q -b "$2" "$1/.claude/worktrees/$(printf %s "$2" | tr / -)" main
  ( cd "$1/.claude/worktrees/$(printf %s "$2" | tr / -)" && echo "$2" > f.txt && git add f.txt && git commit -qm "$2" )
  [ "$3" = - ] || echo "$3 $(git -C "$1" rev-parse "$2")" > "$GHDIR/head-$(printf %s "$2" | tr / _)"
}

V="$TMP/vault"; P="$TMP/proj"; OUT="$TMP/out"; mkdir -p "$OUT"
mkrepo "$V"; mkrepo "$P"
printf '.claude/\n' > "$V/.gitignore"; printf '.claude/\n' > "$P/.gitignore"
git -C "$V" add .gitignore; git -C "$V" commit -qm ign; git -C "$P" add .gitignore; git -C "$P" commit -qm ign
printf '{"projects":{"%s":"proj"}}\n' "$P" > "$V/lore-config.json"; git -C "$V" add lore-config.json; git -C "$V" commit -qm cfg
mkdir -p "$V/projects/proj"; echo "status" > "$V/projects/proj/status.md"; echo "d" > "$V/projects/proj/decisions.md"; : > "$V/projects/proj/session.log"
git -C "$V" add -A; git -C "$V" commit -qm proj

mkwt "$V" lore/merged MERGED
mkwt "$V" lore/closed CLOSED
mkwt "$V" lore/dirty MERGED;   echo wip > "$V/.claude/worktrees/lore-dirty/wip.txt"
mkwt "$V" lore/open OPEN
mkwt "$V" lore/nopr -
mkwt "$P" feat/done MERGED
mkwt "$P" feat/dirty CLOSED;   echo wip >> "$P/.claude/worktrees/feat-dirty/f.txt"
# a settled branch without a worktree, and one with commits after its merged PR
git -C "$P" branch gone main; echo "MERGED $(git -C "$P" rev-parse gone)" > "$GHDIR/head-gone"
mkwt "$P" feat/ahead MERGED
( cd "$P/.claude/worktrees/feat-ahead" && echo more >> f.txt && git commit -qam more )

cat > "$GHDIR/open-vault.json" <<'J'
[{"number":11,"isDraft":false,"reviewDecision":"APPROVED","mergeable":"MERGEABLE","statusCheckRollup":[{"conclusion":"SUCCESS","status":"COMPLETED"}]},
 {"number":12,"isDraft":false,"reviewDecision":"","mergeable":"MERGEABLE","statusCheckRollup":[{"conclusion":"SUCCESS","status":"COMPLETED"}]}]
J
cat > "$GHDIR/open-proj.json" <<'J'
[{"number":21,"isDraft":false,"reviewDecision":"APPROVED","mergeable":"MERGEABLE","statusCheckRollup":[{"conclusion":"","status":"IN_PROGRESS"}]},
 {"number":22,"isDraft":false,"reviewDecision":"APPROVED","mergeable":"MERGEABLE","statusCheckRollup":[{"state":"SUCCESS"}]}]
J
echo untracked > "$V/stray.md"
ST="$(cd "$V/projects/proj" && cat status.md decisions.md session.log | cksum)"

run() { ( cd "$TMP" && bash "$TIDY" --vault "$V" "$@" 2>"$OUT/err" ); }

# 1. No merge named: PRs only listed; settled worktrees removed; dirty and unsettled kept.
R1="$(run)"; check "exit" 0 "$?"
has "ready PR listed" "TIDY_PR=vault|11|ready|" "$R1"
has "no review: waiting" "TIDY_PR=vault|12|waiting|review none" "$R1"
has "pending CI: waiting" "TIDY_PR=proj|21|waiting|ci pending" "$R1"
has "status context green: ready" "TIDY_PR=proj|22|ready|" "$R1"
check "nothing merged without a name" 0 "$(grep -c 'pr merge' "$GHLOG")"
has "merged worktree removed" "TIDY_WT=vault|lore/merged|MERGED|removed" "$R1"
has "closed worktree removed" "TIDY_WT=vault|lore/closed|CLOSED|removed" "$R1"
[ ! -d "$V/.claude/worktrees/lore-merged" ] && ok "merged dir gone" || bad "merged dir gone"
git -C "$V" rev-parse -q --verify refs/heads/lore/merged >/dev/null && bad "merged branch deleted" || ok "merged branch deleted"
has "dirty worktree kept (vault)" "TIDY_WT=vault|lore/dirty|MERGED|kept|uncommitted" "$R1"
[ -f "$V/.claude/worktrees/lore-dirty/wip.txt" ] && ok "dirty worktree intact (vault)" || bad "dirty worktree intact (vault)"
has "dirty worktree kept (project)" "TIDY_WT=proj|feat/dirty|CLOSED|kept|uncommitted" "$R1"
[ -d "$P/.claude/worktrees/feat-dirty" ] && ok "dirty worktree intact (project)" || bad "dirty worktree intact (project)"
has "open PR worktree kept" "TIDY_WT=vault|lore/open|OPEN|kept" "$R1"
has "no PR worktree kept" "TIDY_WT=vault|lore/nopr|NONE|kept" "$R1"
has "commits after merged PR kept" "TIDY_WT=proj|feat/ahead|AHEAD|kept" "$R1"
[ -d "$P/.claude/worktrees/feat-ahead" ] && ok "ahead worktree intact" || bad "ahead worktree intact"
has "project worktree removed" "TIDY_WT=proj|feat/done|MERGED|removed" "$R1"
has "worktree-less settled branch deleted" "TIDY_BRANCH=proj|gone|MERGED|deleted" "$R1"
has "vault uncommitted counted" "TIDY_UNCOMMITTED=vault|1" "$R1"
has "vault row" "TIDY_ROW=vault|1|1|2|1|2" "$R1"
has "project row" "TIDY_ROW=proj|1|1|2|0|2" "$R1"
check "no checkpoint writes" "$ST" "$(cd "$V/projects/proj" && cat status.md decisions.md session.log | cksum)"
check "vault history untouched by tidy" "" "$(git -C "$V" status --porcelain -- projects lore-config.json)"

# 2. Second run: nothing changes, same waiting rows.
R2="$(run)"
has "second run unchanged" "CHANGED=no" "$R2"
check "same waiting rows" "$(printf '%s\n' "$R1" | grep 'waiting|')" "$(printf '%s\n' "$R2" | grep 'waiting|')"
check "same rows" "$(printf '%s\n' "$R1" | grep TIDY_ROW | sed 's/|[0-9]*|\([0-9]*|[0-9]*\)$/|X|\1/')" "$(printf '%s\n' "$R2" | grep TIDY_ROW | sed 's/|[0-9]*|\([0-9]*|[0-9]*\)$/|X|\1/')"

# 3. Merges: only named and ready ones; never a waiting one.
R3="$(run --merge vault#11 --merge vault#12 --merge 22)"
has "named ready merged" "TIDY_MERGED=vault|11" "$R3"
has "bare number merged when unambiguous" "TIDY_MERGED=proj|22" "$R3"
check "two merges only" 2 "$(grep -c 'pr merge' "$GHLOG")"
has "named waiting PR not merged, needs you" "TIDY_NEEDS=vault|PR #12 named but not mergeable yet: review none" "$R3"
hasnt "never --admin or --force" "--admin" "$(cat "$GHLOG")"
hasnt "never force" "--force" "$(cat "$GHLOG")"
has "merge squash" "pr merge 11 --squash" "$(cat "$GHLOG")"

# 3b. A bare number ready in two repos is not merged, and the user is told why.
cp "$GHDIR/open-proj.json" "$GHDIR/open-proj.bak"
cat > "$GHDIR/open-proj.json" <<'J'
[{"number":11,"isDraft":false,"reviewDecision":"APPROVED","mergeable":"MERGEABLE","statusCheckRollup":[{"state":"SUCCESS"}]}]
J
M0="$(grep -c 'pr merge' "$GHLOG")"
R3B="$(run --merge 11)"
check "ambiguous bare number not merged" "$M0" "$(grep -c 'pr merge' "$GHLOG")"
has "ambiguous bare number: needs, names both" "TIDY_NEEDS=vault|PR #11: --merge 11 is ambiguous (ready in: vault#11, proj#11); use --merge <repo>#11" "$R3B"
hasnt "ambiguous bare number: no TIDY_MERGED" "TIDY_MERGED" "$R3B"
mv "$GHDIR/open-proj.bak" "$GHDIR/open-proj.json"

# 4. Usage and the running worktree.
run --bogus >/dev/null; check "usage exit" 2 "$?"
( cd "$V/.claude/worktrees/lore-open" && echo MERGED "$(git rev-parse HEAD)" > "$GHDIR/head-lore_open" \
  && bash "$TIDY" --vault "$V" 2>/dev/null ) > "$OUT/r4"
has "the running worktree is kept" "TIDY_WT=vault|lore/open|" "$(cat "$OUT/r4")"
hasnt "the running worktree is not removed" "lore/open|MERGED|removed" "$(cat "$OUT/r4")"

echo "Tests: $((PASS+FAIL)) | Passed: $PASS | Failed: $FAIL"
[ "$FAIL" = 0 ]
