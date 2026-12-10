#!/usr/bin/env bash
# Tests claude/hooks/cody-checkpoint.sh (async SubagentStop hook, matcher cody):
# checkpoint line + progress.txt line derived from git evidence. Plain bash 3.2;
# needs jq. The vault is a fixture and `gh` is a fake.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MK="$REPO_ROOT/scripts/fixtures/make-fixture.sh"
command -v jq >/dev/null 2>&1 || { echo "jq required"; exit 1; }
. "$(dirname "$0")/lib/test-tmp.sh"
. "$(dirname "$0")/lib/lore-shim.sh"
test_tmp_init test-cody-checkpoint
FIXROOTS=""
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

mkdir -p "$TMPROOT/hooks" "$TMPROOT/fakebin"
mkdir -p "$TMPROOT/hooks/" "$TMPROOT/hooks/../core/hooks"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/{cody-checkpoint.sh,squad-incidents.sh} "$TMPROOT/hooks/"; test_lore_stub "$TMPROOT/hooks"
mkdir -p "$TMPROOT/lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-common.sh,squad-run.sh,squad-lore} "$TMPROOT/hooks/../core/hooks"
SUT="$TMPROOT/hooks/cody-checkpoint.sh"
test_lore_shim "$TMPROOT" "$TMPROOT/xdg"
# Fake gh: `pr list` prints "<number> <base>" when FAKE_PR is set, nothing otherwise.
printf '#!/bin/sh\n[ -n "$FAKE_PR" ] && echo "$FAKE_PR"\nexit 0\n' > "$TMPROOT/fakebin/gh"
chmod +x "$TMPROOT/fakebin/gh"
export PATH="$TMPROOT/fakebin:$PATH"
export SQUAD_INCIDENTS=off
GIT="git -c user.name=T -c user.email=t@example.com"

setup() {  # setup <mode>: sets F_ROOT F_PROJECT F_VAULT STATUS PROGRESS ENVF
  out="$("$MK" "$1")"
  F_ROOT="$(printf '%s\n' "$out" | sed -n 's/^FIXTURE_ROOT=//p')"
  F_PROJECT="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"
  F_VAULT="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"
  FIXROOTS="$FIXROOTS $F_ROOT"
  export SECOND_BRAIN_PATH="$F_VAULT"
  STATUS="$F_VAULT/projects/fixture/status.md"
  PROGRESS="$F_VAULT/projects/fixture/.squad/progress.txt"
  ENVF="$F_VAULT/projects/fixture/.squad/cody-checkpoint.env"
  printf -- '---\ntitle: s\n---\n# Status\nLast updated: 2099-01-01 00:00 by x\n\n## Goal\n\n## Last checkpoint\n\n## Context refs\n' > "$STATUS"
  git -C "$F_VAULT" init -q; git -C "$F_VAULT" add -A; $GIT -C "$F_VAULT" commit -q -m seed
}
commit_on() {  # commit_on <branch> <subject>
  git -C "$F_PROJECT" checkout -q -b "$1"
  echo x >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "$2"
}
run_hook_nofold() {  # run_hook_nofold [agent_type]: the hook alone, no fold afterwards
  printf '{"cwd":"%s","agent_type":"%s","agent_transcript_path":"%s/none.jsonl"}' "$F_PROJECT" "${1:-cody}" "$TMPROOT" | bash "$SUT" >/dev/null 2>&1
}
# run_hook: the hook, then the fold the next SessionStart would run (#424: the hook
# emits an event and never commits, so status.md changes only after a fold).
run_hook() {
  run_hook_nofold "$@"
  bash "$TMPROOT/hooks/lore" fold --vault "$F_VAULT" >/dev/null 2>&1
}
envval() { sed -n "s/^$1=//p" "$ENVF" 2>/dev/null; }

