#!/usr/bin/env bash
# Tests lore/hooks/lore (#422): the lore dispatcher and its single vault
# committer, plus lint check 13 (nobody else commits to the vault).
# Plain bash 3.2; fixture vaults only.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-commit TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off
LORE="$REPO_ROOT/lore/hooks/lore"
[ -f "$LORE" ] || { bad "lore/hooks/lore exists"; echo "$PASS passed, $FAIL failed"; exit 1; }

mkvault() {  # mkvault <dir>
  mkdir -p "$1/projects/p"
  git -C "$1" init -q
  git -C "$1" config user.name t; git -C "$1" config user.email t@t
  echo seed > "$1/seed.md"; git -C "$1" add -A; git -C "$1" commit -qm init
}

# version verb
out="$(bash "$LORE" version)"; rc=$?
check "version exits 0" 0 "$rc"
has "version emits VERSION" "VERSION=" "$out"
bash "$LORE" nope >/dev/null 2>&1; check "unknown verb exits 2" 2 "$?"
bash "$LORE" commit --vault "$TMP" >/dev/null 2>&1; check "commit without paths exits 2" 2 "$?"

# plain commit
V="$TMP/v1"; mkvault "$V"
echo one > "$V/projects/p/a.md"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] test a" --paths projects/p/a.md 2>&1)"; rc=$?
check "commit exits 0" 0 "$rc"
has "commit emits applied" "OUTCOME=applied" "$out"
check "commit subject" "[lore] test a" "$(git -C "$V" log -1 --format=%s)"
check "lock released" "no" "$([ -e "$V/.git/lore.lock" ] && echo yes || echo no)"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] again" --paths projects/p/a.md 2>&1)"
has "nothing to commit is unchanged" "OUTCOME=unchanged" "$out"

# two commits started together
V="$TMP/v2"; mkvault "$V"
echo a > "$V/projects/p/a.md"; echo b > "$V/projects/p/b.md"
bash "$LORE" commit --vault "$V" --project p --message "[lore] A" --paths projects/p/a.md >/dev/null 2>"$TMP/e1" &
P1=$!
bash "$LORE" commit --vault "$V" --project p --message "[lore] B" --paths projects/p/b.md >/dev/null 2>"$TMP/e2" &
P2=$!
wait $P1; r1=$?; wait $P2; r2=$?
check "concurrent commits both exit 0" "0 0" "$r1 $r2"
check "both paths committed" "" "$(git -C "$V" status --porcelain)"
check "two commits on top of init" 3 "$(git -C "$V" rev-list --count HEAD)"
check "no index.lock error" 0 "$(cat "$TMP/e1" "$TMP/e2" | grep -c 'index.lock')"

# stale lock: dead pid
V="$TMP/v3"; mkvault "$V"
echo x > "$V/projects/p/a.md"
mkdir "$V/.git/lore.lock"
printf 'PID=999999\nAT=%s\n' "$(date +%s)" > "$V/.git/lore.lock/owner"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] stale" --paths projects/p/a.md 2>"$TMP/err")"; rc=$?
check "dead-pid lock: exit 0" 0 "$rc"
has "dead-pid lock: stderr notice" "stale" "$(cat "$TMP/err")"
check "dead-pid lock: committed" "[lore] stale" "$(git -C "$V" log -1 --format=%s)"

# stale lock: live pid but older than 10 minutes
V="$TMP/v4"; mkvault "$V"
echo x > "$V/projects/p/a.md"
sleep 30 & HOLDER=$!
mkdir "$V/.git/lore.lock"
printf 'PID=%s\nAT=%s\n' "$HOLDER" "$(( $(date +%s) - 700 ))" > "$V/.git/lore.lock/owner"
bash "$LORE" commit --vault "$V" --project p --message "[lore] old" --paths projects/p/a.md >/dev/null 2>"$TMP/err"; rc=$?
check "old lock: exit 0" 0 "$rc"
has "old lock: stderr notice" "stale" "$(cat "$TMP/err")"
check "old lock: committed" "[lore] old" "$(git -C "$V" log -1 --format=%s)"

# live lock under 10 minutes: bounded wait, exit 20, nothing committed
V="$TMP/v5"; mkvault "$V"
echo x > "$V/projects/p/a.md"
mkdir "$V/.git/lore.lock"
printf 'PID=%s\nAT=%s\n' "$HOLDER" "$(date +%s)" > "$V/.git/lore.lock/owner"
LORE_LOCK_WAIT=2 bash "$LORE" commit --vault "$V" --project p --message "[lore] blocked" --paths projects/p/a.md >/dev/null 2>"$TMP/err"; rc=$?
check "live lock: exit 20" 20 "$rc"
check "live lock: not committed" "init" "$(git -C "$V" log -1 --format=%s)"
check "live lock: lock kept" yes "$([ -d "$V/.git/lore.lock" ] && echo yes || echo no)"
kill "$HOLDER" 2>/dev/null

# ownerless lock (holder between mkdir and writing owner): not stale while fresh
V="$TMP/v6"; mkvault "$V"
echo x > "$V/projects/p/a.md"
mkdir "$V/.git/lore.lock"
LORE_LOCK_WAIT=2 bash "$LORE" commit --vault "$V" --project p --message "[lore] fresh" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "fresh ownerless lock: exit 20" 20 "$rc"
check "fresh ownerless lock: kept" yes "$([ -d "$V/.git/lore.lock" ] && echo yes || echo no)"
touch -t 202001010000 "$V/.git/lore.lock"
bash "$LORE" commit --vault "$V" --project p --message "[lore] old ownerless" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "old ownerless lock: broken, exit 0" 0 "$rc"
check "old ownerless lock: committed" "[lore] old ownerless" "$(git -C "$V" log -1 --format=%s)"

