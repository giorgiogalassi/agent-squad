#!/usr/bin/env bash
# lore-tidy.sh -- `lore tidy` (#816): cleanup without a checkpoint. Lists open PRs, worktrees
# and uncommitted files in the vault and in every mapped project repo, acts only on settled
# state and prints one row per repo. Contract: SCRIPT_CONTRACT.md. Bash 3.2.
#
# Usage: lore-tidy.sh [--vault <dir>] [--merge [<repo>#]<n>]...
#   --merge   the PRs the user named. A ready PR (approved, checks green, mergeable, not a
#             draft) that is named is merged (gh pr merge --squash, never --admin or --force);
#             any other PR is only listed. A bare <n> merges only when exactly one repo has
#             a ready PR with that number. <repo> is `vault` or the mapped project name.
# Acts on:  a linked worktree whose branch's PR is MERGED or CLOSED (state by tip, see
#           lore_pr_state) is removed with its local branch, never forced: uncommitted
#           changes keep it and it is reported. A local branch without worktree whose PR
#           is settled is deleted. The worktree the command runs in, the main worktree and
#           any branch with an open PR, no PR or an unknown state are never touched.
# Writes nothing to status.md, decisions.md or session.log and takes no checkpoint, so a
# second run changes nothing and prints the same rows.
# Stdout KEY=value lines: TIDY_PR=<repo>|<n>|ready|waiting|<reason>   TIDY_MERGED=<repo>|<n>
#   TIDY_WT=<repo>|<branch>|<pr state>|removed|kept <reason>
#   TIDY_BRANCH=<repo>|<branch>|<pr state>|deleted|kept   TIDY_UNCOMMITTED=<repo>|<n>
#   TIDY_NEEDS=<repo>|<what>   TIDY_ROW=<repo>|ready|waiting|removed|uncommitted|needs
#   TIDY_NOTE=<text>   then OUTCOME=applied|unchanged and CHANGED=yes|no.
# Exit: 0 done (findings are not failures), 2 usage, 20 vault resolution failed.
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"

