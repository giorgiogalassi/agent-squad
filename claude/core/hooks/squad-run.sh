#!/usr/bin/env bash
# squad-run.sh -- the squad's ralph-run.md and cody-checkpoint.env state (#593). Contract:
# SCRIPT_CONTRACT.md. Bash 3.2 compatible; no jq. Reaches the vault only through `squad_lore`
# (`lore root`, `lore progress append`, `lore event`); it sources and runs nothing under lore/.
#
# Usage:
#   squad-run.sh run-write --from <file>             replace ralph-run.md
#   squad-run.sh run-row --issue <ID> --set <Column>=<value> [--set ...]
#   squad-run.sh run-rename --issue <ID> --branch <new> [--base <b>] [--head <sha>]
#                                                    a batch branch was renamed or squashed after Ralph (#479):
#                                                    Branch (+Base, +Head) of that row and of every row sharing its
#                                                    branch, stacked rows' Base, one progress line
#   squad-run.sh run-status --value <Status>         set the "Status:" header line
#   squad-run.sh env-write --from <file>             replace cody-checkpoint.env atomically
#   squad-run.sh where --file run|env                print the current copy's path
#
# run-write, run-status, run-row and run-rename also record a `progress` event (source ralph, key #<issue>
# for rows; #599). The event is emitted before the state file changes (#765): a refused event
# changes nothing, and a write that fails after it leaves an event a retry may safely repeat.
# Working state is written directly under the STATE_DIR of `lore root` (the session worktree in a
# PR-mode vault) and never committed here: the next `lore fold` snapshot-commits it. Reads use
# `lore root --read`; a file missing in the write root is read from there.
# Emits: OUTCOME=applied|unchanged, CHANGED=yes|no (where: FILE=<path>; env-write: FILE=<target>).
# Exit: 0 ok, 2 usage, 10 precondition (no project, no ralph-run.md / row / column, off-default
# direct vault), 20 Lore missing, resolve or I/O failure.

. "$(dirname "${BASH_SOURCE[0]}")/squad-common.sh"

VERB="${1:-}"
[ -n "$VERB" ] || squad_fail 2 "usage: squad-run.sh run-write|run-row|run-rename|run-status|env-write|where ..."
shift
ISSUE=""; FROM=""; VALUE=""; WHICH=""; SETS=(); BRANCH=""; NBASE=""; NHEAD=""

while [ $# -gt 0 ]; do
  case "$1" in
    --issue|--from|--value|--file|--set|--branch|--base|--head)
      [ $# -ge 2 ] || squad_fail 2 "$1 requires a value"
      case "$1" in
        --issue) ISSUE="$2" ;; --from) FROM="$2" ;; --value) VALUE="$2" ;; --file) WHICH="$2" ;;
        --set) SETS+=("$2") ;; --branch) BRANCH="$2" ;; --base) NBASE="$2" ;; --head) NHEAD="$2" ;;
      esac
      shift 2 ;;
    *) squad_fail 2 "unknown argument '$1'" ;;
  esac
done
case "$VERB" in run-write|run-row|run-rename|run-status|env-write|where) ;; *) squad_fail 2 "unknown verb '$VERB'" ;; esac
case "$VERB" in
  where) case "$WHICH" in run|env) ;; *) squad_fail 2 "where requires --file run|env" ;; esac ;;
  run-write|env-write) [ -n "$FROM" ] || squad_fail 2 "$VERB requires --from" ;;
  run-status) [ -n "$VALUE" ] || squad_fail 2 "run-status requires --value" ;;
  run-row) [ -n "$ISSUE" ] && [ "${#SETS[@]}" -gt 0 ] || squad_fail 2 "run-row requires --issue and at least one --set" ;;
  run-rename) [ -n "$ISSUE" ] && [ -n "$BRANCH" ] || squad_fail 2 "run-rename requires --issue and --branch" ;;
esac

