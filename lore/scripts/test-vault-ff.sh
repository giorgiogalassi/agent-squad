#!/usr/bin/env bash
# Tests #460: SessionStart fast-forwards a PR-mode vault checkout (lore_vault_ff via
# lore-orient.sh), and vault-check.sh reads INDEX.md and the mapping through the read
# owners. Plain bash 3.2; every vault is a fixture under the test temp dir.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-vault-ff
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
lacks() { case "$3" in *"$2"*) bad "$1 (unexpected [$2] in [$3])" ;; *) ok "$1" ;; esac; }

export SQUAD_INCIDENTS=off GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset SECOND_BRAIN_PATH SQUAD_VAULT_PATH SQUAD_PROJECT_ROOT
mkdir -p "$TMPROOT/hooks"
mkdir -p "$TMPROOT/hooks/" "$TMPROOT/hooks/../core/hooks"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/squad-incidents.sh "$TMPROOT/hooks/"; test_lore_stub "$TMPROOT/hooks"
mkdir -p "$TMPROOT/lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-common.sh} "$TMPROOT/hooks/../core/hooks"
H="$TMPROOT/hooks"

# mkfix <name> <mode>: bare origin + vault checkout (clean, on main, initial commit)
# + a second clone used to push commits to origin.
mkfix() {
  local n="$1" mode="$2" d="$TMPROOT/$1"
  mkdir -p "$d"
  git init -q --bare -b main "$d/origin.git"
  git clone -q "$d/origin.git" "$d/vault" 2>/dev/null
  git -C "$d/vault" checkout -q -b main 2>/dev/null
  mkdir -p "$d/vault/projects/p"
  printf '{"vault_main":"%s","projects":{}}\n' "$mode" > "$d/vault/lore-config.json"
  echo init > "$d/vault/projects/p/status.md"
  git -C "$d/vault" add -A; git -C "$d/vault" commit -q -m init
  git -C "$d/vault" push -q -u origin main 2>/dev/null
  git clone -q "$d/origin.git" "$d/other" 2>/dev/null
  echo "$d"
}
# advance <fixdir>: two commits on origin/main.
advance() {
  echo a > "$1/other/a.md"; git -C "$1/other" add -A; git -C "$1/other" commit -q -m a
  echo b > "$1/other/b.md"; git -C "$1/other" add -A; git -C "$1/other" commit -q -m b
  git -C "$1/other" push -q origin main 2>/dev/null
}
# session <fixdir>: run the SessionStart orientation; stderr goes to $d/err.
session() {
  ( cd "$TMPROOT" && SECOND_BRAIN_PATH="$1/vault" bash "$H/../lore/hooks/lore-orient.sh" >/dev/null 2>"$1/err" </dev/null )
}

# 1. clean checkout on main, origin ahead: fast-forwarded.
d="$(mkfix ff pr)"; advance "$d"
session "$d"
check "pr mode, clean: main equals origin/main" "$(git -C "$d/origin.git" rev-parse main)" "$(git -C "$d/vault" rev-parse main)"
check "pr mode, clean: no notice" "" "$(cat "$d/err")"

# 2. dirty checkout: untouched, one notice.
d="$(mkfix dirty pr)"; advance "$d"
echo changed >> "$d/vault/projects/p/status.md"
head0="$(git -C "$d/vault" rev-parse HEAD)"; st0="$(git -C "$d/vault" status --porcelain)"; wt0="$(cat "$d/vault/projects/p/status.md")"
session "$d"
check "dirty: HEAD unchanged" "$head0" "$(git -C "$d/vault" rev-parse HEAD)"
check "dirty: status unchanged" "$st0" "$(git -C "$d/vault" status --porcelain)"
check "dirty: working tree unchanged" "$wt0" "$(cat "$d/vault/projects/p/status.md")"
has "dirty: stderr names the skipped fast-forward" "fast-forward skipped" "$(cat "$d/err")"
check "dirty: exactly one notice" 1 "$(grep -c . "$d/err")"