# break race: a waiter that observed a stale lock must not remove a fresh live lock swapped in meanwhile
V="$TMP/v7"; mkvault "$V"
echo x > "$V/projects/p/a.md"
sleep 30 & HOLDER2=$!
mkdir "$V/.git/lore.lock"
printf 'PID=999999\nAT=%s\n' "$(date +%s)" > "$V/.git/lore.lock/owner"
LORE_TEST_BREAK_DELAY=3 LORE_LOCK_WAIT=1 bash "$LORE" commit --vault "$V" --project p --message "[lore] race" --paths projects/p/a.md >/dev/null 2>"$TMP/err" &
WP=$!
sleep 1
rm -rf "$V/.git/lore.lock"; mkdir "$V/.git/lore.lock"
printf 'PID=%s\nAT=%s\n' "$HOLDER2" "$(date +%s)" > "$V/.git/lore.lock/owner"
wait $WP; rc=$?
check "break race: waiter times out (exit 20)" 20 "$rc"
check "break race: live holder's lock intact" "PID=$HOLDER2" "$(sed -n 1p "$V/.git/lore.lock/owner" 2>/dev/null)"
check "break race: not committed" "init" "$(git -C "$V" log -1 --format=%s)"
kill "$HOLDER2" 2>/dev/null

# restore gap: a lock created right before the restore act survives. The gate sits
# between any check and the act (ln, or mv for a legacy dir), so a check-then-move
# restore would overwrite the new lock here and fail this test (verified by swapping ln for mv).
V="$TMP/v7b"; mkvault "$V"
echo x > "$V/projects/p/a.md"
sleep 30 & HOLDER4=$!
printf 'PID=999999\nAT=%s\n' "$(date +%s)" > "$V/.git/lore.lock"
G="$TMP/v7b.gate"
LORE_TEST_BREAK_DELAY=2 LORE_TEST_RESTORE_GATE="$G" LORE_LOCK_WAIT=1 bash "$LORE" commit --vault "$V" --project p --message "[lore] gap" --paths projects/p/a.md >/dev/null 2>"$TMP/err" &
WP=$!
sleep 1
rm -f "$V/.git/lore.lock"; printf 'PID=999998\nAT=%s\n' "$(date +%s)" > "$V/.git/lore.lock"
n=0; while [ "$n" -lt 150 ] && [ ! -e "$G.reached" ]; do sleep 0.1; n=$((n+1)); done
rm -f "$V/.git/lore.lock"
printf 'PID=%s\nAT=%s\n' "$HOLDER4" "$(date +%s)" > "$V/.git/lore.lock"
: > "$G.go"
wait $WP; rc=$?
check "restore gap: waiter times out (exit 20)" 20 "$rc"
check "restore gap: lock created in the gap intact" "PID=$HOLDER4" "$(sed -n 1p "$V/.git/lore.lock" 2>/dev/null)"
kill "$HOLDER4" 2>/dev/null

# one lock for every checkout of the vault (linked worktree)
V="$TMP/v8"; mkvault "$V"
# the worktree sits on the default branch (a direct-mode vault refuses other branches, #422)
dflt="$(git -C "$V" symbolic-ref --short HEAD)"; git -C "$V" switch -qc side
git -C "$V" worktree add -q "$TMP/v8wt" "$dflt"
mkdir -p "$TMP/v8wt/projects/p"; echo x > "$TMP/v8wt/projects/p/a.md"
mkdir "$V/.git/lore.lock"
sleep 30 & HOLDER3=$!
printf 'PID=%s\nAT=%s\n' "$HOLDER3" "$(date +%s)" > "$V/.git/lore.lock/owner"
LORE_LOCK_WAIT=1 bash "$LORE" commit --vault "$TMP/v8wt" --project p --message "[lore] wt" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "linked worktree shares the main lock (exit 20)" 20 "$rc"
kill "$HOLDER3" 2>/dev/null; rm -rf "$V/.git/lore.lock"
bash "$LORE" commit --vault "$TMP/v8wt" --project p --message "[lore] wt" --paths projects/p/a.md >/dev/null 2>&1
check "linked worktree commits when free" "[lore] wt" "$(git -C "$TMP/v8wt" log -1 --format=%s)"
check "linked worktree leaves no lock in its own git dir" 0 "$(ls "$V/.git/worktrees/v8wt" | grep -c lore.lock)"

# release only our own lock
V="$TMP/v9"; mkvault "$V"
echo x > "$V/projects/p/a.md"
LORE_TEST_RELEASE_SWAP=1 bash "$LORE" commit --vault "$V" --project p --message "[lore] rel" --paths projects/p/a.md >/dev/null 2>&1
check "release keeps a newer holder's lock" "PID=424242" "$(sed -n 1p "$V/.git/lore.lock" 2>/dev/null)"

# lock is a file taken with O_EXCL (#719); legacy directory locks are still honoured
# lock file: dead pid is broken
V="$TMP/v10"; mkvault "$V"
echo x > "$V/projects/p/a.md"
printf 'PID=999999\nAT=%s\n' "$(date +%s)" > "$V/.git/lore.lock"
bash "$LORE" commit --vault "$V" --project p --message "[lore] file stale" --paths projects/p/a.md >/dev/null 2>"$TMP/err"; rc=$?
check "old lock file (dead pid): exit 0" 0 "$rc"
has "old lock file: stderr notice" "stale" "$(cat "$TMP/err")"
check "old lock file: committed" "[lore] file stale" "$(git -C "$V" log -1 --format=%s)"
check "old lock file: lock released" no "$([ -e "$V/.git/lore.lock" ] && echo yes || echo no)"

# lock file: live holder blocks, file kept
V="$TMP/v11"; mkvault "$V"
echo x > "$V/projects/p/a.md"
sleep 30 & HOLDER4=$!
printf 'PID=%s\nAT=%s\n' "$HOLDER4" "$(date +%s)" > "$V/.git/lore.lock"
LORE_LOCK_WAIT=2 bash "$LORE" commit --vault "$V" --project p --message "[lore] busy" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "live lock file: exit 20" 20 "$rc"
check "live lock file: kept as a file" yes "$([ -f "$V/.git/lore.lock" ] && echo yes || echo no)"
kill "$HOLDER4" 2>/dev/null

# lock file: empty (holder between create and write) is kept while fresh, broken once old
V="$TMP/v12"; mkvault "$V"
echo x > "$V/projects/p/a.md"
: > "$V/.git/lore.lock"
LORE_LOCK_WAIT=2 bash "$LORE" commit --vault "$V" --project p --message "[lore] fresh empty" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "fresh empty lock file: exit 20" 20 "$rc"
touch -t 202001010000 "$V/.git/lore.lock"
bash "$LORE" commit --vault "$V" --project p --message "[lore] old empty" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "old empty lock file: broken, exit 0" 0 "$rc"
check "old empty lock file: committed" "[lore] old empty" "$(git -C "$V" log -1 --format=%s)"