# lore_state_dir <root args...>: sets SD to the STATE_DIR of `lore root`; exits with its code
# (10 no project / off-default direct vault, 20 Lore missing or failure). Runs in this shell.
SD=""
lore_state_dir() {  # [--soft]: on exit 10 leave SD empty and return instead of exiting
  local soft=0 out rc=0 errf="${TMPDIR:-/tmp}/squad-run.err.$$" why
  [ "${1:-}" = --soft ] && { soft=1; shift; }
  SD=""
  out="$(squad_lore root "$@" 2>"$errf")" || rc=$?
  why="$(cat "$errf" 2>/dev/null)"; rm -f "$errf"
  if [ "$rc" != 0 ]; then
    [ "$soft" = 1 ] && [ "$rc" = 10 ] && return 0
    [ "$rc" = 10 ] && squad_emit REASON no-project
    squad_fail "$([ "$rc" = 10 ] && echo 10 || echo 20)" "${why:-lore root failed}"
  fi
  SD="$(printf '%s\n' "$out" | sed -n 's/^STATE_DIR=//p' | head -n 1)"
  [ -n "$SD" ] || squad_fail 20 "lore root gave no STATE_DIR"
}
lore_state_dir --read; RD="$SD"
# where: the write root first (as `squad-progress where` did before #593; a vault checkout off its
# default branch holds another session's files), the read root only when there is no write root.
if [ "$VERB" = where ]; then lore_state_dir --soft; W="${SD:-$RD}"; else lore_state_dir; W="$SD"; fi
# One resolution per invocation (#622): the read root and the write root above are looked up once;
# run-rename edits its rows in this shell (row_edit), never by re-running this script. The
# project root (squad_resolve) is looked up only when run-rename needs it, for the Head sha.

# current <name>: the copy holding the latest content: the write root's, else the read root's.
current() {
  if [ -f "$W/$1" ]; then printf '%s' "$W/$1"; else printf '%s' "$RD/$1"; fi
}
# ev_emit <key> <line>: report a run-state change as a `progress` event (#599; no new kind), source
# ralph, project = the resolved display name. A refused event is exit 20, never a silent drop (Lore
# missing is already exit 20 from `lore root` above).
ev_emit() {
  # No second resolve (#622): the write root is <root>/projects/<display-name>/<state-dir>. No
  # --vault: <root> can be a session worktree, whose inbox `lore fold` never reads; the default
  # of `lore event` is the vault (#765).
  local _p _args
  _p="$(dirname "$W")"
  _args=(--project "$(basename "$_p")" --source ralph --kind progress --line "$2")
  [ -n "$1" ] && _args+=(--key "$1")
  squad_lore event "${_args[@]}" >/dev/null || squad_fail 20 "event not recorded, run state unchanged"
}
# The new content of $REL is built in the scratch file $NEW (`*.tmp.*`: `lore fold` skips it), so the
# state file changes only by the final rename. The trap removes $NEW after any exit.
NEW=""
trap '[ -z "$NEW" ] || rm -f "$NEW" "$NEW.o"' EXIT
scratch() { NEW="$W/$REL.tmp.$$"; mkdir -p "$W" || squad_fail 20 "cannot write $REL"; }
install_scratch() { mv "$NEW" "$W/$REL" || squad_fail 20 "cannot write $REL; the event is recorded, a retry is safe"; }
done_changed() { squad_emit OUTCOME applied; squad_emit CHANGED yes; exit 0; }
unchanged() { squad_emit OUTCOME unchanged; squad_emit CHANGED no; exit 0; }
norm_id() { local i="${1#\[}"; i="${i%\]}"; i="${i#\#}"; printf '%s' "$i"; }
esc_re() { printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/-]/\\&/g'; }

# row_edit <issue-id> <Column=value>...: set those cells of that row in $NEW.
row_edit() {
  local id="$1" kv COL VAL DEF rc
  shift
  for kv in "$@"; do
    COL="${kv%%=*}"; VAL="${kv#*=}"
    case "$kv" in *=*) ;; *) squad_fail 2 "--set needs Column=value" ;; esac
    case "$VAL" in *"