VAULT=""; MERGES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --vault) [ $# -ge 2 ] || lore_fail 2 "--vault needs a value"; VAULT="$2"; shift 2 ;;
    --merge) [ $# -ge 2 ] || lore_fail 2 "--merge needs a value"
             case "$2" in *[!A-Za-z0-9_.#-]*|'') lore_fail 2 "--merge takes <n> or <repo>#<n>" ;; esac
             MERGES="${MERGES}${2}
"; shift 2 ;;
    *) lore_fail 2 "usage: lore tidy [--vault <dir>] [--merge [<repo>#]<n>]..." ;;
  esac
done
if [ -z "$VAULT" ]; then lore_resolve || exit 20; VAULT="$VAULT_PATH"; fi
[ -d "$VAULT" ] || lore_fail 20 "vault not found: $VAULT"

HERE="$(pwd -P)"
CHANGED=no
HAVE_GH=1; command -v gh >/dev/null 2>&1 || HAVE_GH=0
[ "$HAVE_GH" = 1 ] || lore_emit TIDY_NOTE "gh not available: PRs are not listed and no worktree is removed"

# Repos: the vault, then every existing git checkout mapped in the vault's configs.
REPOS="vault|$VAULT"
for f in "$VAULT/lore-config.local.json" "$VAULT/lore-config.json"; do
  [ -s "$f" ] || continue
  while IFS="$(printf '\t')" read -r root name; do
    [ -n "$root" ] && [ -d "$root" ] || continue
    git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || continue
    case "
$REPOS
" in *"|$root
"*) continue ;; esac
    REPOS="${REPOS}
${name:-$(basename "$root")}|$root"
  done < <(jq -r '.projects // {} | to_entries[] | [.key, .value] | @tsv' "$f" 2>/dev/null)
done

# named <repo> <n>: 0 when --merge names this PR (repo-qualified, or a bare number that is
# unambiguous across the ready PRs of all repos, counted in READY_NUMS).
named() {
  case "
$MERGES" in *"
$1#$2
"*) return 0 ;; esac
  case "
$MERGES" in *"
$2
"*) [ "$(printf '%s\n' "$READY_NUMS" | grep -cx "$2")" = 1 ] && return 0 ;; esac
  return 1
}

# ambiguous <n>: 0 when --merge names this bare number and it is ready in several repos.
ambiguous() {
  case "
$MERGES" in *"
$1
"*) [ "$(printf '%s\n' "$READY_NUMS" | grep -cx "$1")" -gt 1 ] ;; *) return 1 ;; esac
}
# ready_ids_for <n>: the <repo>#<n> of every ready PR with that number.
ready_ids_for() { printf '%s\n' "$READY_IDS" | tr ',' '\n' | sed 's/^ //' | grep "#$1\$" | paste -sd, - | sed 's/,/, /g'; }

# pr_rows <repo-dir>: one TSV row per open PR: number, ready|waiting, reason.
PR_JQ='.[] | (.statusCheckRollup // [] | map((if (.conclusion // "") != "" then .conclusion else (.state // .status // "") end) | ascii_upcase)) as $c
  | (if any($c[]; . == "FAILURE" or . == "ERROR" or . == "TIMED_OUT" or . == "CANCELLED" or . == "ACTION_REQUIRED" or . == "STARTUP_FAILURE") then "failing"
     elif any($c[]; . == "" or . == "PENDING" or . == "IN_PROGRESS" or . == "QUEUED" or . == "EXPECTED" or . == "WAITING") then "pending"
     else "green" end) as $ci
  | [(.reviewDecision // "") | if . == "" then "none" else ascii_downcase end] as $rv
  | [ (if .isDraft then "draft" else empty end),
      (if $rv[0] != "approved" then "review " + $rv[0] else empty end),
      (if $ci != "green" then "ci " + $ci else empty end),
      (if .mergeable != "MERGEABLE" then "mergeable " + ((.mergeable // "unknown") | ascii_downcase) else empty end) ] as $why
  | [(.number | tostring), (if ($why | length) == 0 then "ready" else "waiting" end), ($why | join(", "))] | @tsv'
pr_rows() {
  lore_vault_bounded_gh "$1" pr list --state open --limit 100 \
    --json number,isDraft,reviewDecision,mergeable,statusCheckRollup 2>/dev/null \
    | jq -r "$PR_JQ" 2>/dev/null
}

# First pass: how many repos have a ready PR with each number (for bare --merge numbers).
READY_NUMS=""; READY_IDS=""
if [ "$HAVE_GH" = 1 ] && [ -n "$MERGES" ]; then
  while IFS='|' read -r _n dir; do
    [ -n "$dir" ] || continue
    while IFS="$(printf '\t')" read -r num st _w; do
      [ "$st" = ready ] && { READY_NUMS="${READY_NUMS}${num}
"; READY_IDS="${READY_IDS}${READY_IDS:+, }${_n}#${num}"; }
    done < <(pr_rows "$dir")
  done <<EOR
$REPOS
EOR
fi

while IFS='|' read -r NAME DIR; do
  [ -n "$DIR" ] || continue
  READY=0; WAIT=0; REMOVED=0; NEEDS=0
  need() { lore_emit TIDY_NEEDS "$NAME|$1"; NEEDS=$((NEEDS + 1)); }

  # 1. Open PRs.
  if [ "$HAVE_GH" = 1 ]; then
    while IFS="$(printf '\t')" read -r num st why; do
      [ -n "$num" ] || continue
      if [ "$st" = ready ]; then
        if named "$NAME" "$num"; then
          if ( cd "$DIR" && gh pr merge "$num" --squash >/dev/null 2>&1 ); then
            lore_emit TIDY_MERGED "$NAME|$num"; CHANGED=yes; continue
          fi
          need "PR #$num: merge failed"
        elif ambiguous "$num"; then
          # Fail safe: a bare number ready in several repos is never merged; say why.
          need "PR #$num: --merge $num is ambiguous (ready in: $(ready_ids_for "$num")); use --merge <repo>#$num"
        fi
        READY=$((READY + 1)); lore_emit TIDY_PR "$NAME|$num|ready|"
      else
        WAIT=$((WAIT + 1)); lore_emit TIDY_PR "$NAME|$num|waiting|$why"
        named "$NAME" "$num" && need "PR #$num named but not mergeable yet: $why"
      fi
    done < <(pr_rows "$DIR")
  fi

  # 2. Worktrees (never the main one, never the one this command runs in) and their PRs.
  _wt=""; _idx=0; _main=0
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) _wt="${l#worktree }"; _main=0; [ "$_idx" = 0 ] && _main=1; _idx=$((_idx + 1)) ;;
      "branch "*)
        b="${l#branch refs/heads/}"
        [ "$_main" = 1 ] && continue
        [ -d "$_wt" ] || continue
        real="$(cd "$_wt" && pwd -P)"
        case "$HERE/" in "$real"/*) lore_emit TIDY_WT "$NAME|$b|-|kept|this session runs here"; continue ;; esac
        [ "$HAVE_GH" = 1 ] || continue
        ps="$(lore_pr_state "$DIR" "$b")"
        case "$ps" in
          MERGED|CLOSED)
            dirty="$(lore_wt_dirty_count "$_wt")"
            if [ "${dirty:-0}" -gt 0 ]; then
              lore_emit TIDY_WT "$NAME|$b|$ps|kept|uncommitted changes: $dirty files"
              need "worktree $b has $dirty uncommitted files (PR $ps)"
            elif lore_vault_drop "$DIR" "$_wt" "$b" 2>/dev/null; then
              lore_emit TIDY_WT "$NAME|$b|$ps|removed|"; REMOVED=$((REMOVED + 1)); CHANGED=yes
            else
              lore_emit TIDY_WT "$NAME|$b|$ps|kept|remove refused"; need "worktree $b could not be removed"
            fi ;;
          AHEAD) lore_emit TIDY_WT "$NAME|$b|$ps|kept|commits after the finished PR"; need "branch $b has commits after its finished PR" ;;
          *) lore_emit TIDY_WT "$NAME|$b|$ps|kept|" ;;
        esac ;;
    esac
  done < <(git -C "$DIR" worktree list --porcelain 2>/dev/null)

  # 3. Local branches without a worktree whose PR is settled. A branch that is checked
  # out anywhere (re-read after the removals above) is left to its worktree.
  if [ "$HAVE_GH" = 1 ]; then
    CHECKED="$(git -C "$DIR" worktree list --porcelain 2>/dev/null | sed -n 's|^branch refs/heads/||p')"
    while IFS= read -r b; do
      [ -n "$b" ] || continue
      case "
$CHECKED
" in *"
$b
"*) continue ;; esac
      ps="$(lore_pr_state "$DIR" "$b")"
      case "$ps" in
        MERGED|CLOSED)
          git -C "$DIR" branch -D "$b" >/dev/null 2>&1 \
            && { lore_emit TIDY_BRANCH "$NAME|$b|$ps|deleted"; REMOVED=$((REMOVED + 1)); CHANGED=yes; } ;;
        AHEAD) need "branch $b has commits after its finished PR" ;;
      esac
    done < <(git -C "$DIR" for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null)
  fi

  # 4. Uncommitted files in the checkout itself.
  UNC="$(lore_wt_dirty_count "$DIR")"
  [ "${UNC:-0}" -gt 0 ] && { lore_emit TIDY_UNCOMMITTED "$NAME|$UNC"; need "$UNC uncommitted files"; }

  lore_emit TIDY_ROW "$NAME|$READY|$WAIT|$REMOVED|${UNC:-0}|$NEEDS"
done <<EOR
$REPOS
EOR

if [ "$CHANGED" = yes ]; then lore_emit OUTCOME applied; else lore_emit OUTCOME unchanged; fi
lore_emit CHANGED "$CHANGED"
exit 0
