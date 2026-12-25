#!/usr/bin/env bash
# vault-pr.sh -- vault commits and the session-end PR when the vault's main takes
# changes only through pull requests (#350). Thin wrapper over lore-common.sh
# (lore_vault_finish; commits go through `lore commit`). Contract: SCRIPT_CONTRACT.md.
#
# Usage: vault-pr.sh commit "<message>" <vault-relative path>...
#        vault-pr.sh finish
# `commit` commits the paths Lore wrote (on the lore/<project>-<date> branch in PR
# mode, see lore-config.json "vault_main"). `finish` pushes that branch and opens
# or updates its PR when the vault is in PR mode and has an origin remote, in either
# tracker mode; local-only projects never push. Without gh the branch is pushed and
# a stderr notice names the manual PR step.
# Stdout: OUTCOME=applied|unchanged  CHANGED=yes|no (commit applied: this call made a
# commit and no path is left; unchanged: stderr names each path left uncommitted and
# where it was looked for, CHANGED=yes when the others were committed; finish
# unchanged: nothing pushed and no PR created)
# Exit: 0 ok, 2 usage, 20 resolution, push or PR failure.
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"

CMD="${1:-}"; [ $# -gt 0 ] && shift
lore_resolve || exit 20
V="$VAULT_PATH"
git -C "$V" rev-parse --git-dir >/dev/null 2>&1 || { lore_emit OUTCOME unchanged; lore_emit CHANGED no; exit 0; }
case "$CMD" in
  commit)
    [ $# -ge 2 ] || lore_fail 2 "usage: vault-pr.sh commit \"<message>\" <path>..."
    MSG="$1"; shift
    # The project whose session worktree holds the write, whatever the cwd (#662): the one
    # the paths name, the cwd's, then any open one. None holds it: the cwd's.
    NAMED="$(printf '%s\n' "$@" | sed -n 's|^projects/\([^/]*\)/.*|\1|p' | sort -u)"
    case "$NAMED" in *$'\n'*) NAMED="" ;; esac
    PROJ=""
    while IFS= read -r c; do
      [ -z "$PROJ" ] && [ -n "$c" ] || continue
      while IFS= read -r wt; do
        [ -n "$wt" ] && [ -n "$(git -C "$wt" status --porcelain -- "$@" 2>/dev/null)" ] && PROJ="$c"
      done < <(lore_vault_wt_existing "$V" "$c" 2>/dev/null)
    done <<EOL
$NAMED
${DISPLAY_NAME:-}
$(ls -d "$V"/.claude/worktrees/lore-* 2>/dev/null | sed -n 's|.*/lore-\(.*\)-[0-9]\{4\}-[0-9][0-9]-[0-9][0-9]\(-[0-9]*\)\{0,1\}$|\1|p')
EOL
    PROJ="${PROJ:-${DISPLAY_NAME:-$NAMED}}"
    [ -n "$PROJ" ] || lore_fail 10 "no project mapped for ${PROJECT_ROOT:-$PWD}; nothing committed (run /seed or /lore start)"
    OUT="$(bash "$HOOK_DIR/lore" commit --vault "$V" --project "$PROJ" --message "$MSG" --paths "$@")"; rc=$?
    # Exit 10 with COMMIT=none is "nothing to commit"; any other failure is one.
    [ "$rc" = 0 ] || { [ "$rc" = 10 ] && printf '%s\n' "$OUT" | grep -qx 'COMMIT=none'; } || exit 20
    # Only the committer's own `git commit` counts: a moved HEAD could be another writer's.
    MADE=no; printf '%s\n' "$OUT" | grep -qx 'OUTCOME=applied' && MADE=yes
    DIRS=("$V")
    while IFS= read -r wt; do
      [ -z "$wt" ] || DIRS[${#DIRS[@]}]="$wt"
    done < <(lore_vault_wt_existing "$V" "$PROJ" 2>/dev/null)
    # Off its default branch, a PR-mode checkout belongs to another session (#422).
    if [ "${#DIRS[@]}" -gt 1 ] && lore_vault_offdefault "$V" && lore_vault_pr_mode_any "$V"; then
      DIRS=("${DIRS[@]:1}")
    fi
    LEFT=no
    for p in "$@"; do lore_vault_left "$p" "${DIRS[@]}" || LEFT=yes; done
    if [ "$MADE" = yes ] && [ "$LEFT" = no ]; then lore_emit OUTCOME applied; else lore_emit OUTCOME unchanged; fi
    lore_emit CHANGED "$MADE"
    ;;
  finish)
    lore_vault_finish "$V" || exit 20
    if [ "${SQUAD_VAULT_PUSHED:-0}" -gt 0 ]; then
      lore_emit OUTCOME applied; lore_emit CHANGED yes
    else
      lore_emit OUTCOME unchanged; lore_emit CHANGED no
    fi
    ;;
  *) lore_fail 2 "usage: vault-pr.sh commit \"<message>\" <path>... | finish" ;;
esac
exit 0