# 1. connected, PR open
setup connected
commit_on 296-x "[#296] add thing"
FAKE_PR="7 main" run_hook
grep -q 'PR #7 opened. Branch: 296-x @' "$STATUS" && ok "pr: checkpoint line in status.md" || bad "pr: checkpoint line"
check "pr: progress line" "[#296] $(date +%Y-%m-%d) resolved. PR: #7 (base: main). Notes: [#296] add thing" "$(cat "$PROGRESS" 2>/dev/null)"
check "pr: summary STATE" pr "$(envval STATE)"
check "pr: summary TREE" clean "$(envval TREE)"
check "pr: summary SHA" "$(git -C "$F_PROJECT" rev-parse --short HEAD)" "$(envval SHA)"
FAKE_PR="7 main" run_hook
check "pr: idempotent status" 1 "$(grep -c 'PR #7 opened' "$STATUS")"
check "pr: idempotent progress" 1 "$(wc -l < "$PROGRESS" | tr -d ' ')"
# status.md and progress.txt are committed by path; the summary .env stays untracked.
git -C "$F_VAULT" status --porcelain -- projects/fixture/status.md projects/fixture/.squad/progress.txt | grep -q . \
  && bad "pr: status.md and progress.txt committed" || ok "pr: status.md and progress.txt committed"

# 1b. #424: no fold in between. The summary and the progress line are readable at
#     once, the checkpoint is one event in the inbox, and nothing was committed.
setup connected
commit_on 296-w "[#296] direct"
HEAD_BEFORE="$(git -C "$F_VAULT" rev-parse HEAD)"
FAKE_PR="7 main" run_hook_nofold
check "no fold: summary SHA" "$(git -C "$F_PROJECT" rev-parse --short HEAD)" "$(envval SHA)"
check "no fold: progress line readable" "[#296] $(date +%Y-%m-%d) resolved. PR: #7 (base: main). Notes: [#296] direct" "$(cat "$PROGRESS" 2>/dev/null)"
check "no fold: one checkpoint event" 1 "$(grep -l '^KIND=checkpoint' "$F_VAULT"/projects/fixture/.squad/inbox/*.ev 2>/dev/null | wc -l | tr -d ' ')"
check "no fold: no vault commit" "$HEAD_BEFORE" "$(git -C "$F_VAULT" rev-parse HEAD)"
check "no fold: status.md untouched" 0 "$(grep -c 'PR #7 opened' "$STATUS")"
FAKE_PR="7 main" run_hook_nofold
check "no fold: repeat adds no second event" 1 "$(grep -l '^KIND=checkpoint' "$F_VAULT"/projects/fixture/.squad/inbox/*.ev 2>/dev/null | wc -l | tr -d ' ')"

# 2. connected, stopped with a commit, no PR (maxTurns): checkpoint line, no progress line
setup connected
commit_on 296-y "[#296] half done"
echo wip > "$F_PROJECT/wip.txt"
run_hook
grep -q 'committed @ .*no PR yet' "$STATUS" && ok "no PR: checkpoint line" || bad "no PR: checkpoint line"
[ -f "$PROGRESS" ] && bad "no PR: no progress line" || ok "no PR: no progress line"
check "no PR: summary STATE" committed "$(envval STATE)"
check "no PR: summary TREE" dirty "$(envval TREE)"

# 3. detached: ready for manual push
setup detached
commit_on 296-z "[#296] done"
run_hook
grep -q 'Branch 296-z ready for manual push @' "$STATUS" && ok "detached: checkpoint line" || bad "detached: checkpoint line"
check "detached: summary STATE" detached "$(envval STATE)"

# 4. no write: shared branch, no issue ID, other agent
setup connected
BEFORE="$(cat "$STATUS")"
run_hook; check "main branch: status unchanged" "$BEFORE" "$(cat "$STATUS")"
commit_on 296-q "no id here"
run_hook; check "no issue ID: status unchanged" "$BEFORE" "$(cat "$STATUS")"
echo y >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "[#296] with id"
run_hook reven; check "other agent: status unchanged" "$BEFORE" "$(cat "$STATUS")"
run_hook "agent-squad:cody"; grep -q 'no PR yet' "$STATUS" && ok "plugin-namespaced agent type matches" || bad "plugin-namespaced agent type matches"

