#!/usr/bin/env bash
# Tests the auto-merge of state-only vault PRs in `lore push` (#678): stub gh on PATH,
# fixture vaults with a local bare origin. Plain bash 3.2; never touches a real remote.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-vault-auto-merge
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (unexpected [$2] in [$3])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
unset SECOND_BRAIN_PATH
export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
HOOKS="$TMPROOT/hooks"; mkdir -p "$HOOKS" "$TMPROOT/bin" "$HOOKS/../core/hooks"
cp "$REPO_ROOT"/claude/hooks/{squad-incidents.sh,worktree.sh,squad-session.sh} "$HOOKS/" 2>/dev/null
cp "$REPO_ROOT"/claude/core/hooks/{squad-common.sh,squad-run.sh,squad-lore} "$HOOKS/../core/hooks" 2>/dev/null
mkdir -p "$HOOKS/../lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$HOOKS/../lore/hooks/"
LORE="$HOOKS/../lore/hooks/lore"
# Stub gh. MERGE_MODE: ok (default) | flaky (first merge refused) | never (always refused).
cat > "$TMPROOT/bin/gh" <<'EOP'
#!/usr/bin/env bash
echo "gh $*" >> "$GH_LOG"
case "$1 $2" in
  "pr list") [ -f "$GH_LOG.open" ] && printf '7'
    # GH_LIST_DELAY: the open-PR lookup before the PR exists is slow, to age the merge step's clock
    case "$*" in *"--state open"*) [ -z "${GH_LIST_DELAY:-}" ] || [ -f "$GH_LOG.open" ] || sleep "$GH_LIST_DELAY" ;; esac; true ;;
  "pr create") touch "$GH_LOG.open"; echo "https://example.invalid/pull/7" ;;
  "pr merge")
    case "${MERGE_MODE:-ok}" in
      never) echo "Pull request is not mergeable" >&2; exit 1 ;;
      flaky) if [ ! -f "$GH_LOG.tried" ]; then touch "$GH_LOG.tried"; echo "try again" >&2; exit 1; fi ;;
    esac
    rm -f "$GH_LOG.open" ;;
  *) exit 1 ;;
esac
EOP
chmod +x "$TMPROOT/bin/gh"
printf '#!/bin/sh\ncat >/dev/null\nexit 1\n' > "$TMPROOT/bin/claude"; chmod +x "$TMPROOT/bin/claude"
export PATH="$TMPROOT/bin:$PATH" GH_LOG="$TMPROOT/gh.log"

# mkvault <name> <extra-config-json|"">: PR-mode vault with a bare origin
mkvault() {
  local v="$TMPROOT/$1" p="$TMPROOT/$1-proj"
  mkdir -p "$p"; git init -q -b main "$p"; echo x > "$p/f"; git -C "$p" add -A; git -C "$p" commit -qm init
  git init -q -b main "$v"; mkdir -p "$v/projects/proj" "$v/preferences"
  printf '# Status\n' > "$v/projects/proj/status.md"; printf '# Dev\n' > "$v/preferences/development.md"; printf '# Index\n' > "$v/INDEX.md"
  printf '{"projects":{"%s":"proj"},"vault_main":"pr"%s}\n' "$p" "${2:+,$2}" > "$v/lore-config.json"
  git -C "$v" add -A; git -C "$v" commit -qm init
  git init -q --bare -b main "$TMPROOT/$1-origin.git"
  git -C "$v" remote add origin "$TMPROOT/$1-origin.git"; git -C "$v" push -q -u origin main 2>/dev/null
  git -C "$v" remote set-head origin main >/dev/null 2>&1
}
write() {  # write <vault> <path> <tag>
  echo "$3" >> "$1/$2"
  LORE_NO_POST_PUSH=1 bash "$LORE" commit --vault "$1" --project proj --message "[lore] $3" --paths "$2" >/dev/null 2>&1
}
reset_gh() { : > "$GH_LOG"; rm -f "$GH_LOG.open" "$GH_LOG.tried"; unset MERGE_MODE; }
remote_has() { git -C "$1" ls-remote "$TMPROOT/$2-origin.git" "refs/heads/$3" 2>/dev/null | wc -l | tr -d ' '; }
BR="lore/proj-$(date +%Y-%m-%d)"
AM='"vault_auto_merge":["projects/*/status.md"]'
export SQUAD_FETCH_TIMEOUT=3

