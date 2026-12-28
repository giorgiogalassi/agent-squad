#!/usr/bin/env bash
# lore-progress.sh -- `lore progress`: the vault state writes progress.txt and session.log
# (#591, moved out of core/hooks/squad-progress.sh). Contract: SCRIPT_CONTRACT.md.
# Bash 3.2 compatible; no jq. Run through the dispatcher: `lore progress <verb> ...`.
#
# Usage:
#   lore progress append --issue <ID> --line <text>   progress.txt: "[ID] <text>"
#   lore progress log --source <name> --line <text>   session.log "[ts] [name] <text>" via `lore event` (folded later)
#   lore progress where --file progress|log           print the current copy's path
#
# Working state (progress.txt) is written directly and is never committed here: the next
# `lore fold` snapshot-commits it, so a reader sees it at once (read-after-write). In a
# PR-mode vault it lives in this project's session worktree, never in the vault checkout;
# `where` returns that path. Durable history (`log`) is an event, visible in session.log
# after the next fold. An `append` whose text is `resolved. PR: #N ...` is skipped when the
# file already holds a `[ID] [date] resolved. PR: #N` line (dated or not), whoever wrote it.
# Emits: OUTCOME=applied|unchanged, CHANGED=yes|no (where: FILE=<path>).
# Exit: 0 ok, 2 usage, 10 precondition (no project mapped), 20 resolve or I/O failure.

. "$(dirname "${BASH_SOURCE[0]}")/lore-common.sh"

VERB="${1:-}"
[ -n "$VERB" ] || lore_fail 2 "usage: lore progress append|log|where ..."
shift
ISSUE=""; LINE=""; SOURCE=""; WHICH=""

while [ $# -gt 0 ]; do
  case "$1" in
    --issue|--line|--source|--file)
      [ $# -ge 2 ] || lore_fail 2 "$1 requires a value"
      case "$1" in
        --issue) ISSUE="$2" ;; --line) LINE="$2" ;; --source) SOURCE="$2" ;; --file) WHICH="$2" ;;
      esac
      shift 2 ;;
    *) lore_fail 2 "unknown argument '$1'" ;;
  esac
done
case "$VERB" in append|log|where) ;; *) lore_fail 2 "unknown verb '$VERB' (usage: lore progress append|log|where ...)" ;; esac

lore_resolve || lore_fail 20 "path resolution failed"
V="$VAULT_PATH"; PROJ="${DISPLAY_NAME:-$(basename "$PROJECT_ROOT")}"
# No project (#441): exit 10, never a usage error from a writer further down.
[ -n "$PROJ" ] || lore_fail 10 "no project mapped for ${PROJECT_ROOT:-$PWD}; run /seed or /lore start"
REL_DIR="projects/$PROJ/$(lore_state_name "$V")"

# W: where working state lives (lore_vault_wroot). A PR-mode vault: this project's
# session worktree, so the vault checkout never holds our uncommitted files.
# Direct-mode/local-only: the vault, refused (exit 10) off its default branch.
# `where` only reads: it falls back to the vault on a refusal.
W="$V"
if ! lore_local_only "$V" "$PROJ" 2>/dev/null; then
  W="$(lore_vault_wroot "$V" "$PROJ")"; _wrc=$?
  if [ "$VERB" = where ]; then
    { [ "$_wrc" = 0 ] && [ -n "$W" ]; } || W="$V"
  else
    [ "$_wrc" = 10 ] && lore_fail 10 "vault checkout is not on its default branch and the vault is in direct mode; nothing written"
    [ "$_wrc" = 0 ] && [ -n "$W" ] || lore_fail 20 "vault worktree failed"
  fi
fi