# 4b. fresh branch cut from a stacked base whose tip carries another issue ID, no Cody commit,
#     no PR possible -> nothing recorded (connected and detached), stale summary removed
for _m in connected detached; do
  setup "$_m"
  git -C "$F_PROJECT" checkout -q -b stack
  echo s >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "[#293] stack tip"
  git -C "$F_PROJECT" checkout -q -b 296-fresh
  mkdir -p "$(dirname "$ENVF")"; echo STATE=old > "$ENVF"
  BEFORE="$(cat "$STATUS")"
  run_hook
  check "$_m stacked base, no Cody commit: status unchanged" "$BEFORE" "$(cat "$STATUS")"
  [ -f "$PROGRESS" ] && bad "$_m stacked base: no progress line" || ok "$_m stacked base: no progress line"
  [ -f "$ENVF" ] && bad "$_m stacked base: stale summary removed" || ok "$_m stacked base: stale summary removed"
done

# 4b2. guard (a) alone: same issue ID as the branch, but HEAD already sits on another branch
setup connected
git -C "$F_PROJECT" checkout -q -b other
echo s >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "[#296] earlier work"
git -C "$F_PROJECT" checkout -q -b 296-again
BEFORE="$(cat "$STATUS")"
run_hook
check "HEAD on another branch: status unchanged" "$BEFORE" "$(cat "$STATUS")"

# 4b3. positive: a real Cody commit on a fresh stacked branch IS recorded
setup connected
git -C "$F_PROJECT" checkout -q -b stack
echo s >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "[#293] stack tip"
git -C "$F_PROJECT" checkout -q -b 296-real
echo c >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "[#296] real work"
run_hook
grep -q 'Branch 296-real committed @ .*\[#296\] real work' "$STATUS" && ok "stacked branch, real commit: recorded" || bad "stacked branch, real commit: recorded"
check "stacked branch, real commit: summary ISSUE" "#296" "$(envval ISSUE)"

# 4b4. detached chain: one lead-named branch carries several issues' commits; the later one is recorded
for _m in detached connected; do
  setup "$_m"
  commit_on 12-reservations "[#12] reservations table"
  echo n >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "[#13] reservation form"
  run_hook
  grep -q 'Branch 12-reservations .*@ .*\[#13\] reservation form' "$STATUS" && ok "$_m chain: second issue commit recorded" || bad "$_m chain: second issue commit recorded"
  check "$_m chain: summary ISSUE" "#13" "$(envval ISSUE)"
done

# 4b5. HEAD also on its own branch at another remote, or on a fetched pull ref -> still recorded
for _ref in refs/remotes/upstream/296-rem refs/remotes/origin/pr/5 refs/remotes/upstream/pr/9; do
  setup connected
  commit_on 296-rem "[#296] real work"
  git -C "$F_PROJECT" update-ref "$_ref" HEAD
  run_hook
  grep -q 'Branch 296-rem committed @ .*\[#296\] real work' "$STATUS" && ok "$_ref: recorded" || bad "$_ref: recorded"
done

# 4c. progress dedupe matches on PR number, whatever follows the ID (dated form)
setup connected
commit_on 296-d "[#296] add thing"
mkdir -p "$(dirname "$PROGRESS")"; echo "[#296] 2026-10-24 resolved. PR: #7 (base: main). Notes: older" > "$PROGRESS"
FAKE_PR="7 main" run_hook
check "progress dedupe by PR number" 1 "$(wc -l < "$PROGRESS" | tr -d ' ')"

# 4c2. PR-mode vault: the current progress.txt is the lore worktree's copy; a line already
#      committed there (vault main lacks it) must not be appended again
setup connected
jq '. + {vault_main: "pr"}' "$F_VAULT/lore-config.json" > "$TMPROOT/cfg.json" && cp "$TMPROOT/cfg.json" "$F_VAULT/lore-config.json"; git -C "$F_VAULT" add lore-config.json; $GIT -C "$F_VAULT" commit -q -m cfg
commit_on 296-w "[#296] add thing"
mkdir -p "$(dirname "$PROGRESS")"
_wt="$( . "$TMPROOT/lore/hooks/lore-common.sh"; lore_vault_wt "$F_VAULT" fixture )"; [ -n "$_wt" ] && [ "$_wt" != "$REPO_ROOT" ] || { echo "FATAL: no lore worktree"; exit 2; }
mkdir -p "$_wt/projects/fixture/.squad"
echo "[#296] 2026-10-28 resolved. PR: #7 (base: main). Notes: from lore branch" >> "$_wt/projects/fixture/.squad/progress.txt"
git -C "$_wt" add -A; $GIT -C "$_wt" commit -q -m "lore: progress"
FAKE_PR="7 main" run_hook
check "pr mode: lore worktree line dedupes" 1 "$(grep -c '^\[#296\]' "$_wt/projects/fixture/.squad/progress.txt")"
check "pr mode: vault main copy untouched" 0 "$(cat "$PROGRESS" 2>/dev/null | grep -c '^\[#296\]')"