# 3. other branch: nothing moves.
d="$(mkfix other pr)"; advance "$d"
git -C "$d/vault" checkout -q -b lore/someone-else
head0="$(git -C "$d/vault" rev-parse HEAD)"
session "$d"
check "other branch: HEAD unchanged" "$head0" "$(git -C "$d/vault" rev-parse HEAD)"
check "other branch: still on it" "lore/someone-else" "$(git -C "$d/vault" symbolic-ref --short HEAD)"
check "other branch: main not moved" "$head0" "$(git -C "$d/vault" rev-parse main)"
has "other branch: notice" "fast-forward skipped" "$(cat "$d/err")"

# 4. diverged: untouched, one notice.
d="$(mkfix div pr)"; advance "$d"
echo local > "$d/vault/local.md"; git -C "$d/vault" add -A; git -C "$d/vault" commit -q -m local
head0="$(git -C "$d/vault" rev-parse HEAD)"
session "$d"
check "diverged: HEAD unchanged" "$head0" "$(git -C "$d/vault" rev-parse HEAD)"
has "diverged: notice" "diverged" "$(cat "$d/err")"

# 5. direct and local-only: no ff attempted.
d="$(mkfix direct direct)"; advance "$d"; head0="$(git -C "$d/vault" rev-parse HEAD)"
session "$d"
check "direct: HEAD unchanged" "$head0" "$(git -C "$d/vault" rev-parse HEAD)"
check "direct: no notice" "" "$(cat "$d/err")"
d="$(mkfix lo local-only)"; advance "$d"; head0="$(git -C "$d/vault" rev-parse HEAD)"
session "$d"
check "local-only: HEAD unchanged" "$head0" "$(git -C "$d/vault" rev-parse HEAD)"

# 6. vault-check reads INDEX.md and the mapping through the session worktree.
d="$(mkfix vc pr)"; v="$d/vault"
cat > "$d/other/lore-config.json" <<'CFG'
{"vault_main":"pr","projects":{"/p":"p"}}
CFG
cat > "$d/other/INDEX.md" <<'IDX'
# Index

## Projects

| Project | Status | Last updated |
|---------|--------|--------------|
| [p](/projects/p/status.md) | active | 2026-10-25 |
IDX
git -C "$d/other" add -A; git -C "$d/other" commit -q -m idx; git -C "$d/other" push -q origin main 2>/dev/null
git -C "$v" fetch -q origin
mkdir -p "$v/.claude/worktrees"
git -C "$v" worktree add -q -b lore/p-2026-11-04 "$v/.claude/worktrees/lore-p-2026-11-04" origin/main
check "vc fixture: checkout is behind and lacks INDEX.md" "no" "$([ -f "$v/INDEX.md" ] && echo yes || echo no)"
out="$(bash "$H/../lore/hooks/vault-check.sh" check --vault "$v" --project p --vault-wide 2>&1)"
lacks "vault-check: no INDEX_FILE=missing" "INDEX_FILE=missing" "$out"
lacks "vault-check: no VAULT_PROJECT_UNMAPPED" "VAULT_PROJECT_UNMAPPED" "$out"
# Without the session worktree the same checkout does report both (the check is real).
git -C "$v" worktree remove --force "$v/.claude/worktrees/lore-p-2026-11-04"
out="$(bash "$H/../lore/hooks/vault-check.sh" check --vault "$v" --project p --vault-wide 2>&1)"
has "vault-check: stale checkout alone reports INDEX_FILE=missing" "INDEX_FILE=missing" "$out"

# 7. #922: a changed registered root file is committed to the vault branch, then the checkout updates.
export XDG_DATA_HOME="$TMPROOT/xdg" XDG_CONFIG_HOME="$TMPROOT/xdg-config" LORE_NO_POST_PUSH=1
mkdir -p "$XDG_DATA_HOME/lore/root-files.d"
# A hostile or stale drop-in: outside the vault, a glob, a missing file, an untracked file.
printf 'events.tsv ../outside.txt %s/outside.txt * :/ -x missing.tsv untracked.tsv\n' "$TMPROOT" \
  > "$XDG_DATA_HOME/lore/root-files.d/test-plugin"
