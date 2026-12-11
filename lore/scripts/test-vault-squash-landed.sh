#!/usr/bin/env bash
# Tests #725: a session branch whose PR was squash-merged counts as landed (gh), a commit made
# after the merge is carried to the new branch, and a directory under .claude/worktrees/ that
# git does not list is never used. Fixture vault + bare origin, fake `gh` by merged head.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-vault-squash-landed TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/gh"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
SAFE_PATH="$PATH"

# Fake gh: `pr list --state merged` prints $GHMERGED (the merged PR's head oid); others print nothing.
cat > "$TMP/gh/gh" <<'GH'
#!/bin/sh
state=""
while [ $# -gt 0 ]; do [ "$1" = --state ] && state="$2"; shift; done
[ "$state" = merged ] && [ -n "${GHMERGED:-}" ] && echo "$GHMERGED"
exit 0
GH
chmod +x "$TMP/gh/gh"

D="$(date +%Y-%m-%d)"
mkenv() {  # mkenv <n>: PR-mode vault + origin, project p's session worktree holding one commit
  V="$TMP/$1/vault"; mkdir -p "$V"
  git init -q --bare -b main "$TMP/$1/origin.git"
  git -C "$V" init -q -b main; git -C "$V" remote add origin "$TMP/$1/origin.git"
  printf '{"vault_main": "pr"}\n' > "$V/lore-config.json"
  mkdir -p "$V/projects/p"; echo seed > "$V/projects/p/seed.md"
  git -C "$V" add -A; git -C "$V" commit -qm init; git -C "$V" push -q origin main
  W="$V/.claude/worktrees/lore-p-$D"
  git -C "$V" worktree add -q -b "lore/p-$D" "$W" main
  ( cd "$W" && echo one > projects/p/one.md && git add -A && git commit -qm one )
  GHMERGED="$(git -C "$V" rev-parse "lore/p-$D")"; export GHMERGED
}
squash() {  # squash the session branch into origin's main as a new commit (different SHA)
  local c="$TMP/sq$$"; rm -rf "$c"; git clone -q "$TMP/$1/origin.git" "$c"
  ( cd "$c" && cp "$V/.claude/worktrees/lore-p-$D/projects/p/one.md" projects/p/ && git add -A && git commit -qm "lore: squash (#1)" && git push -q origin main )
  rm -rf "$c"; git -C "$V" fetch -q origin
}
L() {  # L <gh:0|1> <fn> [args]: run a lore-common function against $V
  local pth="$SAFE_PATH"; [ "$1" = 1 ] && pth="$TMP/gh:$SAFE_PATH"; local fn="$2"; shift 2
  PATH="$pth" bash -c '. "$1/lore-common.sh" 2>/dev/null; lore_public_name() { printf p; }; lore_vault_level() { :; }; fn="$2"; shift 2; "$fn" "$@"' _ "$REPO_ROOT/lore/hooks" "$fn" "$@" 2>"$TMP/err"
}

# 1. Squash-merged, no later commit: the next commit starts a new branch from main, no conflict.
mkenv sq; squash sq
echo two > "$V/projects/p/two.md"
L 1 lore_vault_commit "$V" p "[lore] two" projects/p/two.md; rc=$?
NW="$V/.claude/worktrees/lore-p-$D-2"
check "squash-merged: commit exits 0" 0 "$rc"
check "squash-merged: second commit on the -2 branch" "[lore] two" "$(git -C "$NW" log -1 --format=%s 2>/dev/null)"
check "squash-merged: new branch is one commit above main" "1" "$(git -C "$V" rev-list --count origin/main..lore/p-$D-2)"
git -C "$V" merge-base --is-ancestor origin/main "lore/p-$D-2" && ok "squash-merged: based on main" || bad "squash-merged: not based on main"
git -C "$V" push -q origin "lore/p-$D-2:refs/heads/probe" && ok "squash-merged: pushes" || bad "squash-merged: push failed"
mc="$TMP/mc"; git clone -q "$TMP/sq/origin.git" "$mc"
check "squash-merged: PR would merge cleanly" "0" "$(cd "$mc" && git fetch -q origin probe && git merge -q --no-edit FETCH_HEAD >/dev/null 2>&1; echo $?)"

# Without gh the squash is still caught by the file comparison (every file equals main's).
mkenv nogh; squash nogh
check "no gh: squash-merged branch (same files) skipped" "$V/.claude/worktrees/lore-p-$D-2" "$(L 0 lore_vault_wt "$V" p)"

# 2. A commit made after the merge is carried, not lost; the old branch is dropped.
mkenv post; squash post
( cd "$W" && echo late > projects/p/late.md && git add -A && git commit -qm late )
LATE="$(git -C "$W" rev-parse HEAD)"
o="$(L 1 lore_vault_wt "$V" p)"
check "post-merge commit: new branch used" "$V/.claude/worktrees/lore-p-$D-2" "$o"
check "post-merge commit: carried to the new branch" "late" "$(git -C "$o" log -1 --format=%s)"
check "post-merge commit: one commit above main" "1" "$(git -C "$V" rev-list --count origin/main..lore/p-$D-2)"
[ -f "$o/projects/p/late.md" ] && [ -f "$o/projects/p/one.md" ] && ok "post-merge commit: files present" || bad "post-merge commit: files missing"
git -C "$V" show-ref -q --verify "refs/heads/lore/p-$D" && bad "post-merge commit: old branch kept" || ok "post-merge commit: old branch dropped"
git -C "$V" cat-file -e "$LATE" 2>/dev/null && ok "post-merge commit: object still present" || bad "post-merge commit: object gone"

# finish: a post-merge branch is not pushed (it would conflict) and not dropped.
mkenv fin; squash fin
( cd "$W" && echo late > projects/p/late.md && git add -A && git commit -qm late )
L 1 lore_vault_finish "$V"
git -C "$V" show-ref -q --verify "refs/remotes/origin/lore/p-$D" && bad "finish: post-merge branch pushed" || ok "finish: post-merge branch not pushed"
[ -d "$W" ] && git -C "$V" show-ref -q --verify "refs/heads/lore/p-$D" && ok "finish: post-merge branch kept" || bad "finish: post-merge branch dropped"

# A conflicting carry leaves both sides in place and exits 10.
mkenv conf; squash conf
( cd "$W" && echo mine > projects/p/one.md && git add -A && git commit -qm edit )
cl="$TMP/cl"; git clone -q "$TMP/conf/origin.git" "$cl"
( cd "$cl" && echo theirs > projects/p/one.md && git add -A && git commit -qm theirs && git push -q origin main ); git -C "$V" fetch -q origin
L 1 lore_vault_wt "$V" p >/dev/null; rc=$?
check "conflicting carry: exit 10" 10 "$rc"
[ -d "$W" ] && git -C "$V" show-ref -q --verify "refs/heads/lore/p-$D" && ok "conflicting carry: old branch kept" || bad "conflicting carry: old branch lost"
check "conflicting carry: new worktree clean" "" "$(git -C "$V/.claude/worktrees/lore-p-$D-2" status --porcelain 2>/dev/null)"

# 3. A directory under .claude/worktrees/ that git does not list is never chosen.
mkenv stale; git -C "$V" worktree remove --force "$W"
git -C "$V" branch -D "lore/p-$D" >/dev/null 2>&1
mkdir -p "$W/projects/p/.squad"; echo x > "$W/projects/p/status.md"
check "stale dir: not listed as a session worktree" "" "$(L 0 lore_vault_wt_existing "$V" p)"
o="$(L 0 lore_vault_wt "$V" p)"
check "stale dir: a fresh worktree is created beside it" "$V/.claude/worktrees/lore-p-$D-2" "$o"
git -C "$V" worktree list --porcelain | grep -qF "worktree $(cd "$o" && pwd -P)" && ok "stale dir: new one is registered" || bad "stale dir: new one not registered"
check "stale dir: reader root is the registered worktree" "$o" "$(L 0 lore_vault_rroot "$V" p)"

# path-resolve: SQUAD_DIR never points into a leftover directory.
R="$TMP/proj"; mkdir -p "$R"; git -C "$R" init -q -b main
RP="$(cd "$R" && pwd -P)"
if command -v jq >/dev/null 2>&1; then
  jq -n --arg r "$RP" '{projects:{($r):"p"},vault_main:"pr"}' > "$V/lore-config.json"
  mkdir -p "$V/projects/p/.squad"
  git -C "$V" add -A; git -C "$V" commit -qm map
  rm -rf "$o"; git -C "$V" worktree prune
  SD="$(cd "$R" && SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/path-resolve.sh" 2>/dev/null | sed -n 's/^SQUAD_DIR=//p')"
  check "path-resolve: leftover directory ignored" "$V/projects/p/.squad" "$SD"
fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