"*) squad_fail 2 "--set value cannot contain a newline" ;; esac
    case "$VAL" in *'|'*) squad_fail 2 "--set value cannot contain '|'" ;; esac
    # An older table lacks the columns added later: Contests (#486, default 0/-) and
    # Head (#479, default -). Add it so a run started before the column existed can
    # still be resumed and updated.
    DEF=""; case "$COL" in Contests) DEF="0/-" ;; Head) DEF="-" ;; esac
    if [ -n "$DEF" ] && ! grep -Eq "^\\|.*\\| *$COL *\\|" "$NEW"; then
      SQUAD_COL="$COL" SQUAD_DEF="$DEF" awk '
        BEGIN { col = ENVIRON["SQUAD_COL"]; def = ENVIRON["SQUAD_DEF"] }
        /^\|/ && !h { sub(/[ \t]*$/, ""); print $0 " " col " |"; h = 1; next }
        /^\|[-| ]+\|[ \t]*$/ { sub(/[ \t]*$/, ""); print $0 "----------|"; next }
        /^\|/ { sub(/[ \t]*$/, ""); print $0 " " def " |"; next }
        { print }' "$NEW" > "$NEW.o" && mv "$NEW.o" "$NEW" || squad_fail 20 "cannot write $REL"
    fi
    # ENVIRON, not -v: -v interprets backslash escapes in the value.
    SQUAD_COL="$COL" SQUAD_VAL="$VAL" SQUAD_ID="#$id" awk '
      BEGIN { col = ENVIRON["SQUAD_COL"]; val = ENVIRON["SQUAD_VAL"]; id = ENVIRON["SQUAD_ID"] }
      function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
      /^\|/ {
        n = split($0, c, "|")
        if (!idx) { for (i = 2; i < n; i++) if (trim(c[i]) == col) idx = i; if (idx) { print; next } }
        if (idx && trim(c[2]) == id) {
          out = "|"; for (i = 2; i < n; i++) out = out " " (i == idx ? val : trim(c[i])) " |"
          print out; hit = 1; next
        }
      }
      { print }
      END { exit (idx ? (hit ? 0 : 3) : 4) }' "$NEW" > "$NEW.o"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      [ "$rc" = 4 ] && squad_fail 10 "ralph-run.md has no column '$COL'"
      squad_fail 10 "ralph-run.md has no row for #$id"
    fi
    mv "$NEW.o" "$NEW" || squad_fail 20 "cannot write $REL"
  done
}

case "$VERB" in
  where)
    N="ralph-run.md"; [ "$WHICH" = env ] && N="cody-checkpoint.env"
    squad_emit FILE "$(current "$N")"; squad_emit OUTCOME unchanged; squad_emit CHANGED no; exit 0 ;;

  env-write)
    [ -f "$FROM" ] && [ -r "$FROM" ] || squad_fail 20 "source file missing or unreadable: $FROM"
    T="$W/cody-checkpoint.env"
    if [ -f "$T" ] && cmp -s "$T" "$FROM"; then squad_emit FILE "$T"; unchanged; fi
    mkdir -p "$W" && cp "$FROM" "$T.tmp.$$" && mv "$T.tmp.$$" "$T" || { rm -f "$T.tmp.$$"; squad_fail 20 "cannot write cody-checkpoint.env"; }
    squad_emit FILE "$T"; done_changed ;;

  run-write)
    [ -n "$FROM" ] || squad_fail 2 "run-write requires --from"
    [ -f "$FROM" ] && [ -r "$FROM" ] || squad_fail 10 "source file missing or unreadable: $FROM"
    REL="ralph-run.md"; CUR="$(current "$REL")"
    [ -f "$CUR" ] && cmp -s "$CUR" "$FROM" && unchanged
    scratch; cp "$FROM" "$NEW" || squad_fail 20 "cannot write $REL"
    ev_emit "" "batch started: ralph-run.md written"
    install_scratch
    done_changed ;;

  run-status)
    [ -n "$VALUE" ] || squad_fail 2 "run-status requires --value"
    REL="ralph-run.md"; CUR="$(current "$REL")"
    [ -f "$CUR" ] || squad_fail 10 "ralph-run.md does not exist"
    grep -q '^Status:' "$CUR" || squad_fail 10 "ralph-run.md has no Status line"
    grep -qxF "Status: $VALUE" "$CUR" && unchanged
    scratch
    sed "s|^Status:.*|Status: $(printf '%s' "$VALUE" | sed 's/[\\&|]/\\&/g')|" "$CUR" > "$NEW" || squad_fail 20 "cannot write $REL"
    ev_emit "" "batch status: $VALUE"
    install_scratch
    done_changed ;;

  run-row)
    REL="ralph-run.md"; CUR="$(current "$REL")"; ID="$(norm_id "$ISSUE")"
    [ -f "$CUR" ] || squad_fail 10 "ralph-run.md does not exist"
    scratch; cp "$CUR" "$NEW" || squad_fail 20 "cannot write $REL"
    row_edit "$ID" "${SETS[@]}"
    cmp -s "$NEW" "$CUR" && unchanged
    ev_emit "#$ID" "row #$ID: ${SETS[*]}"
    install_scratch
    done_changed ;;

  run-rename)
    [ -n "$ISSUE" ] && [ -n "$BRANCH" ] || squad_fail 2 "run-rename requires --issue and --branch"
    REL="ralph-run.md"; CUR="$(current "$REL")"; ID="$(norm_id "$ISSUE")"
    [ -f "$CUR" ] || squad_fail 10 "ralph-run.md does not exist"
    # cell <issue-id> <column>: the cell of that row, empty when the column or row is missing.
    cell() {
      SQUAD_COL="$2" SQUAD_ID="#$1" awk '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        /^\|/ { n = split($0, c, "|")
          if (!idx) { for (i = 2; i < n; i++) if (trim(c[i]) == ENVIRON["SQUAD_COL"]) idx = i; next }
          if (idx && trim(c[2]) == ENVIRON["SQUAD_ID"]) { print trim(c[idx]); exit } }' "$(current "$REL")"
    }
    grep -Eq "^\\| *#$(esc_re "$ID") *\\|" "$CUR" || squad_fail 10 "ralph-run.md has no row for #$ID"
    OLD="$(cell "$ID" Branch)"; REVIEWED="$(cell "$ID" Reviewed)"; OLDBASE="$(cell "$ID" Base)"
    # Head: the given sha, else the new branch's tip (local, then origin), else "-".
    if [ -z "$NHEAD" ]; then
      squad_resolve >/dev/null 2>&1 || true
      for _r in "$BRANCH" "origin/$BRANCH"; do
        NHEAD="$(git -C "${PROJECT_ROOT:-$PWD}" rev-parse --short=7 --verify -q "$_r^{commit}" 2>/dev/null)" && [ -n "$NHEAD" ] && break
        NHEAD=""
      done
      [ -n "$NHEAD" ] || NHEAD="-"
    fi
    case "$BRANCH$NBASE$NHEAD" in *'|'*|*"
