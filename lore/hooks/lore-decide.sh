#!/usr/bin/env bash
# lore-decide.sh -- the single write path for a project decision (#327).
# `lore prefer` (project-only) and the Lore agent's `lore decide` both call it.
# Contract: SCRIPT_CONTRACT.md (KEY=value lines on stdout).
#
# Usage: lore-decide.sh "<title>: <body>" [--supersedes "<YYYY-MM-DD> <title>[ (<scope>)]"]...
#                       [--in-part [--restates]] [--rule] [--project <name>]
#
# Appends `## [YYYY-MM-DD] [rule] <title>` (the [rule] tag only with --rule) to
# <vault>/projects/<name>/decisions.md. With --supersedes the new entry gets
# `Supersedes: [[date] <title>](/projects/<p>/decisions.md#<id>)` and the named entry
# the inverse marker (through decisions-lint.sh fix); every entry gets a stable
# `<a id="d-YYYY-MM-DD-<slug>"></a>` anchor under its heading (decisions-lint.sh links).
# --supersedes is repeatable (one marker line per target); a trailing ` (<scope>)` on a value is kept on the new entry's line
# and ignored for matching; --in-part writes `Supersedes in part:` (inverse
# `Superseded in part by:`, the target stays active) instead of `Supersedes:`,
# and only when the body names an external `Current state: <vault path>`; else
# the entry must restate the whole rule and pass --restates, which writes the full
# `Supersedes:`. A full supersession moves the replaced entries to
# decisions-archive.md at once (both files link to each other); the caps only warn
# (DECISIONS_OVER_CAP, DECISIONS_OVER_RULE_CAP). Commits the vault.
#
# Target (#820): TARGET=projects/<slug>/decisions.md and TARGET_SOURCE=flag|mapped-cwd come first,
# before any write; NOTE=cwd maps to <A> when --project names another project. A --project that is
# not mapped (and has no projects/<slug>/) exits 2 with `lore: unknown project: <slug>` and the
# closest known slugs; no --project from an unmapped directory (the vault root) exits 2. `second-brain`
# is always a valid --project.
# Stdout: OUTCOME=applied|unchanged  CHANGED=yes|no  ENTRY=[date] title
#         ARCHIVED=<n>  plus any DECISIONS_* finding of decisions-lint.sh.
# Exit: 0 ok, 2 usage, 10 precondition (a supersedes target missing/ambiguous),
#       20 resolution or I/O failure, or `lore stamp` failed (the entry is written and
#       committed; the stamp's stderr is printed; `lore check` shows OKF_TYPE_MISSING).
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"
LINT="$HOOK_DIR/decisions-lint.sh"

TEXT=""; SUPERS=""; PART=0; RESTATES=0; RULE=0; PROJECT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --supersedes) [ $# -ge 2 ] || lore_fail 2 "--supersedes needs a value"; case "$2" in *$'\n'*) lore_fail 2 "newlines are not allowed in arguments" ;; esac; SUPERS="$SUPERS$2"$'\n'; shift 2 ;;
    --in-part) PART=1; shift ;;
    --restates) RESTATES=1; shift ;;
    --project) [ $# -ge 2 ] || lore_fail 2 "--project needs a value"; PROJECT="$2"; shift 2 ;;
    --rule) RULE=1; shift ;;
    -*) lore_fail 2 "unknown argument: $1" ;;
    *) [ -z "$TEXT" ] || lore_fail 2 "one decision text only"; TEXT="$1"; shift ;;
  esac
done
[ -n "$TEXT" ] || lore_fail 2 "usage: lore-decide.sh \"<title>: <body>\" [--supersedes \"<YYYY-MM-DD> <title>[ (<scope>)]\"]... [--in-part [--restates]] [--rule]"
[ "$PART" = 0 ] || [ -n "$SUPERS" ] || lore_fail 2 "--in-part needs --supersedes"
# A partial entry must restate the whole rule (--restates) or point at an external current state.
if [ "$PART" = 1 ] && [ "$RESTATES" = 0 ] && ! printf '%s' "$TEXT" | grep -Eq 'Current state:[[:space:]]*[`(<[]*[~/A-Za-z0-9._-]*/[^[:space:]]'; then
  lore_fail 2 "--in-part needs --restates (the entry restates the whole current rule) or a body with \"Current state: <vault path>\""
fi
case "$TEXT$PROJECT" in *$'\n'*) lore_fail 2 "newlines are not allowed in arguments" ;; esac