# 4c3. PR mode, no worktree yet: the dedupe falls back to vault main and the read creates
#      no branch and no worktree
setup connected
jq '. + {vault_main: "pr"}' "$F_VAULT/lore-config.json" > "$TMPROOT/cfg.json" && cp "$TMPROOT/cfg.json" "$F_VAULT/lore-config.json"; git -C "$F_VAULT" add lore-config.json; $GIT -C "$F_VAULT" commit -q -m cfg
commit_on 296-n "[#296] add thing"
mkdir -p "$(dirname "$PROGRESS")"
echo "[#296] 2026-10-28 resolved. PR: #7 (base: main). Notes: on main" > "$PROGRESS"
rm -f "$STATUS"  # the status note is a separate, legitimate vault write; keep it out of this check
FAKE_PR="7 main" run_hook_nofold
check "pr mode, no worktree: main copy dedupes" 1 "$(grep -c '^\[#296\]' "$PROGRESS")"
check "pr mode: working state lives in the session worktree (branch created)" 1 "$(git -C "$F_VAULT" branch --list 'lore/*' | wc -l | tr -d ' ')"
check "pr mode: session worktree created" 2 "$(git -C "$F_VAULT" worktree list | wc -l | tr -d ' ')"

# 4c4. local-only project in a PR-mode vault: no worktree lookup (a worktree copy holding the
#      line is ignored, so the line is appended to the main copy)
setup connected
jq '. + {vault_main: "pr"}' "$F_VAULT/lore-config.json" > "$TMPROOT/cfg.json" && cp "$TMPROOT/cfg.json" "$F_VAULT/lore-config.json"; git -C "$F_VAULT" add lore-config.json; $GIT -C "$F_VAULT" commit -q -m cfg
git -C "$F_VAULT" rm -q --cached projects/fixture/status.md; $GIT -C "$F_VAULT" commit -q -m untrack
printf 'projects/fixture/status.md\n' >> "$F_VAULT/.git/info/exclude"
commit_on 296-o "[#296] add thing"
mkdir -p "$(dirname "$PROGRESS")"
_wt="$( . "$TMPROOT/lore/hooks/lore-common.sh"; lore_vault_wt "$F_VAULT" fixture )"; [ -n "$_wt" ] && [ "$_wt" != "$REPO_ROOT" ] || { echo "FATAL: no lore worktree"; exit 2; }
mkdir -p "$_wt/projects/fixture/.squad"
echo "[#296] 2026-10-28 resolved. PR: #7 (base: main). Notes: from lore branch" >> "$_wt/projects/fixture/.squad/progress.txt"
FAKE_PR="7 main" run_hook
check "local-only: worktree copy not consulted" 1 "$(grep -c '^\[#296\]' "$PROGRESS" 2>/dev/null)"

# 4c5. PR mode: vault main holds an uncommitted line, the worktree copy lacks it -> no duplicate
setup connected
jq '. + {vault_main: "pr"}' "$F_VAULT/lore-config.json" > "$TMPROOT/cfg.json" && cp "$TMPROOT/cfg.json" "$F_VAULT/lore-config.json"; git -C "$F_VAULT" add lore-config.json; $GIT -C "$F_VAULT" commit -q -m cfg
commit_on 296-m "[#296] add thing"
_wt="$( . "$TMPROOT/lore/hooks/lore-common.sh"; lore_vault_wt "$F_VAULT" fixture )"; [ -n "$_wt" ] && [ "$_wt" != "$REPO_ROOT" ] || { echo "FATAL: no lore worktree"; exit 2; }
mkdir -p "$(dirname "$PROGRESS")"
echo "[#296] 2026-10-28 resolved. PR: #7 (base: main). Notes: uncommitted on main" > "$PROGRESS"
FAKE_PR="7 main" run_hook_nofold
check "pr mode: main-only line, no duplicate on main" 1 "$(grep -c '^\[#296\]' "$PROGRESS")"
grep -q '^\[#296\]' "$_wt/projects/fixture/.squad/progress.txt" 2>/dev/null && bad "pr mode: main-only line, nothing added to worktree" || ok "pr mode: main-only line, nothing added to worktree"

