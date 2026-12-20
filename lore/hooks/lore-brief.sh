#!/usr/bin/env bash
# lore-brief.sh -- `lore brief` (#826): the inputs of a short, ranked start-of-session brief,
# gathered token-light and read-only. The script collects; the agent only ranks and writes, in at
# most BRIEF_MAX_LINES lines (lore/agents/lore.md). Built on `lore next` (#814). Bash 3.2.
#
# Usage: lore-brief.sh [--vault <dir>] [--today YYYY-MM-DD] [--no-gh]
#        lore-brief.sh --check <file> [--vault <dir>]
# Config (lore-config.json, lore-config.local.json wins), all optional:
#   brief.critical_path  vault-relative note (a roadmap, a learning map); none by default
#   brief.exclude        projects left out of the brief (list), on top of archived, paused, clients
#   brief.window_days    dated items due within this many days from today (default 21)
#   brief.max_lines      line budget of the written brief (default 15)
# Output (SCRIPT_CONTRACT.md):
#   BRIEF_MAX_LINES=<n>  BRIEF_WINDOW_DAYS=<n>  BRIEF_TODAY=<date>
#   BRIEF_CRITICAL_PATH=<note path>        only when configured and the note exists
#   BRIEF_CP_ITEM=<text>                   the ACTION lines, else the list items, of that note (at most 12)
#   BRIEF_CP_OWNER=<project>|<date>|<text> owner ACTIONs of the projects the note links (projects/<name>/)
#   BRIEF_DUE=<project>|<ACTION|RESULT>|<owner|agent|->|<date>|<text>   dated, date <= today + window (overdue included)
#   BRIEF_OVER_BUDGET=<project>|<words>    status.md over 300 words
#   BRIEF_WORKTREE=<repo>|<branch>|<MERGED|CLOSED>   worktree whose PR is settled (lore_pr_state, as `lore tidy`); never removed here
#   BRIEF_TOTAL=<critical-path owner actions>|<due>|<housekeeping>
# --check <file>: exit 0 when the file has at most max_lines non-blank lines, 10 when it has more
# (BRIEF_LINES=<n> printed either way). Exit: 0 done, 2 usage, 10 over the line budget, 20 vault failed.
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"
# shellcheck source=lore-next.sh
. "$HOOK_DIR/lore-next.sh"

usage="usage: lore brief [--vault <dir>] [--today YYYY-MM-DD] [--no-gh] | lore brief --check <file>"
VAULT=""; TODAY=""; GH=1; CHECK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --vault) [ $# -ge 2 ] || lore_fail 2 "$usage"; VAULT="$2"; shift 2 ;;
    --today) [ $# -ge 2 ] || lore_fail 2 "$usage"; TODAY="$2"; shift 2 ;;
    --check) [ $# -ge 2 ] || lore_fail 2 "$usage"; CHECK="$2"; shift 2 ;;
    --no-gh) GH=0; shift ;;
    *) lore_fail 2 "$usage" ;;
  esac
done
case "$TODAY" in ""|[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) lore_fail 2 "$usage" ;; esac
if [ -z "$VAULT" ]; then lore_resolve || exit 20; VAULT="$VAULT_PATH"; fi
[ -d "$VAULT" ] || lore_fail 20 "vault not found: $VAULT"
# brief.exclude and the worktree repos live in the config: without jq they would be ignored and an
# excluded (client) project could leak into the brief, so fail closed.
if [ -f "$VAULT/lore-config.json" ] || [ -f "$VAULT/lore-config.local.json" ]; then
  command -v jq >/dev/null 2>&1 || lore_fail 20 "jq is required to read lore-config.json (brief.exclude would be ignored)"
fi

# brief_cfg <key> [list]: brief.<key> from the configs, the first file that has it; a list prints one per line.
brief_cfg() {
  local f out
  for f in "$VAULT/lore-config.local.json" "$VAULT/lore-config.json"; do
    [ -f "$f" ] || continue
    out="$(jq -r --arg k "$1" '.brief[$k]? | if . == null then empty elif type == "array" then .[] else . end | scalars | tostring' "$f" 2>/dev/null)"
    [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
  done
  return 0
}
posint() { case "$2" in ""|*[!0-9]*|0) echo "$1" ;; *) echo "$2" ;; esac; }
MAX="$(posint 15 "$(brief_cfg max_lines | head -1)")"
WIN="$(posint 21 "$(brief_cfg window_days | head -1)")"

if [ -n "$CHECK" ]; then
  [ -f "$CHECK" ] || lore_fail 2 "no such file: $CHECK"
  n="$(grep -c '[^[:space:]]' "$CHECK")"
  lore_emit BRIEF_LINES "$n|$MAX"
  [ "$n" -le "$MAX" ] || exit 10
  exit 0
fi

[ -n "$TODAY" ] || TODAY="$(date +%Y-%m-%d)"
LIMIT="$(date -j -v+"${WIN}"d -f %Y-%m-%d "$TODAY" +%Y-%m-%d 2>/dev/null || date -d "$TODAY + $WIN days" +%Y-%m-%d 2>/dev/null)"
[ -n "$LIMIT" ] || lore_fail 2 "cannot compute the window from $TODAY"
EXCL="$(brief_cfg exclude)"
excluded() { [ -n "$EXCL" ] && printf '%s\n' "$EXCL" | grep -qxF -- "$1"; }