# 1. state-only: create then merge, remote branch deleted, dropped, ledger
reset_gh; mkvault a "$AM"; V="$TMPROOT/a"; write "$V" projects/proj/status.md one
out="$(bash "$LORE" push --vault "$V" 2>"$TMPROOT/a.err")"; rc=$?; log="$(cat "$GH_LOG")"
check "state-only: exit 0" 0 "$rc"; has "state-only: applied" "OUTCOME=applied" "$out"
has "state-only: merge --squash" "gh pr merge 7 --squash" "$log"; hasnt "state-only: no --delete-branch" "--delete-branch" "$log"
check "state-only: create before merge" "pr create" "$(grep -E '^gh pr (create|merge)' "$GH_LOG" | head -n 1 | cut -d' ' -f2-3)"
check "state-only: remote branch gone" 0 "$(remote_has "$V" a "$BR")"
check "state-only: worktree removed" no "$([ -d "$V/.claude/worktrees/lore-proj-$(date +%Y-%m-%d)" ] && echo yes || echo no)"
check "state-only: ledger has the name" 1 "$(grep -cxF "$BR" "$V/.git/lore-used-branches")"
check "state-only: no pending entry" no "$([ -s "$V/.git/lore-merge-pending" ] && echo yes || echo no)"

# 2. INDEX.md only: structure, never merged
reset_gh; mkvault b "$AM"; V="$TMPROOT/b"; write "$V" INDEX.md one
bash "$LORE" push --vault "$V" >/dev/null 2>&1; log="$(cat "$GH_LOG")"
has "structure: pr create" "gh pr create" "$log"; hasnt "structure: no merge" "gh pr merge" "$log"

# 3. mixed
reset_gh; mkvault c "$AM"; V="$TMPROOT/c"; write "$V" projects/proj/status.md one; write "$V" preferences/development.md two
bash "$LORE" push --vault "$V" >/dev/null 2>&1; log="$(cat "$GH_LOG")"
has "mixed: pr create" "gh pr create" "$log"; hasnt "mixed: no merge" "gh pr merge" "$log"

# 4. flaky: first merge refused, retried
reset_gh; export MERGE_MODE=flaky; mkvault d "$AM"; V="$TMPROOT/d"; write "$V" projects/proj/status.md one
bash "$LORE" push --vault "$V" >/dev/null 2>&1; log="$(cat "$GH_LOG")"
check "flaky: two merge calls" 2 "$(grep -c '^gh pr merge' "$GH_LOG")"
check "flaky: remote branch gone" 0 "$(remote_has "$V" d "$BR")"

# 5. never merges: PR open, one stderr line, not failed, pending, push_pending 0
reset_gh; export MERGE_MODE=never; mkvault e "$AM"; V="$TMPROOT/e"; write "$V" projects/proj/status.md one
out="$(bash "$LORE" push --vault "$V" 2>"$TMPROOT/e.err")"; rc=$?
check "refused: exit 0" 0 "$rc"; has "refused: stderr names the PR" "PR #7 of $BR not merged" "$(cat "$TMPROOT/e.err")"
check "refused: status not failed" no "$(grep -q 'OUTCOME=failed' "$V/.git/lore-push-status" && echo yes || echo no)"
check "refused: pending lists branch" "$BR" "$(cat "$V/.git/lore-merge-pending")"
check "refused: remote branch stays" 1 "$(remote_has "$V" e "$BR")"
( . "$HOOKS/../lore/hooks/lore-common.sh"; lore_vault_push_pending "$V" ); check "refused: push_pending returns 0" 0 "$?"
# 5b. next push with a working gh merges the open PR (already-open path) and clears pending
unset MERGE_MODE; : > "$GH_LOG"
bash "$LORE" push --vault "$V" >/dev/null 2>&1; log="$(cat "$GH_LOG")"
has "open PR: merged on next push" "gh pr merge 7 --squash" "$log"; hasnt "open PR: no second create" "gh pr create" "$log"
check "open PR: pending cleared" no "$([ -s "$V/.git/lore-merge-pending" ] && echo yes || echo no)"
check "open PR: ledger" 1 "$(grep -cxF "$BR" "$V/.git/lore-used-branches")"