# rootfix <name> <mode>: a fixture with a tracked events.tsv, origin ahead, one new local line.
rootfix() {
  local d; d="$(mkfix "$1" "$2")"
  echo base > "$d/vault/events.tsv"; git -C "$d/vault" add -A; git -C "$d/vault" commit -q -m events
  git -C "$d/vault" push -q origin main 2>/dev/null; git -C "$d/other" pull -q 2>/dev/null
  advance "$d"; echo local-line >> "$d/vault/events.tsv"; echo "$d"
}
vwt() { ls -d "$1"/vault/.claude/worktrees/lore-_vault-* 2>/dev/null | head -n 1; }

d="$(rootfix root pr)"; echo u > "$d/vault/untracked.tsv"; echo o > "$TMPROOT/outside.txt"
session "$d"; wt="$(vwt "$d")"
check "root file: checkout level with origin" "$(git -C "$d/origin.git" rev-parse main)" "$(git -C "$d/vault" rev-parse main)"
check "root file: the vault branch commit holds the line" "base local-line" "$(git -C "$wt" show HEAD:events.tsv | tr '\n' ' ' | sed 's/ $//')"
check "root file: only that file is committed" "events.tsv" "$(git -C "$wt" show --name-only --format= HEAD)"
check "root file: untracked file left in place" u "$(cat "$d/vault/untracked.tsv")"
check "root file: no notice" "" "$(cat "$d/err")"

# The branch already holds a line and origin changed the file too: no line is lost.
git -C "$d/other" pull -q 2>/dev/null; echo origin-line >> "$d/other/events.tsv"
git -C "$d/other" commit -q -am o; git -C "$d/other" push -q origin main 2>/dev/null
echo second-line >> "$d/vault/events.tsv"
echo own-line >> "$wt/events.tsv"
session "$d"
got="$(git -C "$wt" show HEAD:events.tsv)"
for l in base local-line own-line second-line; do has "second commit keeps $l" "$l" "$got"; done
has "origin's line is in the checkout" origin-line "$(cat "$d/vault/events.tsv")"
check "second start: checkout level with origin" "$(git -C "$d/origin.git" rev-parse main)" "$(git -C "$d/vault" rev-parse main)"

# Branch cut after origin changed the file, checkout still behind: the merge keeps both lines.
d="$(rootfix rootorigin pr)"
git -C "$d/other" pull -q 2>/dev/null; echo origin-line >> "$d/other/events.tsv"
git -C "$d/other" commit -q -am o; git -C "$d/other" push -q origin main 2>/dev/null
session "$d"; got="$(git -C "$(vwt "$d")" show HEAD:events.tsv)"
has "origin changed the file: the local line survives" local-line "$got"
has "origin changed the file: origin's line survives" origin-line "$got"

d="$(rootfix rootother pr)"; echo changed >> "$d/vault/projects/p/status.md"; head0="$(git -C "$d/vault" rev-parse HEAD)"
session "$d"
check "other tracked change: update skipped" "$head0" "$(git -C "$d/vault" rev-parse HEAD)"
check "other tracked change: untouched" " M projects/p/status.md" "$(git -C "$d/vault" status --porcelain --untracked-files=no)"
has "other tracked change: the present message" "checkout has uncommitted changes (origin/main is ahead)" "$(cat "$d/err")"