lore_resolve || exit 20
# Target (#820): print it before anything is written; refuse an unknown or missing one.
if [ -n "$PROJECT" ]; then
  NAME="$PROJECT"; TSRC="flag"
  if [ "$NAME" != second-brain ] && ! lore_known_projects "$VAULT_PATH" | grep -qxF -- "$NAME"; then
    _near="$(lore_closest_projects "$NAME" "$VAULT_PATH" | paste -sd, - | sed 's/,/, /g')"
    lore_fail 2 "lore: unknown project: $NAME${_near:+ (closest known: $_near)}"
  fi
else
  NAME="${DISPLAY_NAME:-}"; TSRC="mapped-cwd"
  [ -n "$NAME" ] || lore_fail 2 "lore: no mapped project for this directory (the vault root is not a project); pass --project <slug> (--project second-brain for a decision about the vault itself)"
fi
lore_emit TARGET "projects/$NAME/decisions.md"
lore_emit TARGET_SOURCE "$TSRC"
if [ -n "$PROJECT" ] && [ -n "${DISPLAY_NAME:-}" ] && [ "$DISPLAY_NAME" != "$PROJECT" ]; then
  lore_emit NOTE "cwd maps to $DISPLAY_NAME"
fi
FILE="$VAULT_PATH/projects/$NAME/decisions.md"
TERMS="$(lore_redact_terms_for "$VAULT_PATH" "$NAME")"
TEXT="$(lore_redact_apply "$TERMS" "$TEXT")"
[ -z "$SUPERS" ] || SUPERS="$(lore_redact_apply "$TERMS" "$SUPERS")"$'\n'
mkdir -p "$(dirname "$FILE")" || lore_fail 20 "cannot create $(dirname "$FILE")"

case "$TEXT" in
  *": "*) TITLE="${TEXT%%: *}"; BODY="${TEXT#*: }" ;;
  *) TITLE="$TEXT"; BODY="" ;;
esac
TODAY="$(date +%Y-%m-%d)"
ENTRY="[$TODAY] $TITLE"

# Headings are compared redacted, as --supersedes and the new title are (#865).
heads() { lore_redact_apply "$TERMS" "$(grep -E '^## \[[0-9]{4}-[0-9]{2}-[0-9]{2}\]' "$FILE" 2>/dev/null | sed -E 's/[[:space:]]+$//')"; printf '\n'; }

if [ -f "$FILE" ] && heads | sed -E 's/^## (\[[0-9-]+\]) (\[rule\] )?/\1 /' | grep -qxF -- "$ENTRY"; then
  lore_emit OUTCOME unchanged; lore_emit CHANGED no; lore_emit ENTRY "$ENTRY"
  exit 0
fi

# strip_scope <value>: drop the last balanced "(...)" group at the end when it
# follows a space (same rule as decisions-lint.sh); else echo the value as is.
strip_scope() {
  local t="$1" i depth=0 c
  case "$t" in *")") ;; *) printf '%s' "$t"; return ;; esac
  i=${#t}
  while [ "$i" -gt 0 ]; do
    c="${t:$((i-1)):1}"
    if [ "$c" = ")" ]; then depth=$((depth+1))
    elif [ "$c" = "(" ]; then depth=$((depth-1)); [ "$depth" -eq 0 ] && break; fi
    i=$((i-1))
  done
  if [ "$i" -gt 1 ] && [ "$depth" -eq 0 ] && [ "${t:$((i-2)):1}" = " " ]; then
    t="${t:0:$((i-2))}"
  fi
  printf '%s' "$t"
}

SUPLINE=""; NL=$'\n'
if [ -n "$SUPERS" ]; then
  if [ "$PART" = 1 ] && [ "$RESTATES" = 0 ]; then SUPPRE="Supersedes in part: "; else SUPPRE="Supersedes: "; fi
  [ -f "$FILE" ] || lore_fail 10 "no decisions.md to supersede in"
  SUPHEADS="$(heads | sed -E 's/^## (\[[0-9-]+\]) (\[rule\] )?/\1 /')"
  while IFS= read -r SUPER; do
    [ -n "$SUPER" ] || continue
    case "$SUPER" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\ ?*) ;;
      *) lore_fail 2 "--supersedes expects \"<YYYY-MM-DD> <title>[ (<scope>)]\"" ;;
    esac
    SD="${SUPER%% *}"; ST="${SUPER#* }"
    # A title that itself ends in parentheses matches whole; else the scope note is dropped.
    N="$(printf '%s\n' "$SUPHEADS" | grep -cxF -- "[$SD] $ST")"
    if [ "$N" = 0 ]; then
      N="$(printf '%s\n' "$SUPHEADS" | grep -cxF -- "[$SD] $(strip_scope "$ST")")"
    fi
    [ "$N" = 1 ] || lore_fail 10 "--supersedes matches $N entries for \"$SUPER\" (need exactly one)"
    SUPLINE="${SUPLINE:+$SUPLINE$NL}$SUPPRE[$SD] $ST"
  done <<EOF_SUPERS