# 4c6. PR mode (#424): cody-checkpoint.env lands in the session worktree, the checkout stays
#      clean, so another session can switch it; the env is still readable via the worktree.
setup connected
jq '. + {vault_main: "pr"}' "$F_VAULT/lore-config.json" > "$TMPROOT/cfg.json" && cp "$TMPROOT/cfg.json" "$F_VAULT/lore-config.json"; git -C "$F_VAULT" add lore-config.json; $GIT -C "$F_VAULT" commit -q -m cfg
commit_on 296-e "[#296] env"
FAKE_PR="7 main" run_hook_nofold
[ -f "$ENVF" ] && bad "pr mode: env not in the vault checkout" || ok "pr mode: env not in the vault checkout"
_wenv="$(ls "$F_VAULT"/.claude/worktrees/lore-*/projects/fixture/.squad/cody-checkpoint.env 2>/dev/null | head -n 1)"
check "pr mode: env in the session worktree" "$(git -C "$F_PROJECT" rev-parse --short HEAD)" "$(sed -n 's/^SHA=//p' "$_wenv" 2>/dev/null)"
check "pr mode: checkout has no dirty file of ours" "" "$(git -C "$F_VAULT" status --porcelain -- projects | grep -v status.md)"
git -C "$F_VAULT" switch -qc lore/other-2026-11-03 && ok "pr mode: another session can switch the checkout" || bad "pr mode: another session can switch the checkout"

# 4d. vault commit is by path: an unrelated pre-staged vault file stays staged, out of the commit
setup connected
commit_on 296-p "[#296] add thing"
echo u > "$F_VAULT/unrelated.txt"; git -C "$F_VAULT" add unrelated.txt
FAKE_PR="7 main" run_hook
git -C "$F_VAULT" diff --cached --name-only | grep -qx unrelated.txt && ok "vault: unrelated file still staged" || bad "vault: unrelated file still staged"
git -C "$F_VAULT" log --name-only --format= | grep -q unrelated.txt && bad "vault: unrelated file not committed" || ok "vault: unrelated file not committed"
git -C "$F_VAULT" log --format=%s | grep -q '^\[lore\] .* fold ' && ok "vault: progress commit made" || bad "vault: progress commit made"

# 4e. local-only project (only status.md excluded, so the progress commit still happens):
#     the vault commit message carries no project name; a non-excluded control keeps it
setup connected
git -C "$F_VAULT" rm -q --cached projects/fixture/status.md; $GIT -C "$F_VAULT" commit -q -m untrack
printf 'projects/fixture/status.md\n' >> "$F_VAULT/.git/info/exclude"
commit_on 296-l "[#296] add thing"
FAKE_PR="7 main" run_hook
git -C "$F_VAULT" log --format=%s | grep -q '^\[lore\] local fold ' && ok "local-only: progress commit uses public name" || bad "local-only: progress commit uses public name"
git -C "$F_VAULT" log --format=%B | grep -q fixture && bad "local-only: name absent from git log" || ok "local-only: name absent from git log"
setup connected
commit_on 296-c "[#296] add thing"
FAKE_PR="7 main" run_hook
git -C "$F_VAULT" log --format=%s | grep -q '^\[lore\] fixture fold ' && ok "control: progress commit keeps name" || bad "control: progress commit keeps name"

# 4f. bare numeric ID in the subject ([283]) is normalised to [#283]: one progress line, summary ISSUE=#283
setup connected
commit_on 283-x "[283] add thing"
FAKE_PR="7 main" run_hook
check "bare ID: progress line normalised" "[#283] $(date +%Y-%m-%d) resolved. PR: #7 (base: main). Notes: [283] add thing" "$(cat "$PROGRESS" 2>/dev/null)"
check "bare ID: summary ISSUE" "#283" "$(envval ISSUE)"
# a legacy undated [283] line for the same PR counts as already recorded
echo "[283] resolved. PR: #7 (base: main). Notes: legacy" > "$PROGRESS"
FAKE_PR="7 main" run_hook
check "bare ID: legacy line dedupes" 1 "$(wc -l < "$PROGRESS" | tr -d ' ')"