"*) squad_fail 2 "--branch/--base/--head cannot contain '|' or a newline" ;; esac
    # All-or-nothing (#622, #765): the rows are edited in the scratch copy, then the event, then
    # the progress line (idempotent in `lore progress`), then the rename.
    scratch; cp "$CUR" "$NEW" || squad_fail 20 "cannot write $REL"
    SETA=("Branch=$BRANCH" "Head=$NHEAD"); [ -n "$NBASE" ] && SETA+=("Base=$NBASE")
    row_edit "$ID" "${SETA[@]}"
    # rows_with <column> <value>: the issue ids of the rows (as they were) holding that value.
    rows_with() {
      SQUAD_COL="$1" SQUAD_VAL="$2" awk '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        /^\|/ { n = split($0, c, "|")
          if (!idx) { for (i = 2; i < n; i++) if (trim(c[i]) == ENVIRON["SQUAD_COL"]) idx = i; next }
          if (idx && trim(c[idx]) == ENVIRON["SQUAD_VAL"]) { v = trim(c[2]); sub(/^#/, "", v); print v } }' "$CUR"
    }
    # Rows sharing the old branch (a group or chain, #888) follow it; stacked rows named
    # the old branch as their base.
    if [ -n "$OLD" ] && [ "$OLD" != - ]; then
      for _i in $(rows_with Branch "$OLD"); do
        [ "$_i" = "$ID" ] && continue
        row_edit "$_i" "${SETA[@]}"
      done
    fi
    if [ -n "$OLD" ] && [ "$OLD" != "$BRANCH" ]; then
      for _i in $(rows_with Base "$OLD"); do
        row_edit "$_i" "Base=$BRANCH"
      done
    fi
    if [ "$OLD" != "$BRANCH" ]; then DESC="branch renamed: $OLD -> $BRANCH"; else DESC="branch rewritten: $BRANCH"; fi
    # Row already in line (a repeat): nothing to record.
    cmp -s "$NEW" "$CUR" && unchanged
    ev_emit "#$ID" "$DESC"
    squad_lore progress append --issue "$ISSUE" --line "$DESC (base: ${NBASE:-$OLDBASE}, head: $NHEAD, reviewed: ${REVIEWED:--}). ralph-run.md row updated" >/dev/null \
      || squad_fail $? "progress line not written, run state unchanged; the event is recorded, a retry is safe"
    install_scratch
    done_changed ;;
esac