$SUPERS
EOF_SUPERS
fi

if [ ! -f "$FILE" ]; then
  printf -- '---\ntitle: %s — Decisions\ntags: [decisions]\nx-lore-project: %s\n---\n\n# Decisions — %s\n\n> Append-only. Format: `## [YYYY-MM-DD] <decision title>`\n> Managed by Lore.\n' \
    "$NAME" "$NAME" "$NAME" > "$FILE" || lore_fail 20 "cannot write $FILE"
fi
{
  printf '\n## [%s] %s%s\n' "$TODAY" "$([ "$RULE" = 1 ] && printf '[rule] ')" "$TITLE"
  [ -n "$SUPLINE" ] && printf '%s\n' "$SUPLINE"
  [ -n "$BODY" ] && printf '%s\n' "$BODY"
} >> "$FILE" || lore_fail 20 "cannot write $FILE"

# The whole file, so an older entry's heading and the new marker naming it agree (#865).
lore_redact_file "$VAULT_PATH" "$NAME" "$FILE" || lore_fail 20 "cannot redact $FILE"
bash "$LINT" links "$FILE" --apply >/dev/null || lore_fail 20 "decisions-lint links failed"
bash "$LINT" fix "$FILE" >/dev/null || lore_fail 20 "decisions-lint fix failed"

# OKF provenance (#652): stamp after lint fix, before the commit. A failed stamp keeps the
# entry and still commits it; the stamp's stderr is printed and the exit is 20 (below).
STAMP_RC=0
STAMP_ERR="$(bash "$HOOK_DIR/lore" stamp --file "$FILE" --context in-session 2>&1 >/dev/null)" || STAMP_RC=$?

# Archive: a full supersession moves the replaced entries at once; over 60 active entries
# any leftover fully superseded entries move too.
ARCHIVED=0
ACTIVE_OVER="$(bash "$LINT" check "$FILE" | sed -n 's/^DECISIONS_OVER_CAP=//p')"
case "$SUPLINE" in "Supersedes: "*) FULLSUP=1 ;; *) FULLSUP=0 ;; esac
if [ "$FULLSUP" = 1 ] || [ -n "$ACTIVE_OVER" ]; then
  ARCHIVED="$(lore_archive_superseded "$FILE" "$NAME")" || ARCHIVED=0
fi

lore_redact_file "$VAULT_PATH" "$NAME" "$(dirname "$FILE")/decisions-archive.md" || lore_fail 20 "cannot redact decisions-archive.md"
_paths="projects/$NAME/decisions.md"
[ -f "$(dirname "$FILE")/decisions-archive.md" ] && _paths="$_paths projects/$NAME/decisions-archive.md"
# shellcheck disable=SC2086
LORE_COMMIT_NONE=0
_cout="$(bash "$HOOK_DIR/lore" commit --vault "$VAULT_PATH" --project "$NAME" --message "[lore] $(lore_public_name "$VAULT_PATH" "$NAME") decide $(date '+%Y-%m-%d %H:%M')" --paths $_paths)" || lore_commit_fail $? "$_cout"

if [ "$LORE_COMMIT_NONE" = 1 ]; then lore_emit OUTCOME unchanged; lore_emit CHANGED no; else lore_emit OUTCOME applied; lore_emit CHANGED yes; fi
lore_emit ENTRY "$ENTRY"; lore_emit ARCHIVED "$ARCHIVED"
bash "$LINT" check "$FILE" | grep -E '^DECISIONS_(OVER_CAP|OVER_RULE_CAP|BULLETS)=' || true
if [ "$STAMP_RC" != 0 ]; then
  printf '%s\n' "${STAMP_ERR:-lore stamp failed (exit $STAMP_RC)}" >&2
  exit 20
fi
exit 0