# 4g. fix-round commit on a branch whose PR is already recorded: no second "opened" line, no second progress line
setup connected
commit_on 296-f "[#296] add thing"
FAKE_PR="7 main" run_hook
echo r >> "$F_PROJECT/f.txt"; git -C "$F_PROJECT" add f.txt; $GIT -C "$F_PROJECT" commit -q -m "[#296] address review"
FAKE_PR="7 main" run_hook
check "fix round: one 'PR #7 opened' line" 1 "$(grep -c 'PR #7 opened' "$STATUS")"
grep -q 'PR #7 updated. Branch: 296-f @ .*address review' "$STATUS" && ok "fix round: updated line" || bad "fix round: updated line"
check "fix round: one progress line" 1 "$(wc -l < "$PROGRESS" | tr -d ' ')"
check "fix round: summary SHA" "$(git -C "$F_PROJECT" rev-parse --short HEAD)" "$(envval SHA)"

# 4i. only issue-key shapes count as an ID: [WIP] records nothing, [ABC-12] is a key, [#N] dedupe is anchored to line start
setup connected
BEFORE="$(cat "$STATUS")"
commit_on 296-w "[WIP] add thing"
FAKE_PR="7 main" run_hook
check "non-key bracket: status unchanged" "$BEFORE" "$(cat "$STATUS")"
[ -s "$PROGRESS" ] && bad "non-key bracket: no progress line" || ok "non-key bracket: no progress line"
setup connected
commit_on 12-k "[ABC-12] add thing"
FAKE_PR="7 main" run_hook
check "letters-digits key: progress line" "[ABC-12] $(date +%Y-%m-%d) resolved. PR: #7 (base: main). Notes: [ABC-12] add thing" "$(cat "$PROGRESS" 2>/dev/null)"
setup connected
commit_on 296-a "[#296] add thing"
mkdir -p "$(dirname "$PROGRESS")"; echo "[#111] 2026-10-24 resolved. PR: #7 (base: main). Notes: [#296] mentioned only" > "$PROGRESS"
FAKE_PR="7 main" run_hook
check "dedupe anchored: ID inside Notes does not count" 2 "$(wc -l < "$PROGRESS" | tr -d ' ')"

# 4h. Cody prose: claim is a scripted step before the first edit and again before review; commits use [#N]
CODY="$REPO_ROOT/claude/agents/cody.md"
grep -q 'squad-labels.sh claim --issue' "$CODY" && ok "cody.md: claim step" || bad "cody.md: claim step"
check "cody.md: claim runs before review and again at PR time" 2 "$(grep -c 'squad-labels.sh claim --issue' "$CODY")"
check "cody.md: re-claim and review each handle exit 20" 2 "$(awk '/claim --issue <n>/{f=1} f&&/^ *\| 20 \|/{c++} END{print c+0}' "$CODY")"
grep -q 'git commit -m "\[#<issue-number>\]' "$CODY" && ok "cody.md: commit subject uses [#N]" || bad "cody.md: commit subject uses [#N]"

# 4i. #505: WIP checkpoint rule in Cody, stall/resume in Ralph 2b, Size marker in Chisel
grep -q 'wip: <what is done>' "$CODY" && ok "cody.md: wip checkpoint subject" || bad "cody.md: wip checkpoint subject"
grep -q 'each acceptance criterion you complete' "$CODY" && ok "cody.md: commit per criterion" || bad "cody.md: commit per criterion"
RALPH="$REPO_ROOT/claude/skills/ralph/SKILL.md"
grep -q 'Making checkpoints costs no attempts' "$RALPH" && ok "ralph: checkpoints cost no attempts" || bad "ralph: checkpoints cost no attempts"
grep -q 'is still a stall and costs one `Attempts`' "$RALPH" && ok "ralph: wip stall costs one attempt" || bad "ralph: wip stall costs one attempt"
grep -q 'Never amend a `wip` commit' "$CODY" && ok "cody.md: wip never amended" || bad "cody.md: wip never amended"
! grep -q 'turn budget: 80' "$RALPH" && ok "ralph: no phantom turn budget" || bad "ralph: no phantom turn budget"
grep -q 'Size: large' "$RALPH" && ok "ralph: reads Size: large" || bad "ralph: reads Size: large"
grep -q 'Size: large' "$REPO_ROOT/claude/modules/readiness/skills/chisel/SKILL.md" && ok "chisel: Size marker" || bad "chisel: Size marker"