# Busy vault lock (a live owner).
d="$(rootfix rootbusy pr)"
printf 'PID=%s\nAT=%s\n' "$$" "$(date +%s)" > "$d/vault/.git/lore.lock"
session "$d"; rc=$?
check "busy lock: exit 0" 0 "$rc"
check "busy lock: the file keeps its line" "base local-line" "$(tr '\n' ' ' < "$d/vault/events.tsv" | sed 's/ $//')"
check "busy lock: one stderr line" 1 "$(grep -c . "$d/err")"
has "busy lock: skip message kept" "checkout has uncommitted changes" "$(cat "$d/err")"
has "busy lock: the commit failure is named" "root files not committed" "$(cat "$d/err")"
# Level with origin there is no skip message: the failure is still named.
git -C "$d/vault" update-ref refs/remotes/origin/main HEAD; git -C "$d/vault" remote set-url origin "$d/gone.git"
session "$d"
check "busy lock, level: one stderr line" 1 "$(grep -c . "$d/err")"
has "busy lock, level: failure named" "root files not committed" "$(cat "$d/err")"

# No changed root file, direct and local-only: no commit is tried (a commit would meet the busy lock).
d="$(rootfix rootclean pr)"; git -C "$d/vault" checkout -q events.tsv
printf 'PID=%s\nAT=%s\n' "$$" "$(date +%s)" > "$d/vault/.git/lore.lock"
session "$d"
check "no changed root file: no notice, no commit tried" "" "$(cat "$d/err")"
for m in direct local-only; do
  d="$(rootfix "root$m" "$m")"; head0="$(git -C "$d/vault" rev-parse HEAD)"
  session "$d"
  check "$m: HEAD unchanged" "$head0" "$(git -C "$d/vault" rev-parse HEAD)"
  check "$m: change left in place" " M events.tsv" "$(git -C "$d/vault" status --porcelain --untracked-files=no)"
  check "$m: no notice" "" "$(cat "$d/err")"
done

# Writers take no lock. A mv wrapper writes while the commit replaces the file: by path
# before, by path after, and through a descriptor opened before. $KILL: the commit dies
# right after the replace.
mkdir -p "$TMPROOT/bin"
cat > "$TMPROOT/bin/mv" <<'MV'
#!/bin/bash
case "$*" in
  *.new\ */vault/events.tsv)
    f="${!#}"; exec 9>>"$f"; echo before-replace >> "$f"; /bin/mv "$@" || exit 1
    echo open-descriptor >&9; echo after-replace >> "$f"
    [ -z "${KILL:-}" ] || kill -9 "$PPID"
    exit 0 ;;