# 6. no gh: pushed, no merge
reset_gh; mkvault f "$AM"; V="$TMPROOT/f"; write "$V" projects/proj/status.md one
NOGH="$TMPROOT/nogh"; mkdir -p "$NOGH"; for t in git bash sh sed grep cat date mkdir rm mv tr cut sort head tail wc ls dirname basename mktemp sleep kill pkill jq touch pwd uname env; do p="$(command -v $t 2>/dev/null)" && ln -sf "$p" "$NOGH/$t"; done
out="$(PATH="$NOGH" bash "$LORE" push --vault "$V" 2>"$TMPROOT/f.err")"; rc=$?
check "no gh: exit 0" 0 "$rc"; check "no gh: branch pushed" 1 "$(remote_has "$V" f "$BR")"
check "no gh: gh never called" 0 "$(grep -c '^gh pr merge' "$GH_LOG")"; has "no gh: notice" "gh not found" "$(cat "$TMPROOT/f.err")"

# 7. no key: today's behaviour
reset_gh; mkvault g ""; V="$TMPROOT/g"; write "$V" projects/proj/status.md one
bash "$LORE" push --vault "$V" >/dev/null 2>&1; log="$(cat "$GH_LOG")"
has "no key: pr create" "gh pr create" "$log"; hasnt "no key: no merge" "gh pr merge" "$log"

# 8. --no-drop keeps the worktree
reset_gh; mkvault h "$AM"; V="$TMPROOT/h"; write "$V" projects/proj/status.md one
bash "$LORE" push --vault "$V" --no-drop >/dev/null 2>&1
check "no-drop: merged" 1 "$(grep -c '^gh pr merge' "$GH_LOG")"
check "no-drop: worktree kept" yes "$([ -d "$V/.claude/worktrees/lore-proj-$(date +%Y-%m-%d)" ] && echo yes || echo no)"

# 9. merged, drop refused (dirty worktree): not failed, one line
reset_gh; mkvault i "$AM"; V="$TMPROOT/i"; write "$V" projects/proj/status.md one
echo dirty >> "$V/.claude/worktrees/lore-proj-$(date +%Y-%m-%d)/projects/proj/status.md"
out="$(bash "$LORE" push --vault "$V" 2>"$TMPROOT/i.err")"; rc=$?
check "dirty: exit 0" 0 "$rc"; has "dirty: merged line" "$BR merged; worktree not dropped (uncommitted changes)" "$(cat "$TMPROOT/i.err")"
check "dirty: not pending" no "$([ -s "$V/.git/lore-merge-pending" ] && echo yes || echo no)"

# 10. --no-drop also keeps a branch that already landed (landed path)
reset_gh; mkvault j "$AM"; V="$TMPROOT/j"; write "$V" projects/proj/status.md one
bash "$LORE" push --vault "$V" --no-drop >/dev/null 2>&1
git -C "$V" rev-parse -q --verify "refs/heads/$BR" >/dev/null && LANDED_OK=yes || LANDED_OK=no
check "landed: branch kept after merge" yes "$LANDED_OK"
bash "$LORE" push --vault "$V" --no-drop >/dev/null 2>&1
check "landed --no-drop: worktree kept" yes "$([ -d "$V/.claude/worktrees/lore-proj-$(date +%Y-%m-%d)" ] && echo yes || echo no)"
bash "$LORE" push --vault "$V" >/dev/null 2>&1
check "landed, plain push: worktree dropped" no "$([ -d "$V/.claude/worktrees/lore-proj-$(date +%Y-%m-%d)" ] && echo yes || echo no)"