# 4b. no Lore shim (empty HOME and XDG): exit 20 and the fix message on stderr
NOSHIM="$TMPROOT/noshim"; mkdir -p "$NOSHIM"
RC=0; printf '{"cwd":"%s","agent_type":"cody"}' "$TMPROOT" \
  | env -i PATH="$PATH" HOME="$NOSHIM" XDG_DATA_HOME="$NOSHIM" bash "$SUT" >/dev/null 2>"$TMPROOT/noshim.err" || RC=$?
check "no shim: exits 20" 20 "$RC"
grep -q 'install or enable the lore plugin' "$TMPROOT/noshim.err" && ok "no shim: fix message on stderr" || bad "no shim: fix message on stderr"

# 4c. lore resolve fails with an exit other than 20: one stderr line names the exit, hook exits 0 (#623)
RF="$TMPROOT/resolvefail"; mkdir -p "$RF/xdg/lore/bin" "$RF/plug/hooks"
printf '#!/bin/sh\necho "resolve broke" >&2\nexit 10\n' > "$RF/plug/hooks/lore"; chmod 755 "$RF/plug/hooks/lore"
printf '#!/bin/sh\nLORE_PLUGIN_DIR='"'%s'"'\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$RF/plug" > "$RF/xdg/lore/bin/lore"; chmod 755 "$RF/xdg/lore/bin/lore"
RC=0; printf '{"cwd":"%s","agent_type":"cody"}' "$TMPROOT" \
  | env -i PATH="$PATH" HOME="$RF" XDG_DATA_HOME="$RF/xdg" bash "$SUT" >"$TMPROOT/rf.out" 2>"$TMPROOT/rf.err" || RC=$?
check "resolve failed: exits 0" 0 "$RC"
grep -qx 'squad: lore resolve failed (exit 10); update the lore plugin' "$TMPROOT/rf.err" \
  && ok "resolve failed: stderr line names the exit" || bad "resolve failed: stderr [$(cat "$TMPROOT/rf.err")]"
check "resolve failed: no stdout" "" "$(cat "$TMPROOT/rf.out")"

# 4d. Lore vanishes between resolve and the checkpoint event (event exits 20 with the fix message):
#     the hook does not drop it silently, it passes the message through and exits 20
setup connected
commit_on 296-nolore "[#296] work"
EV="$TMPROOT/evmiss"; mkdir -p "$EV/xdg/lore/bin" "$EV/plug/hooks"
printf '#!/bin/sh\n[ "$1" = event ] && { echo "lore plugin not installed or not enabled: install or enable the lore plugin, then run /lore start" >&2; exit 20; }\nexec "%s/hooks/lore" "$@"\n' "$TMPROOT" > "$EV/plug/hooks/lore"; chmod 755 "$EV/plug/hooks/lore"
printf '#!/bin/sh\nLORE_PLUGIN_DIR='"'%s'"'\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$EV/plug" > "$EV/xdg/lore/bin/lore"; chmod 755 "$EV/xdg/lore/bin/lore"
RC=0; printf '{"cwd":"%s","agent_type":"cody"}' "$F_PROJECT" \
  | XDG_DATA_HOME="$EV/xdg" bash "$SUT" >"$TMPROOT/ev.out" 2>"$TMPROOT/ev.err" || RC=$?
check "event, lore missing: exits 20" 20 "$RC"
grep -q 'install or enable the lore plugin' "$TMPROOT/ev.err" && ok "event, lore missing: fix message on stderr" || bad "event, lore missing: stderr [$(cat "$TMPROOT/ev.err")]"

# 5. exits 0 on garbage input
RC=0; printf 'not json' | bash "$SUT" >/dev/null 2>&1 || RC=$?
check "garbage input exits 0" 0 "$RC"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