# legacy lock directory: stale owner is broken
V="$TMP/v13"; mkvault "$V"
echo x > "$V/projects/p/a.md"
mkdir "$V/.git/lore.lock"
printf 'PID=999999\nAT=%s\n' "$(date +%s)" > "$V/.git/lore.lock/owner"
bash "$LORE" commit --vault "$V" --project p --message "[lore] legacy stale" --paths projects/p/a.md >/dev/null 2>"$TMP/err"; rc=$?
check "legacy lock dir (dead pid): exit 0" 0 "$rc"
has "legacy lock dir: stderr notice" "stale" "$(cat "$TMP/err")"
check "legacy lock dir: committed" "[lore] legacy stale" "$(git -C "$V" log -1 --format=%s)"
check "legacy lock dir: lock released" no "$([ -e "$V/.git/lore.lock" ] && echo yes || echo no)"

# legacy lock directory: old ownerless is broken
V="$TMP/v14"; mkvault "$V"
echo x > "$V/projects/p/a.md"
mkdir "$V/.git/lore.lock"; touch -t 202001010000 "$V/.git/lore.lock"
bash "$LORE" commit --vault "$V" --project p --message "[lore] legacy ownerless" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "legacy old ownerless lock dir: broken, exit 0" 0 "$rc"
check "legacy old ownerless lock dir: committed" "[lore] legacy ownerless" "$(git -C "$V" log -1 --format=%s)"

# many concurrent commits: the exclusive lock admits one at a time
V="$TMP/v15"; mkvault "$V"
for i in 1 2 3 4 5 6; do echo "$i" > "$V/projects/p/f$i.md"; done
for i in 1 2 3 4 5 6; do
  bash "$LORE" commit --vault "$V" --project p --message "[lore] N$i" --paths "projects/p/f$i.md" >/dev/null 2>"$TMP/n$i" &
done
wait
check "six concurrent commits all landed" 7 "$(git -C "$V" rev-list --count HEAD)"
check "six concurrent commits: clean tree" "" "$(git -C "$V" status --porcelain)"

# writers commit through lore: no direct commit in the scripts
for s in lore-decide lore-map vault-check batch-audit lore-journal-pointer vault-pr; do
  sf="$REPO_ROOT/lore/hooks/$s.sh"; [ -f "$sf" ] || sf="$REPO_ROOT/claude/hooks/$s.sh"
  n="$(grep -v '^[[:space:]]*#' "$sf" | grep -cE 'lore_vault_commit|git .*(commit|push)')"
  check "$s.sh has no direct vault commit" 0 "$n"
  has "$s.sh calls lore commit" "lore" "$(grep -E 'lore" commit|LORE.* commit|squad_lore commit' "$sf" | head -1)"
done

