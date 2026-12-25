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
# where it was looked for. unchanged with CHANGED=yes: some paths were committed,
# stderr names the rest. finish unchanged: nothing pushed and no PR created)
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
    # Which project commits (#662). A write in the checkout is this call's: it goes to the
    # project the paths name, else the cwd's, and no other worktree is taken over. Only when
    # the checkout holds none: the worktree of the named project, the cwd's, or the one other
    # project holding the write. Several others: no guess, nothing is committed.
    NAMED="$(printf '%s\n' "$@" | sed -n 's|^projects/\([^/]*\)/.*|\1|p' | sort -u)"
    case "$NAMED" in *$'\n'*) NAMED="" ;; esac
    # Off its default branch, a PR-mode checkout belongs to another session (#422).
    OFF=no; lore_vault_offdefault "$V" && lore_vault_pr_mode_any "$V" && OFF=yes
    # dirty <checkout> <path>...: 0 when it holds an uncommitted change of one of them.
    dirty() {
      local d="$1" f; shift
      for f in "$@"; do [ -z "$(git -C "$d" status --porcelain -- "$f" 2>/dev/null)" ] || return 0; done
      return 1
    }
    # held <project> <path>...: 0 when one of its session worktrees does.
    held() {
      local c="$1" wt; shift
      while IFS= read -r wt; do
        [ -n "$wt" ] && dirty "$wt" "$@" && return 0
      done < <(lore_vault_wt_existing "$V" "$c" 2>/dev/null)
      return 1
    }
    ALL=()
    for wt in "$V"/.claude/worktrees/lore-*; do
      [ -d "$wt" ] && lore_vault_wt_listed "$V" "$wt" && ALL[${#ALL[@]}]="$wt"
    done
    PROJ=""; SEVERAL=no
    if [ "$OFF" = no ] && dirty "$V" "$@"; then
      PROJ="${NAMED:-${DISPLAY_NAME:-}}"
    else
      for c in "$NAMED" "${DISPLAY_NAME:-}"; do
        [ -z "$PROJ" ] && [ -n "$c" ] && held "$c" "$@" && PROJ="$c"
      done
      if [ -z "$PROJ" ]; then
        while IFS= read -r c; do
          [ -n "$c" ] && held "$c" "$@" || continue
          [ -z "$PROJ" ] || SEVERAL=yes
          PROJ="$c"
        done <<EOL
$([ "${#ALL[@]}" = 0 ] || printf '%s\n' "${ALL[@]}" | sed -n 's|.*/lore-\(.*\)-[0-9]\{4\}-[0-9][0-9]-[0-9][0-9]\(-[0-9]*\)\{0,1\}$|\1|p' | sort -u)
EOL
      fi
    fi
    if [ "$SEVERAL" = yes ]; then
      PROJ=""
    else
      PROJ="${PROJ:-${DISPLAY_NAME:-$NAMED}}"
      [ -n "$PROJ" ] || lore_fail 10 "no project mapped for ${PROJECT_ROOT:-$PWD}; nothing committed (run /seed or /lore start)"
    fi
    # This call's own paths: held by the checkout or by the committing project before the commit.
    MINE=""
    for p in "$@"; do
      if { [ "$OFF" = no ] && dirty "$V" "$p"; } || { [ -n "$PROJ" ] && held "$PROJ" "$p"; }; then
        MINE="$MINE$p"$'\n'
      fi
    done
    MADE=no
    if [ -n "$PROJ" ]; then
      OUT="$(bash "$HOOK_DIR/lore" commit --vault "$V" --project "$PROJ" --message "$MSG" --paths "$@")"; rc=$?
      # Exit 10 with COMMIT=none is "nothing to commit"; any other failure is one.
      [ "$rc" = 0 ] || { [ "$rc" = 10 ] && printf '%s\n' "$OUT" | grep -qx 'COMMIT=none'; } || exit 20
      # Only the committer's own `git commit` counts: a moved HEAD could be another writer's.
      printf '%s\n' "$OUT" | grep -qx 'OUTCOME=applied' && MADE=yes
    fi
    DIRS=("$V")
    while IFS= read -r wt; do
      [ -z "$wt" ] || DIRS[${#DIRS[@]}]="$wt"
    done < <(lore_vault_wt_existing "$V" "$PROJ" 2>/dev/null)
    [ "$OFF" = no ] || [ "${#DIRS[@]}" = 1 ] || DIRS=("${DIRS[@]:1}")
    LEFT=no
    for p in "$@"; do
      # A path that is not this call's own is looked for in every session worktree. An edit
      # of this call's own path in another project's worktree is that session's work.
      elsewhere=no
      if [ "${#ALL[@]}" -gt 0 ] && ! printf '%s' "$MINE" | grep -qxF -- "$p"; then
        for wt in "${ALL[@]}"; do
          dirty "$wt" "$p" && { echo "squad: $p left uncommitted in $wt" >&2; elsewhere=yes; }
        done
      fi
      if [ "$elsewhere" = yes ]; then LEFT=yes; else lore_vault_left "$p" "${DIRS[@]}" || LEFT=yes; fi
    done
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