relof() {
  case "$1" in
    progress) echo "$REL_DIR/progress.txt" ;; log) echo "$REL_DIR/session.log" ;; *) return 1 ;;
  esac
}
# current <rel>: the copy holding the latest content: the session worktree's in a
# PR-mode vault (the vault checkout's committed copy only while the worktree has none,
# and never off the default branch: that checkout is another session's), else the vault's.
current() {
  if [ "$W" != "$V" ] && { [ -f "$W/$1" ] || lore_vault_offdefault "$V"; }; then
    printf '%s' "$W/$1"; return
  fi
  printf '%s' "$V/$1"
}
# stage <rel>: make $W/<rel> exist, holding the current content, ready to edit.
stage() {
  mkdir -p "$(dirname "$W/$1")" || return 1
  if [ ! -f "$W/$1" ]; then
    if [ "$W" != "$V" ] && [ -f "$V/$1" ] && ! lore_vault_offdefault "$V"; then cp "$V/$1" "$W/$1" || return 1
    else : > "$W/$1"; fi
  fi
}
done_changed() { lore_emit OUTCOME applied; lore_emit CHANGED yes; exit 0; }
unchanged() { lore_emit OUTCOME unchanged; lore_emit CHANGED no; exit 0; }
norm_id() { local i="${1#\[}"; i="${i%\]}"; i="${i#\#}"; printf '%s' "$i"; }
esc_re() { printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/-]/\\&/g'; }

case "$VERB" in
  where)
    REL="$(relof "$WHICH")" || lore_fail 2 "where requires --file progress|log"
    lore_emit FILE "$(current "$REL")"; lore_emit OUTCOME unchanged; lore_emit CHANGED no; exit 0 ;;

  append)
    [ -n "$ISSUE" ] && [ -n "$LINE" ] || lore_fail 2 "append requires --issue and --line"
    REL="$(relof progress)"; ID="$(norm_id "$ISSUE")"; CUR="$(current "$REL")"
    # Callers pass lines with or without the leading "[ID] ": never doubled.
    case "$LINE" in "[$ISSUE] "*|"[#$ID] "*|"[$ID] "*) LINE="${LINE#* }" ;; esac
    OUTLINE="[$ISSUE] $LINE"; case "$ISSUE" in \[*) OUTLINE="$ISSUE $LINE" ;; esac
    OUTLINE="$(lore_redact_text "$V" "$PROJ" "$OUTLINE")"
    if [ -f "$CUR" ]; then
      PRN="$(printf '%s' "$LINE" | sed -n 's/^\([0-9-]\{10\} \)\{0,1\}resolved\. PR: #\([0-9][0-9]*\).*/\2/p')"
      if [ -n "$PRN" ]; then
        grep -Eq "^\[#?$(esc_re "$ID")\] ([0-9]{4}-[0-9]{2}-[0-9]{2}( [0-9:]+)? )?resolved\. PR: #$PRN( |\.|\$)" "$CUR" && unchanged
      fi
      grep -qxF -- "$OUTLINE" "$CUR" && unchanged
    fi
    stage "$REL" || lore_fail 20 "cannot stage $REL"
    # A file without a final newline would glue the new line onto the last one.
    [ -s "$W/$REL" ] && [ -n "$(tail -c 1 "$W/$REL")" ] && echo >> "$W/$REL"
    printf '%s\n' "$OUTLINE" >> "$W/$REL" || lore_fail 20 "cannot write $REL"
    done_changed ;;

  log)
    [ -n "$LINE" ] || lore_fail 2 "log requires --line"
    [ -n "$SOURCE" ] || lore_fail 2 "log requires --source <name> (the skill or agent writing the line)"
    # A non-git root is not a detached HEAD (#466): "branch: detached" becomes "branch: none".
    case "$LINE" in
      *"branch: detached"*)
        git -C "${PROJECT_ROOT:-$PWD}" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
          || LINE="${LINE/branch: detached/branch: none}" ;;
    esac
    _rc=0
    SECOND_BRAIN_PATH="$V" bash "$LORE_HOOKS_DIR/lore" event --vault "$V" --project "$PROJ" --source "$SOURCE" --kind log --line "$LINE" >/dev/null || _rc=$?
    [ "$_rc" = 0 ] || lore_fail "$([ "$_rc" = 10 ] && echo 10 || echo 20)" "log event not written (lore event exit $_rc)"
    done_changed ;;
esac