# lint check 13
fixture() {
  mkdir -p "$1/scripts"
  cp -R "$REPO_ROOT/claude" "$1/claude"
  cp "$REPO_ROOT/scripts/lint-allowlist-1b.txt" "$REPO_ROOT/scripts/test-squad-labels.sh" "$REPO_ROOT/scripts/test-squad-readiness.sh" "$1/scripts/"
  cp -R "$REPO_ROOT/scripts/lib" "$1/scripts/lib"
  cp "$REPO_ROOT"/*.md "$1/" 2>/dev/null
  return 0
}
c13() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 13/,/== summary/p'; }
fixture "$TMP/l1"
c13 "$TMP/l1" | grep -q '\[FAIL\]' && bad "pristine copy passes check 13" || ok "pristine copy passes check 13"
c13 "$TMP/l1" | grep -q '== 13' && ok "check 13 exists" || bad "check 13 exists"
fixture "$TMP/l2"
printf '#!/usr/bin/env bash\ngit -C "$VAULT" commit -q -m x -- f\n' > "$TMP/l2/claude/hooks/rogue.sh"
c13 "$TMP/l2" | grep -q 'rogue.sh' && ok "git commit against the vault is reported" || bad "git commit against the vault is reported"
bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$TMP/l2" >/dev/null 2>&1 && bad "rogue committer exits non-zero" || ok "rogue committer exits non-zero"
fixture "$TMP/l3"
printf '#!/usr/bin/env bash\nsquad_vault_commit "$V" p msg f\n' > "$TMP/l3/claude/hooks/rogue2.sh"
c13 "$TMP/l3" | grep -q 'rogue2.sh' && ok "squad_vault_commit caller is reported" || bad "squad_vault_commit caller is reported"

# vault checkout on another session's branch (#422): never commit there
D="$(date +%Y-%m-%d)"
mkvault_pr() {  # mkvault_pr <dir> <branch-to-checkout>
  mkvault "$1"; git -C "$1" branch -M main
  printf '{"vault_main": "pr"}\n' > "$1/lore-config.json"
  git -C "$1" add -A; git -C "$1" commit -qm cfg
  echo base > "$1/projects/p/progress.txt"; git -C "$1" add -A; git -C "$1" commit -qm prog
  git -C "$1" switch -qc "$2"
}
V="$TMP/o1"; mkvault_pr "$V" lore/other-2026-11-03
other="$(git -C "$V" rev-parse HEAD)"
echo "other session wip" >> "$V/projects/p/progress.txt"       # dirty, written in the checkout
cp "$V/projects/p/progress.txt" "$TMP/o1.before"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] off main" --paths projects/p/progress.txt 2>"$TMP/err")"; rc=$?
check "off-main PR vault: checkout-written path exits 10" 10 "$rc"
has "off-main PR vault: reason names branch and default" "lore/other-2026-11-03, not main" "$(cat "$TMP/err")"
cmp -s "$TMP/o1.before" "$V/projects/p/progress.txt" && ok "off-main PR vault: checkout file byte-identical" || bad "off-main PR vault: checkout file changed"
check "off-main PR vault: other branch unchanged" "$other" "$(git -C "$V" rev-parse lore/other-2026-11-03)"
check "off-main PR vault: no session branch commit" "" "$(git -C "$V" log --oneline main..lore/p-$D 2>/dev/null)"
check "off-main PR vault: still on the other branch" "lore/other-2026-11-03" "$(git -C "$V" symbolic-ref --short HEAD)"

V="$TMP/o2"; mkvault "$V"; git -C "$V" branch -M main
printf '{"vault_main": "direct"}\n' > "$V/lore-config.json"; git -C "$V" add -A; git -C "$V" commit -qm cfg
git -C "$V" switch -qc feature/x; head1="$(git -C "$V" rev-parse HEAD)"
echo x > "$V/projects/p/a.md"
bash "$LORE" commit --vault "$V" --project p --message "[lore] no" --paths projects/p/a.md >/dev/null 2>"$TMP/err"; rc=$?
check "off-main direct vault: exit 10" 10 "$rc"
has "off-main direct vault: reason names the branch" "feature/x" "$(cat "$TMP/err")"
check "off-main direct vault: no commit on the branch" "$head1" "$(git -C "$V" rev-parse HEAD)"
check "off-main direct vault: no lore branch" "" "$(git -C "$V" branch --list 'lore/*')"

# detect via pre-push hook evaluates the default branch, not the current one
V="$TMP/o3"; mkvault "$V"; git -C "$V" branch -M main
printf '#!/bin/sh\nwhile read l s r t; do [ "$r" = refs/heads/main ] && exit 1; done\nexit 0\n' > "$V/.git/hooks/pre-push"; chmod +x "$V/.git/hooks/pre-push"
git -C "$V" switch -qc lore/other-2026-11-03
echo x > "$V/projects/p/a.md"
bash "$LORE" commit --vault "$V" --project p --message "[lore] detect" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "off-main detected PR vault: checkout-written path exits 10" 10 "$rc"
check "off-main detected PR vault: other branch untouched" "init" "$(git -C "$V" log -1 --format=%s lore/other-2026-11-03)"
check "off-main detected PR vault: no session branch" "" "$(git -C "$V" branch --list "lore/p-*")"

# on main: unchanged (PR mode commits on the session branch, direct on main)
V="$TMP/o4"; mkvault_pr "$V" main-tmp; git -C "$V" switch -q main
echo y >> "$V/projects/p/progress.txt"
bash "$LORE" commit --vault "$V" --project p --message "[lore] on main pr" --paths projects/p/progress.txt >/dev/null 2>&1
check "on main PR vault: session branch commit" "[lore] on main pr" "$(git -C "$V" log -1 --format=%s "lore/p-$D")"
check "on main PR vault: main untouched" "prog" "$(git -C "$V" log -1 --format=%s main)"
V="$TMP/o5"; mkvault "$V"; git -C "$V" branch -M main
echo y > "$V/projects/p/a.md"
bash "$LORE" commit --vault "$V" --project p --message "[lore] on main direct" --paths projects/p/a.md >/dev/null 2>&1
check "on main direct vault: commit on main" "[lore] on main direct" "$(git -C "$V" log -1 --format=%s main)"

# dirty checkout off main: the other session's edit survives and is not committed (#422)
V="$TMP/o6"; mkvault_pr "$V" lore/other-2026-11-03
echo "other wip" >> "$V/projects/p/progress.txt"        # other session's uncommitted edit
mkdir -p "$V/.claude/worktrees"
wt="$(. "$REPO_ROOT/lore/hooks/lore-common.sh"; lore_vault_wroot "$V" p)"
echo "ours" >> "$wt/projects/p/progress.txt"
bash "$LORE" commit --vault "$V" --project p --message "[lore] dirty" --paths projects/p/progress.txt >/dev/null 2>&1
check "dirty off-main: other session's edit survives" "other wip" "$(tail -1 "$V/projects/p/progress.txt")"
check "dirty off-main: their edit not in our commit" 0 "$(git -C "$V" show "lore/p-$D:projects/p/progress.txt" | grep -c 'other wip')"
check "dirty off-main: our edit committed" "ours" "$(git -C "$V" show "lore/p-$D:projects/p/progress.txt" | tail -1)"

# a vault whose default branch is not main/master still commits there (origin/HEAD)
V="$TMP/o7"; mkvault "$V"; git -C "$V" branch -M trunk
git init -q --bare -b trunk "$TMP/o7-origin.git"; git -C "$V" remote add origin "$TMP/o7-origin.git"
git -C "$V" push -q -u origin trunk 2>/dev/null; git -C "$V" remote set-head origin trunk >/dev/null 2>&1
echo y > "$V/projects/p/a.md"
bash "$LORE" commit --vault "$V" --project p --message "[lore] on trunk" --paths projects/p/a.md >/dev/null 2>&1; rc=$?
check "trunk default: exit 0" 0 "$rc"
check "trunk default: commit on trunk" "[lore] on trunk" "$(git -C "$V" log -1 --format=%s trunk)"

# session worktree passed as --vault (#586): resolves to the main checkout
V="$TMP/s1"; mkvault_pr "$V" main-tmp; git -C "$V" switch -q main
wt="$(. "$REPO_ROOT/lore/hooks/lore-common.sh"; lore_vault_wroot "$V" p)"
echo "sess" >> "$wt/projects/p/progress.txt"
out="$(bash "$LORE" commit --vault "$wt" --project p --message "[lore] via wt" --paths projects/p/progress.txt 2>&1)"; rc=$?
check "session worktree as --vault: exit 0" 0 "$rc"
has "session worktree as --vault: applied" "OUTCOME=applied" "$out"
check "session worktree as --vault: commit on session branch" "[lore] via wt" "$(git -C "$V" log -1 --format=%s "lore/p-$D")"
V="$TMP/s2"; mkvault_pr "$V" main-tmp; git -C "$V" switch -q main
wt="$(. "$REPO_ROOT/lore/hooks/lore-common.sh"; lore_vault_wroot "$V" p)"
echo "sess" >> "$wt/projects/p/progress.txt"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] no vault" --paths projects/p/progress.txt 2>&1)"
has "main checkout as --vault: applied (regression)" "OUTCOME=applied" "$out"
check "main checkout as --vault: commit on session branch" "[lore] no vault" "$(git -C "$V" log -1 --format=%s "lore/p-$D")"
# refusal messages name the real mode
V="$TMP/s3"; mkvault_pr "$V" lore/other-2026-11-03
echo w >> "$V/projects/p/progress.txt"
bash "$LORE" commit --vault "$V" --project p --paths projects/p/progress.txt >/dev/null 2>"$TMP/err.pr"
has "PR mode refusal names PR mode" "PR mode" "$(cat "$TMP/err.pr")"
case "$(cat "$TMP/err.pr")" in *"direct mode"*) bad "PR mode refusal has no direct mode text" ;; *) ok "PR mode refusal has no direct mode text" ;; esac
V="$TMP/s4"; mkvault "$V"; git -C "$V" branch -M main
printf '{"vault_main": "direct"}\n' > "$V/lore-config.json"; git -C "$V" add -A; git -C "$V" commit -qm cfg
git -C "$V" switch -qc feature/x; echo x > "$V/projects/p/a.md"
bash "$LORE" commit --vault "$V" --project p --paths projects/p/a.md >/dev/null 2>"$TMP/err.d"
has "direct mode refusal names direct mode" "direct mode" "$(cat "$TMP/err.d")"

# --- stranded vault writes (#705): empty branches stay open, landed worktrees are carried ---
. "$REPO_ROOT/lore/hooks/lore-common.sh"
export LORE_NO_POST_PUSH=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
BR="lore/p-$D"
mkorigin() {  # mkorigin <name>: PR-mode vault with a bare origin and projects/p/status.md
  local v="$TMP/$1"
  mkvault "$v"; git -C "$v" branch -M main
  printf '{"vault_main": "pr"}\n' > "$v/lore-config.json"; echo v0 > "$v/projects/p/status.md"
  git -C "$v" add -A; git -C "$v" commit -qm cfg
  git init -q --bare -b main "$TMP/$1.git"; git -C "$v" remote add origin "$TMP/$1.git"
  git -C "$v" push -q -u origin main 2>/dev/null; git -C "$v" remote set-head origin main >/dev/null 2>&1
}
origin_moves() {  # origin_moves <name> <file> <content>: another commit lands on origin/main
  rm -rf "$TMP/$1.clone"; git clone -q "$TMP/$1.git" "$TMP/$1.clone" 2>/dev/null
  git -C "$TMP/$1.clone" config user.name t; git -C "$TMP/$1.clone" config user.email t@t
  mkdir -p "$(dirname "$TMP/$1.clone/$2")"; echo "$3" > "$TMP/$1.clone/$2"
  git -C "$TMP/$1.clone" add -A; git -C "$TMP/$1.clone" commit -qm "land $2"
  git -C "$TMP/$1.clone" push -q origin main 2>/dev/null; git -C "$TMP/$1" fetch -q origin
}

# 1. an empty session branch is never landed, whatever main does
mkorigin zs1; V="$TMP/zs1"
W1="$(lore_vault_wt "$V" p)"
check "empty branch: start recorded" "$(git -C "$V" rev-parse "$BR")" "$(git -C "$V" config --get "branch.$BR.loreStart")"
origin_moves zs1 projects/p/other.md x
lore_vault_landed "$V" "$BR"; check "empty branch: not landed after main moved" 1 "$?"
check "empty branch: lore_vault_wt reuses it" "$W1" "$(lore_vault_wt "$V" p 2>/dev/null)"
git -C "$V" config --unset "branch.$BR.loreStart"
lore_vault_landed "$V" "$BR"; check "no recorded start: old behaviour (landed)" 0 "$?"

# landed (squash-merged) session worktree with an uncommitted edit
landed_setup() {  # landed_setup <name>: A holds a landed commit (v1) and an uncommitted v2
  mkorigin "$1"; local v="$TMP/$1" a
  a="$(lore_vault_wt "$v" p)"; echo v1 > "$a/projects/p/status.md"
  git -C "$a" add -A; git -C "$a" commit -qm "[lore] v1"
  origin_moves "$1" projects/p/status.md v1                      # squash merge: same content, other commit
  echo v2 > "$a/projects/p/status.md"
  echo new > "$a/projects/p/extra.md"                          # untracked file under projects/
}
landed_setup zs2; V="$TMP/zs2"; A="$V/.claude/worktrees/lore-p-$D"
lore_vault_landed "$V" "$BR"; check "carry: A is landed" 0 "$?"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] carry" --paths projects/p/status.md projects/p/extra.md 2>"$TMP/err")"; rc=$?
check "carry: exits 0" 0 "$rc"
has "carry: applied" "OUTCOME=applied" "$out"
has "carry: stderr line" "squad: carried uncommitted changes from $A to $V/.claude/worktrees/lore-p-$D-2" "$(cat "$TMP/err")"
check "carry: committed on the new branch" "v2" "$(git -C "$V" show "$BR-2:projects/p/status.md")"
check "carry: untracked file committed too" "new" "$(git -C "$V" show "$BR-2:projects/p/extra.md")"
check "carry: old worktree removed" no "$([ -d "$A" ] && echo yes || echo no)"
check "carry: old branch removed" "" "$(git -C "$V" branch --list "$BR")"

# conflicting carry: exit 10, nothing changes
landed_setup zs3; V="$TMP/zs3"; A="$V/.claude/worktrees/lore-p-$D"; N="$V/.claude/worktrees/lore-p-$D-2"
git -C "$V" worktree add -q -b "$BR-2" "$N" origin/main >/dev/null 2>&1
echo other > "$N/projects/p/status.md"; git -C "$N" add -A; git -C "$N" commit -qm other
head_n="$(git -C "$N" rev-parse HEAD)"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] carry" --paths projects/p/status.md 2>"$TMP/err")"; rc=$?
check "conflict: exits 10" 10 "$rc"
check "conflict: no COMMIT=none marker (not nothing-to-commit)" 0 "$(printf '%s\n' "$out" | grep -c '^COMMIT=none')"
has "conflict: names old worktree" "$A" "$(cat "$TMP/err")"
has "conflict: names new worktree" "$N" "$(cat "$TMP/err")"
check "conflict: old keeps its change" "v2" "$(cat "$A/projects/p/status.md")"
check "conflict: new untouched" "other" "$(cat "$N/projects/p/status.md")"
check "conflict: new has no conflict state" "" "$(git -C "$N" status --porcelain)"
check "conflict: nothing committed" "$head_n" "$(git -C "$N" rev-parse HEAD)"

# conflict recovery (#713): the stderr says how to recover, `lore carry --abort` keeps the old worktree
has "conflict: names the conflicting path" "projects/p/status.md" "$(cat "$TMP/err")"
has "conflict: recovery lines" "to recover" "$(cat "$TMP/err")"
has "conflict: names the abort verb" "lore carry --abort" "$(cat "$TMP/err")"
out="$(bash "$LORE" carry --abort --vault "$V" --project p 2>"$TMP/err")"; rc=$?
check "abort: exits 0" 0 "$rc"
has "abort: OUTCOME=applied" "OUTCOME=applied" "$out"
has "abort: ROOT is the old worktree" "ROOT=$A" "$out"
check "abort: old keeps its change" "v2" "$(cat "$A/projects/p/status.md")"
check "abort: new (holds a commit) is left as it is" "$head_n" "$(git -C "$N" rev-parse HEAD)"
check "abort: lore_vault_wt now returns the old worktree" "$A" "$(lore_vault_wt "$V" p 2>/dev/null)"
out="$(bash "$LORE" root --vault "$V" --project p 2>/dev/null)"; rc=$?
check "abort: lore root works again" 0 "$rc"
has "abort: lore root prints the old worktree" "ROOT=$A" "$out"
out="$(bash "$LORE" root --read --vault "$V" --project p 2>/dev/null)"
has "abort: lore root --read prints the kept worktree" "$A" "$out"
check "abort: lore_vault_rroot is the kept worktree" "$A" "$(lore_vault_rroot "$V" p 2>/dev/null)"
out="$(bash "$LORE" carry --abort --vault "$V" --project p 2>/dev/null)"; rc=$?
check "abort: again, nothing recorded: exit 0" 0 "$rc"
has "abort: again is unchanged" "OUTCOME=unchanged" "$out"
bash "$LORE" carry --vault "$V" --project p >/dev/null 2>&1; check "carry without --abort: exit 2" 2 "$?"

# two keep-listed dirty worktrees: writer and reader pick the same one, the newest (#734)
echo dirty >> "$N/seed.md"; echo "$N" >> "$(lore_vault_carry_file "$V" keep)"
check "two kept: writer picks the newest" "$N" "$(lore_vault_wt "$V" p 2>/dev/null)"
check "two kept: lore_vault_kept_wt agrees" "$N" "$(lore_vault_kept_wt "$V" p 2>/dev/null)"
check "two kept: lore_vault_rroot agrees" "$N" "$(lore_vault_rroot "$V" p 2>/dev/null)"

# abort removes a new worktree that is empty and untouched
landed_setup zc5; V="$TMP/zc5"; A="$V/.claude/worktrees/lore-p-$D"; N="$V/.claude/worktrees/lore-p-$D-2"
git -C "$V" worktree add -q -b "$BR-2" "$N" origin/main >/dev/null 2>&1
git -C "$V" config "branch.$BR-2.loreStart" "$(git -C "$N" rev-parse HEAD)"
printf '%s\t%s\n' "$A" "$N" > "$V/.git/lore-carry-pending"
out="$(bash "$LORE" carry --abort --vault "$V" --project p 2>/dev/null)"; rc=$?
check "abort empty new: exit 0" 0 "$rc"
check "abort empty new: worktree removed" no "$([ -d "$N" ] && echo yes || echo no)"
check "abort empty new: old stays" v2 "$(cat "$A/projects/p/status.md")"

# a failed real apply leaves the new worktree's other uncommitted edits intact (#713)
landed_setup zc6; V="$TMP/zc6"; A="$V/.claude/worktrees/lore-p-$D"; N="$V/.claude/worktrees/lore-p-$D-2"
git -C "$V" worktree add -q -b "$BR-2" "$N" origin/main >/dev/null 2>&1
echo mine >> "$N/seed.md"; echo scratch > "$N/projects/p/scratch.md"
before="$(git -C "$N" status --porcelain)"
LORE_TEST_CARRY_FAIL=1 bash "$LORE" commit --vault "$V" --project p --message "[lore] carry" --paths projects/p/status.md >/dev/null 2>"$TMP/err"; rc=$?
check "failed apply: exit 10" 10 "$rc"
check "failed apply: new worktree status unchanged" "$before" "$(git -C "$N" status --porcelain)"
check "failed apply: tracked edit intact" "seed
mine" "$(cat "$N/seed.md")"
check "failed apply: untracked file intact" scratch "$(cat "$N/projects/p/scratch.md")"
check "failed apply: status.md restored" v1 "$(cat "$N/projects/p/status.md")"
check "failed apply: old keeps its change" v2 "$(cat "$A/projects/p/status.md")"
# the same without the failure: carried, and the other edits survive
rm -f "$V/.git/lore-carry-pending"
bash "$LORE" commit --vault "$V" --project p --message "[lore] carry" --paths projects/p/status.md >/dev/null 2>"$TMP/err"; rc=$?
check "carry beside other edits: exit 0" 0 "$rc"
check "carry beside other edits: tracked edit intact" "seed
mine" "$(cat "$N/seed.md")"
check "carry beside other edits: carried" v2 "$(git -C "$V" show "$BR-2:projects/p/status.md")"

# untracked files outside projects/ (#713): carried under vault_auto_merge paths, named otherwise
landed_setup zc7; V="$TMP/zc7"; A="$V/.claude/worktrees/lore-p-$D"
origin_moves zc7 lore-config.json '{"vault_main": "pr", "vault_auto_merge": ["digests/**"]}'
mkdir -p "$A/digests" "$A/notes"; echo dg > "$A/digests/d.md"; echo nt > "$A/notes/x.md"
out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] carry" --paths projects/p/status.md digests/d.md 2>"$TMP/err")"; rc=$?
check "untracked: exit 0" 0 "$rc"
check "untracked: auto-merge path carried and committed" dg "$(git -C "$V" show "$BR-2:digests/d.md")"
has "untracked: other file named with the move command" "mv '$A/notes/x.md'" "$(cat "$TMP/err")"
check "shq: embedded quote and dollar" "'a'\\''b\$c'" "$(lore_shq "a'b\$c")"
F="$TMP/pend"; printf '%s\t%s\n%s\t%s\n' "/x/[a]" "/n" "/x/b" "/n" > "$F"
git init -q "$TMP/fg" >/dev/null 2>&1; printf '%s\t%s\n' "/x/[a]" "/n" > "$TMP/fg/.git/lore-carry-pending"
lore_vault_carry_drop "$TMP/fg" "/x/[a]"
check "forget: regex-special path removed exactly" "" "$(cat "$TMP/fg/.git/lore-carry-pending")"
check "untracked: old worktree stays for the move" yes "$([ -d "$A" ] && echo yes || echo no)"
check "untracked: the other file is still there" nt "$(cat "$A/notes/x.md")"

# unchanged paths in a session worktree: exit 10
mkorigin zs4; V="$TMP/zs4"; W="$(lore_vault_wt "$V" p)"
out="$(bash "$LORE" commit --vault "$V" --project p --paths projects/p/status.md 2>"$TMP/err")"; rc=$?
check "unchanged path in a session worktree: exit 10" 10 "$rc"
has "unchanged path: stderr names the path" "projects/p/status.md" "$(cat "$TMP/err")"
has "unchanged path: stdout has the COMMIT=none line" "
COMMIT=none
" "
$out
"
check "unchanged path: no OUTCOME= line on stdout" 0 "$(printf '%s\n' "$out" | grep -c '^OUTCOME=')"

# pending in the checkout, but identical to what the session worktree already holds
mkorigin zs5; V="$TMP/zs5"; W="$(lore_vault_wt "$V" p)"
echo v1 > "$W/projects/p/status.md"; git -C "$W" add -A; git -C "$W" commit -qm "[lore] v1"
echo v1 > "$V/projects/p/status.md"
out="$(bash "$LORE" commit --vault "$V" --project p --paths projects/p/status.md 2>"$TMP/err")"; rc=$?
check "identical merge: exit 10" 10 "$rc"
has "identical merge: stdout has the COMMIT=none line" "
COMMIT=none
" "
$out
"
check "identical merge: no OUTCOME= line on stdout" 0 "$(printf '%s\n' "$out" | grep -c '^OUTCOME=')"

# --- deletions and renames (#872) ---
CUR=projects/p/.squad/prd/current.md; ARC=projects/p/.squad/prd/archive/x.md
delvault() {  # delvault <name>: PR-mode origin vault with a tracked current.md; sets V, W
  mkorigin "$1"; V="$TMP/$1"; mkdir -p "$V/projects/p/.squad/prd"
  printf 'one\ntwo\n' > "$V/$CUR"; git -C "$V" add -A; git -C "$V" commit -qm prd; git -C "$V" push -q origin main 2>/dev/null
  W="$(lore_vault_wt "$V" p)"
}
delcommit() {  # delcommit <path>...: sets out, rc; stderr in $TMP/err
  out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] del" --paths "$@" 2>"$TMP/err")"; rc=$?
}
changes() { git -C "$V" show --format= --name-status --find-renames "$BR" | tr '\t' ' '; }
ahead() { git -C "$V" rev-list --count "main..$BR"; }

delvault d1; rm "$W/$CUR"; delcommit "$CUR"
check "delete in worktree: exit 0" 0 "$rc"
check "delete in worktree: commit deletes the file" "D $CUR" "$(changes)"
check "delete in worktree: file stays absent" no "$([ -e "$W/$CUR" ] && echo yes || echo no)"
check "delete in worktree: checkout clean" "" "$(git -C "$V" status --porcelain -- projects)"
delcommit "$CUR"
check "delete repeated: exit 10, nothing to commit" 10 "$rc"
check "delete repeated: file not brought back" no "$([ -e "$W/$CUR" ] && echo yes || echo no)"
echo other > "$W/projects/p/other.md"; delcommit "$CUR" projects/p/other.md
check "deleted path with another write: exit 0" 0 "$rc"
check "deleted path with another write: only the write" "A projects/p/other.md" "$(changes)"

delvault d2; mkdir -p "$W/$(dirname "$ARC")"; mv "$W/$CUR" "$W/$ARC"; delcommit "$CUR" "$ARC"
check "rename in worktree: exit 0" 0 "$rc"
check "rename in worktree: one rename" "R100 $CUR $ARC" "$(changes)"
delvault d2b; mkdir -p "$W/$(dirname "$ARC")"; git -C "$W" mv "$CUR" "$ARC"; delcommit "$CUR" "$ARC"
check "staged rename in worktree: one rename" "R100 $CUR $ARC" "$(changes)"
delvault d2c; git -C "$W" rm -q "$CUR"; echo other > "$W/projects/p/other.md"; delcommit "$CUR" projects/p/other.md
check "staged delete with a new file: both committed" "D $CUR,A projects/p/other.md" "$(changes | sort -k2 | tr '\n' ',' | sed 's/,$//')"

delvault d3; rm "$V/$CUR"; delcommit "$CUR"
check "delete in checkout: exit 0" 0 "$rc"
check "delete in checkout: commit deletes the file" "D $CUR" "$(changes)"
check "delete in checkout: checkout restored" "" "$(git -C "$V" status --porcelain -- projects)"
check "delete in checkout: main copy present" yes "$([ -f "$V/$CUR" ] && echo yes || echo no)"
delvault d3b; mkdir -p "$V/$(dirname "$ARC")"; mv "$V/$CUR" "$V/$ARC"; delcommit "$CUR" "$ARC"
check "rename in checkout: one rename" "R100 $CUR $ARC" "$(changes)"
delvault d3c; rm "$V/$CUR" "$W/$CUR"; delcommit "$CUR"
check "deleted on both sides: deletion committed" "D $CUR" "$(changes)"

# data loss: deleted in the worktree, edited in the checkout
delvault d4; rm "$W/$CUR"; echo edit >> "$V/$CUR"; echo n > "$V/projects/p/n.md"
delcommit projects/p/n.md "$CUR"
check "checkout edit of a deleted file: exit 10" 10 "$rc"
has "checkout edit of a deleted file: reason" "$CUR is deleted in" "$(cat "$TMP/err")"
check "checkout edit of a deleted file: edit kept" edit "$(tail -1 "$V/$CUR")"
check "checkout edit of a deleted file: deletion kept" no "$([ -e "$W/$CUR" ] && echo yes || echo no)"
check "checkout edit of a deleted file: no path touched" "n no 0" "$(cat "$V/projects/p/n.md") $([ -e "$W/projects/p/n.md" ] && echo yes || echo no) $(ahead)"

# data loss: deleted in the checkout, work in the worktree copy
delvault d5; echo wip >> "$W/$CUR"; rm "$V/$CUR"; delcommit "$CUR"
check "delete over uncommitted worktree work: exit 10" 10 "$rc"
check "delete over uncommitted worktree work: work kept" wip "$(tail -1 "$W/$CUR")"
check "delete over uncommitted worktree work: checkout deletion kept" no "$([ -e "$V/$CUR" ] && echo yes || echo no)"
delvault d5b; echo branch >> "$W/$CUR"; git -C "$W" commit -qam branch; rm "$V/$CUR"; delcommit "$CUR"
check "delete over a committed branch edit: exit 10" 10 "$rc"
check "delete over a committed branch edit: edit kept" "branch 1" "$(tail -1 "$W/$CUR") $(ahead)"

# a file only on a newer main, absent from the older session branch
delvault d6; origin_moves d6 projects/p/newer.md x; git -C "$V" merge -q --ff-only origin/main
echo other > "$W/projects/p/other.md"; delcommit projects/p/newer.md projects/p/other.md
check "newer-main file: exit 0" 0 "$rc"
check "newer-main file: no deletion, no copy" "A projects/p/other.md" "$(changes)"
check "newer-main file: still on main" yes "$([ -f "$V/projects/p/newer.md" ] && echo yes || echo no)"
rm "$V/projects/p/newer.md"; delcommit projects/p/newer.md
check "delete of a file the branch lacks: exit 10" 10 "$rc"
has "delete of a file the branch lacks: reason" "does not have it" "$(cat "$TMP/err")"
check "delete of a file the branch lacks: deletion kept" no "$([ -e "$V/projects/p/newer.md" ] && echo yes || echo no)"
has "delete of a file the branch lacks: drop advised" "checkout HEAD -- 'projects/p/newer.md'" "$(cat "$TMP/err")"
check "delete of a file the branch lacks: keep not offered" 0 "$(grep -c 'To keep it' "$TMP/err")"

# new in the checkout, deleted in the worktree: there is no HEAD copy to check out
delvault d8; NEW=projects/p/new.md
echo branch > "$W/$NEW"; git -C "$W" add -A; git -C "$W" commit -qm new; rm "$W/$NEW"; echo fresh > "$V/$NEW"
delcommit "$NEW"
check "new checkout file of a deleted path: exit 10" 10 "$rc"
check "new checkout file of a deleted path: content kept" fresh "$(cat "$V/$NEW")"
check "new checkout file of a deleted path: no checkout HEAD advice" 0 "$(grep -c 'checkout HEAD' "$TMP/err")"
has "new checkout file of a deleted path: loss stated" "content is in no commit and is lost" "$(cat "$TMP/err")"
has "new checkout file of a deleted path: rm advised" "rm '" "$(cat "$TMP/err")"
has "new checkout file of a deleted path: keep offered" "To keep it" "$(cat "$TMP/err")"

# direct mode: unchanged
V="$TMP/d7"; mkvault "$V"; git -C "$V" branch -M main
printf '{"vault_main": "direct"}\n' > "$V/lore-config.json"; echo x > "$V/projects/p/a.md"; git -C "$V" add -A; git -C "$V" commit -qm a
rm "$V/projects/p/a.md"; delcommit projects/p/a.md
check "direct mode delete: exit 0" 0 "$rc"
check "direct mode delete: committed on main" "D projects/p/a.md" "$(git -C "$V" show --format= --name-status main | tr '\t' ' ')"


# --- never applied without a commit (#662) ---
delvault k662; git -C "$W" rm -q "$CUR"; delcommit "$CUR" projects/p/nope.md
check "staged delete and unknown path: exit 0" 0 "$rc"
check "staged delete and unknown path: deletion committed" "D $CUR" "$(changes)"
has "staged delete and unknown path: unknown named" "projects/p/nope.md not committed" "$(cat "$TMP/err")"

V="$TMP/k662d"; mkvault "$V"; git -C "$V" branch -M main
one() {  # one <path>...: sets out, rc; stderr in $TMP/err
  out="$(bash "$LORE" commit --vault "$V" --project p --message "[lore] n" --paths "$@" 2>"$TMP/err")"; rc=$?
  out="$(printf '%s' "$out" | tr '\n' ' ')"
}
echo new > "$V/projects/p/a.md"; one projects/p/a.md projects/p/nope.md
check "new file and unknown path: applied" "0 OUTCOME=applied CHANGED=yes" "$rc $out"
check "new file and unknown path: file committed" "[lore] n" "$(git -C "$V" log -1 --format=%s -- projects/p/a.md)"
has "new file and unknown path: unknown named" "projects/p/nope.md not committed" "$(cat "$TMP/err")"
one projects/p/a.md
check "already committed: exit 0 unchanged" "0 OUTCOME=unchanged CHANGED=no" "$rc $out"
one projects/p/nope.md
check "unknown path only: exit 10, COMMIT=none" "10 COMMIT=none" "$rc $out"
has "unknown path only: named" "projects/p/nope.md not committed" "$(cat "$TMP/err")"
git -C "$V" rm -q projects/p/a.md; git -C "$V" commit -qm rm; one projects/p/a.md; mkdir -p "$V/projects/p"
check "deletion already committed: exit 0" 0 "$rc"
printf 'projects/p/*.log\n' >> "$V/.git/info/exclude"; echo i > "$V/projects/p/i.log"; one projects/p/i.log
check "ignored file only: exit 10" 10 "$rc"
printf 'projects/loc/\n' >> "$V/.git/info/exclude"; mkdir -p "$V/projects/loc"; echo s > "$V/projects/loc/status.md"
out="$(bash "$LORE" commit --vault "$V" --project loc --paths projects/loc/status.md 2>/dev/null)"; rc=$?
check "local-only project: exit 0" 0 "$rc"

printf '#!/bin/sh\nexit 1\n' > "$V/.git/hooks/pre-commit"; chmod +x "$V/.git/hooks/pre-commit"
head="$(git -C "$V" rev-parse HEAD)"; echo b > "$V/projects/p/b.md"; one projects/p/b.md
check "git commit fails: exit 20, no outcome" "20 " "$rc $out"
check "git commit fails: no commit" "$head" "$(git -C "$V" rev-parse HEAD)"
# A fold whose commit fails keeps its claim; the next one commits the line once.
bash "$LORE" event --vault "$V" --project p --source t --kind log --line once-662 >/dev/null 2>&1
bash "$LORE" fold --vault "$V" --project p >/dev/null 2>&1; rc=$?
check "fold, commit fails: exit 20" 20 "$rc"
rm "$V/.git/hooks/pre-commit"
bash "$LORE" fold --vault "$V" --project p >/dev/null 2>&1; rc=$?
check "fold retried: exit 0" 0 "$rc"
check "fold retried: the line is committed once" 1 "$(git -C "$V" grep -h once-662 HEAD -- '*session.log' | wc -l | tr -d ' ')"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