esac
exec /bin/mv "$@"
MV
chmod +x "$TMPROOT/bin/mv"
# once <name> <text> <lines...>: each line is in <text> exactly one time.
once() {
  local n="$1" t="$2" l; shift 2
  for l in "$@"; do check "$n: $l once" 1 "$(printf '%s\n' "$t" | grep -cxF "$l")"; done
}
for kill in "" 1; do
  t="late${kill:+-killed}"; d="$(rootfix "root$t" pr)"
  PATH="$TMPROOT/bin:$PATH" KILL="$kill" session "$d"
  [ -n "$kill" ] || has "$t: a line is left in the checkout" after-replace "$(cat "$d/vault/events.tsv")"
  # A writer that still has the old file open writes after the run is over.
  for f in "$d"/vault/.git/lore-aside/events.tsv/*; do
    case "$f" in *.at|*.snap|*.new) ;; *) echo after-run >> "$f" ;; esac
  done
  echo next-run >> "$d/vault/events.tsv"
  session "$d"; got="$(git -C "$(vwt "$d")" show HEAD:events.tsv)"
  once "$t" "$got" base local-line before-replace open-descriptor after-replace after-run next-run
  check "$t: checkout clean" "" "$(git -C "$d/vault" status --porcelain --untracked-files=no)"
  check "$t: checkout level with origin" "$(git -C "$d/origin.git" rev-parse main)" "$(git -C "$d/vault" rev-parse main)"
done
# Killed and nothing written since: the file equals HEAD, the next start still recovers.
d="$(rootfix rootkillidle pr)"
PATH="$TMPROOT/bin:$PATH" KILL=1 session "$d"; git -C "$d/vault" checkout -q events.tsv
session "$d"
once "killed, idle" "$(git -C "$(vwt "$d")" show HEAD:events.tsv)" local-line before-replace open-descriptor

# A hanging origin: the commit's fetch has the limit too; the file keeps its line.
d="$(rootfix roothang pr)"
printf '#!/bin/sh\nexec sleep 20\n' > "$TMPROOT/bin/ssh-hang"; chmod +x "$TMPROOT/bin/ssh-hang"
git -C "$d/vault" remote set-url origin ssh://x@example.invalid/v.git
s0=$SECONDS
GIT_SSH_COMMAND="$TMPROOT/bin/ssh-hang" SQUAD_FETCH_TIMEOUT=1 session "$d"; rc=$?
check "hanging origin: exit 0" 0 "$rc"
check "hanging origin: bounded" yes "$([ $((SECONDS-s0)) -lt 15 ] && echo yes || echo no)"
check "hanging origin: the file keeps its line" "base local-line" "$(tr '\n' ' ' < "$d/vault/events.tsv" | sed 's/ $//')"
check "hanging origin: one stderr line" 1 "$(grep -c . "$d/err")"
has "hanging origin: timeout named" "vault fetch timed out" "$(cat "$d/err")"

# A write through an old descriptor after a clean run, nothing else: it is committed, no notice.
d="$(rootfix rootlatefd pr)"
PATH="$TMPROOT/bin:$PATH" session "$d"; git -C "$d/vault" checkout -q events.tsv
for f in "$d"/vault/.git/lore-aside/events.tsv/*; do
  case "$f" in *.at|*.snap|*.new) ;; *) echo after-run >> "$f" ;; esac
done
session "$d"
once "late descriptor" "$(git -C "$(vwt "$d")" show HEAD:events.tsv)" local-line after-run
check "late descriptor: no notice" "" "$(cat "$d/err")"

# rootcommit <fixdir>: `lore commit` of events.tsv; output in $d/out, stderr in $d/err.
rootcommit() {
  bash "$H/../lore/hooks/lore" commit --vault "$1/vault" --vault-level --message m --paths events.tsv >"$1/out" 2>"$1/err" </dev/null
}
flat() { tr '\n' ' ' < "$1" | sed 's/ $//'; }

# A registered root file deleted in the checkout while lines are held for it (#872).
d="$(rootfix rootdel pr)"; git -C "$d/vault" checkout -q events.tsv
mkdir -p "$d/vault/.git/lore-aside/events.tsv"
printf 'base\nheld-line\n' > "$d/vault/.git/lore-aside/events.tsv/1.1"
echo 5 > "$d/vault/.git/lore-aside/events.tsv/1.1.at"
rm "$d/vault/events.tsv"
rootcommit "$d"; rc=$?
check "deleted root file: exit 0" 0 "$rc"
has "deleted root file: applied" "OUTCOME=applied" "$(cat "$d/out")"
check "deleted root file: the branch has no file" "" "$(git -C "$(vwt "$d")" ls-tree --name-only HEAD -- events.tsv)"
check "deleted root file: the held line is still held" "base held-line" "$(flat "$d/vault/.git/lore-aside/events.tsv/1.1")"
# The next commit sees it as a write on the restored file, like any later append: nothing is lost.
rootcommit "$d"; rc=$?
check "held line after a deletion: exit 0" 0 "$rc"
check "held line after a deletion: committed" "base held-line" "$(git -C "$(vwt "$d")" show HEAD:events.tsv | tr '\n' ' ' | sed 's/ $//')"

# A root file that cannot be held, or copied into the worktree: exit 20, the file untouched.
mkdir -p "$TMPROOT/noln" "$TMPROOT/nocp"
printf '#!/bin/sh\ncase "$*" in */vault/events.tsv\ */lore-aside/*) exit 1 ;; esac\nexec /bin/ln "$@"\n' > "$TMPROOT/noln/ln"
printf '#!/bin/sh\ncase "$*" in *.snap\ */worktrees/*/events.tsv) exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$TMPROOT/nocp/cp"
chmod +x "$TMPROOT/noln/ln" "$TMPROOT/nocp/cp"
for w in noln nocp; do
  d="$(rootfix "root$w" pr)"
  PATH="$TMPROOT/$w:$PATH" rootcommit "$d"; rc=$?
  check "$w: exit 20" 20 "$rc"
  check "$w: no outcome, no COMMIT=none" "" "$(cat "$d/out")"
  check "$w: the file keeps its line" "base local-line" "$(flat "$d/vault/events.tsv")"
  check "$w: nothing left in the worktree" "" "$(git -C "$(vwt "$d")" status --porcelain)"
done

# An ordinary file whose worktree copy (ordcp) or saved copy (ordsave) fails half written.
mkdir -p "$TMPROOT/ordcp" "$TMPROOT/ordsave"
printf '#!/bin/sh\ncase "$*" in */vault/projects/p/session.log\ */worktrees/*) echo partial > "$2"; exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$TMPROOT/ordcp/cp"
printf '#!/bin/sh\ncase "$*" in */worktrees/*/session.log\ *.ours.*) echo partial > "$2"; exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$TMPROOT/ordsave/cp"
chmod +x "$TMPROOT/ordcp/cp" "$TMPROOT/ordsave/cp"
# pcommit <fixdir> <path>...: `lore commit` of project p; output as in rootcommit.
pcommit() {
  local d="$1"; shift
  bash "$H/../lore/hooks/lore" commit --vault "$d/vault" --project p --message m --paths "$@" >"$d/out" 2>"$d/err" </dev/null
}
log=projects/p/session.log
for w in ordcp ordsave; do
  d="$(mkfix "$w" pr)"
  echo base > "$d/vault/$log"
  git -C "$d/vault" add -A; git -C "$d/vault" commit -q -m log; git -C "$d/vault" push -q origin main 2>/dev/null
  echo first >> "$d/vault/projects/p/status.md"; pcommit "$d" projects/p/status.md
  wt="$(ls -d "$d"/vault/.claude/worktrees/lore-p-*)"; held=base
  [ "$w" = ordsave ] && { echo wt-write >> "$wt/$log"; held="base wt-write"; }
  echo local-line >> "$d/vault/$log"; echo second >> "$d/vault/projects/p/status.md"
  PATH="$TMPROOT/$w:$PATH" pcommit "$d" "$log" projects/p/status.md; rc=$?
  check "$w: exit 0" 0 "$rc"
  check "$w: the checkout keeps the line" "base local-line" "$(flat "$d/vault/$log")"
  check "$w: the worktree file is unchanged" "$held" "$(flat "$wt/$log")"
  has "$w: the other file is committed" second "$(git -C "$wt" show HEAD:projects/p/status.md)"
  has "$w: the failed file is named" "cannot copy $log" "$(cat "$d/err")"
  pcommit "$d" "$log"; rc=$?
  check "$w: next commit exit 0" 0 "$rc"
  check "$w: next commit takes the line" "$held local-line" "$(git -C "$wt" show HEAD:$log | tr '\n' ' ' | sed 's/ $//')"
done

# git commit fails after the file was replaced: the line waits in the session worktree.
d="$(rootfix rootnocommit pr)"
printf '#!/bin/sh\nexit 1\n' > "$d/vault/.git/hooks/pre-commit"; chmod +x "$d/vault/.git/hooks/pre-commit"
session "$d"; rc=$?; wt="$(vwt "$d")"
check "failed commit: exit 0" 0 "$rc"
check "failed commit: one stderr line" 1 "$(grep -c . "$d/err")"
has "failed commit: named" "root files not committed: vault commit failed" "$(cat "$d/err")"
check "failed commit: the worktree holds the line" "base local-line" "$(flat "$wt/events.tsv")"
rm "$d/vault/.git/hooks/pre-commit"; echo next-run >> "$d/vault/events.tsv"
session "$d"
once "failed commit, next run" "$(git -C "$wt" show HEAD:events.tsv)" base local-line next-run

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