lore_emit BRIEF_MAX_LINES "$MAX"; lore_emit BRIEF_WINDOW_DAYS "$WIN"; lore_emit BRIEF_TODAY "$TODAY"
ROWS="$(lore_next_collect "$VAULT")"
CPN=0; DUE=0; HK=0

# 1. Critical path: the configured note, and the owner actions of the projects it concerns.
CP="$(brief_cfg critical_path | head -1)"
case "$CP" in /*|*..*) CP="" ;; esac
if [ -n "$CP" ] && [ -f "$VAULT/$CP" ]; then
  lore_emit BRIEF_CRITICAL_PATH "$CP"
  awk '
    /^ACTION:/ { a[++na] = $0; sub(/^ACTION:[ ]*/, "", a[na]) }
    /^[ ]*([-*]|[0-9]+\.) / { b[++nb] = $0; sub(/^[ ]*([-*]|[0-9]+\.)[ ]+/, "", b[nb]) }
    END { if (na) { for (i = 1; i <= na && i <= 12; i++) print a[i] } else for (i = 1; i <= nb && i <= 12; i++) print b[i] }' "$VAULT/$CP" |
  while IFS= read -r t; do lore_emit BRIEF_CP_ITEM "$t"; done
  while IFS=$'\037' read -r proj kind who date text; do
    [ -n "$proj" ] && [ "$who" = owner ] || continue
    excluded "$proj" && continue
    # only a link to projects/<name>/ counts: a bare-word match misfires on short names ("api", "web")
    grep -qF -- "projects/$proj/" "$VAULT/$CP" || continue
    lore_emit BRIEF_CP_OWNER "$proj|$date|$text"; CPN=$((CPN + 1))
  done <<BR_ROWS
$ROWS
BR_ROWS
fi

# 2. Dated items inside the window, overdue ones included.
while IFS=$'\037' read -r proj kind who date text; do
  [ -n "$proj" ] && [ -n "$date" ] || continue
  excluded "$proj" && continue
  [ "$date" \> "$LIMIT" ] && continue
  lore_emit BRIEF_DUE "$proj|$kind|$who|$date|$text"; DUE=$((DUE + 1))
done <<BR_ROWS
$ROWS
BR_ROWS

# 3. Housekeeping: over-budget statuses (the word count `lore check` uses), settled worktrees.
clients="$(lore_next_config "$VAULT" clients)"
for d in "$VAULT"/projects/*/; do
  name="$(basename "$d")"; st="$d/status.md"
  [ -f "$st" ] || continue
  excluded "$name" && continue
  printf '%s\n' "$clients" | grep -qxF -- "$name" && continue
  lore_local_only "$VAULT" "$name" && continue
  tags="$(awk 'NR == 1 && !/^---/ { exit } /^tags:/ { print; exit }' "$st")"
  case "$tags" in *archived*|*paused*) continue ;; esac
  w="$(wc -w < "$st" | tr -d ' ')"
  # TODO(#849, PR #855): use lore_status_words_max instead of this hard-coded budget once it merges.
  [ "$w" -gt 300 ] && { lore_emit BRIEF_OVER_BUDGET "$name|$w"; HK=$((HK + 1)); }
done

if [ "$GH" = 1 ] && command -v gh >/dev/null 2>&1; then
  HERE="$(pwd -P)"
  repos="vault|$VAULT"
  for f in "$VAULT/lore-config.local.json" "$VAULT/lore-config.json"; do
    [ -s "$f" ] || continue
    while IFS="$(printf '\t')" read -r root pname; do
      [ -n "$root" ] && [ -d "$root" ] && git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || continue
      excluded "$pname" && continue
      repos="${repos}
${pname:-$(basename "$root")}|$root"
    done < <(jq -r '.projects // {} | to_entries[] | [.key, .value] | @tsv' "$f" 2>/dev/null)
  done
  while IFS='|' read -r rname rdir; do
    [ -n "$rdir" ] || continue
    _wt=""; _idx=0
    while IFS= read -r l; do
      case "$l" in
        "worktree "*) _wt="${l#worktree }"; _idx=$((_idx + 1)) ;;
        "branch "*)
          [ "$_idx" -gt 1 ] && [ -d "$_wt" ] || continue
          b="${l#branch refs/heads/}"
          case "$HERE/" in "$(cd "$_wt" && pwd -P)"/*) continue ;; esac
          ps="$(lore_pr_state "$rdir" "$b")"
          case "$ps" in MERGED|CLOSED) lore_emit BRIEF_WORKTREE "$rname|$b|$ps"; HK=$((HK + 1)) ;; esac ;;
      esac
    done < <(git -C "$rdir" worktree list --porcelain 2>/dev/null)
  done <<BR_REPOS
$repos
BR_REPOS
fi
lore_emit BRIEF_TOTAL "$CPN|$DUE|$HK"