# 11. lore-push.lock held: skip, exit 0, unchanged, no status written
reset_gh; mkvault k "$AM"; V="$TMPROOT/k"; write "$V" projects/proj/status.md one
mkdir "$V/.git/lore-push.lock"; printf 'PID=%s\nAT=%s\n' "$$" "$(date +%s)" > "$V/.git/lore-push.lock/owner"
out="$(bash "$LORE" push --vault "$V" 2>"$TMPROOT/k.err")"; rc=$?
check "lock held: exit 0" 0 "$rc"; has "lock held: unchanged" "OUTCOME=unchanged" "$out"; has "lock held: CHANGED=no" "CHANGED=no" "$out"
has "lock held: stderr line" "lore: push already running; skipped" "$(cat "$TMPROOT/k.err")"
check "lock held: no status file" no "$([ -e "$V/.git/lore-push-status" ] && echo yes || echo no)"
check "lock held: gh untouched" 0 "$(wc -l < "$GH_LOG" | tr -d ' ')"
rm -rf "$V/.git/lore-push.lock"
bash "$LORE" push --vault "$V" >/dev/null 2>&1
check "lock released after push" no "$([ -e "$V/.git/lore-push.lock" ] && echo yes || echo no)"

# 12. post-commit detached push: state-only starts one (--no-drop), mixed does not
reset_gh; mkvault l "$AM"; V="$TMPROOT/l"
echo one >> "$V/projects/proj/status.md"
bash "$LORE" commit --vault "$V" --project proj --message m --paths projects/proj/status.md >/dev/null 2>&1
for _i in 1 2 3 4 5 6 7 8 9 10; do grep -q '^gh pr merge' "$GH_LOG" && break; sleep 1; done
check "post-commit: push merged state-only branch" 1 "$(grep -c '^gh pr merge' "$GH_LOG")"
check "post-commit: --no-drop keeps worktree" yes "$([ -d "$V/.claude/worktrees/lore-proj-$(date +%Y-%m-%d)" ] && echo yes || echo no)"
reset_gh; mkvault m "$AM"; V="$TMPROOT/m"
echo one >> "$V/projects/proj/status.md"; echo two >> "$V/INDEX.md"
bash "$LORE" commit --vault "$V" --project proj --message m --paths projects/proj/status.md INDEX.md >/dev/null 2>&1
sleep 3
check "post-commit: mixed branch starts no push" 0 "$(wc -l < "$GH_LOG" | tr -d ' ')"

# 13. merge-pending entry pruned when the branch is gone
reset_gh; mkvault n "$AM"; V="$TMPROOT/n"; write "$V" projects/proj/status.md one
MERGE_MODE=never bash "$LORE" push --vault "$V" >/dev/null 2>&1
check "pending: entry recorded" "$BR" "$(cat "$V/.git/lore-merge-pending" 2>/dev/null)"
git -C "$V" worktree remove --force "$V/.claude/worktrees/lore-proj-$(date +%Y-%m-%d)" >/dev/null 2>&1; git -C "$V" branch -D "$BR" >/dev/null 2>&1
unset MERGE_MODE; bash "$LORE" push --vault "$V" >/dev/null 2>&1
check "pending: pruned when branch gone" no "$([ -s "$V/.git/lore-merge-pending" ] && echo yes || echo no)"

# 14. (#709) a PR that never becomes mergeable: the merge step gives up within one
# SQUAD_FETCH_TIMEOUT (+2 s) counted from before the fetch/list work, not from the merge loop.
# The slow first open-PR lookup (1 s) ages the clock: a clock started at the loop would retry until ~6 s.
reset_gh; export MERGE_MODE=never; mkvault o "$AM"; V="$TMPROOT/o"; write "$V" projects/proj/status.md one
t0=$SECONDS; GH_LIST_DELAY=1 SQUAD_FETCH_TIMEOUT=3 bash "$LORE" push --vault "$V" >/dev/null 2>&1; el=$((SECONDS - t0))
[ "$el" -le 5 ] && ok "never mergeable: gave up within timeout + 2 s (${el}s)" || bad "never mergeable: took ${el}s (> 5)"
[ "$(grep -c '^gh pr merge' "$GH_LOG")" -ge 2 ] && ok "never mergeable: retried" || bad "never mergeable: not retried"
unset MERGE_MODE

echo "passed: $PASS failed: $FAIL"; [ "$FAIL" = 0 ]
