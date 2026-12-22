#!/usr/bin/env bash
# squad-group-parse.sh -- parse Cody's group evidence block (#888).
# Contract: SCRIPT_CONTRACT.md. Bash 3.2 compatible; no jq.
#
# Usage:
#   squad-group-parse.sh --from <file> --issues <n,n,...> --lead <n> [--body <file>]
#
#   --from    Cody's summary. Only the "## Group evidence" section is parsed (heading
#             to the next "## " heading or EOF). Blank and fence-only lines are
#             ignored; every other line must be
#               #<n>: proven | <evidence>
#               #<n>: unproven | <reason>
#   --issues  the group's issue numbers, comma list
#   --lead    the lead's number; one of --issues
#   --body    the PR body: its "Closes #<n>" lines must equal PROVEN and its
#             "Refs #<n>" lines must equal UNPROVEN; no other line may hold text
#             that closes an issue, and its own evidence block must parse
#
# Stdout: OUTCOME=unchanged, CHANGED=no (read-only), PROVEN=, UNPROVEN= (comma lists
# in --issues order), LEAD_PROVEN=yes|no, one REASON=<n> <text> per unproven issue.
# Printed on exit 0 and on exit 10 (best effort). Nothing is printed on exit 2.
# Exit: 0 every group issue answered once, 2 usage,
#       10 missing block, malformed line, a missing, repeated or unknown issue,
#          or a --body difference.
# Stderr: one line per problem.

. "$(dirname "${BASH_SOURCE[0]}")/../core/hooks/squad-common.sh"

FROM=""; ISSUES=""; LEAD=""; BODY=""; HAVE_BODY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --from|--issues|--lead|--body)
      [ $# -ge 2 ] || squad_fail 2 "$1 requires a value"
      case "$1" in --from) FROM="$2" ;; --issues) ISSUES="$2" ;; --lead) LEAD="$2" ;; --body) BODY="$2"; HAVE_BODY=1 ;; esac
      shift 2 ;;
    *) squad_fail 2 "unknown argument '$1'" ;;
  esac
done
[ -n "$FROM" ] && [ -n "$ISSUES" ] && [ -n "$LEAD" ] \
  || squad_fail 2 "usage: squad-group-parse.sh --from <file> --issues <n,n> --lead <n> [--body <file>]"
[ -f "$FROM" ] && [ -r "$FROM" ] || squad_fail 2 "input file not found: $FROM"
if [ "$HAVE_BODY" = 1 ]; then
  [ -f "$BODY" ] && [ -r "$BODY" ] || squad_fail 2 "body file not found: $BODY"
fi

ID_RE='^#?([0-9]+)$'
GROUP=" "
for id in $(printf '%s' "$ISSUES" | tr ',' ' '); do
  [[ "$id" =~ $ID_RE ]] || squad_fail 2 "--issues holds an invalid issue number: $id"
  id="${BASH_REMATCH[1]}"
  case "$GROUP" in *" $id "*) squad_fail 2 "--issues repeats #$id" ;; esac
  GROUP="$GROUP$id "
done
[[ "$LEAD" =~ $ID_RE ]] || squad_fail 2 "--lead is not an issue number"
LEAD="${BASH_REMATCH[1]}"
case "$GROUP" in *" $LEAD "*) ;; *) squad_fail 2 "--lead #$LEAD is not in --issues" ;; esac

ERR=0
problem() { ERR=1; printf '%s\n' "$1" >&2; }

TEXT="$(tr -d '\r' < "$FROM")"
if grep -qE '^## Group evidence[[:space:]]*$' <<<"$TEXT"; then
  TEXT="$(awk '
    /^## Group evidence[ \t]*$/ { on=1; next }
    on && /^## / { on=0 }
    on { print }' <<<"$TEXT")"
else
  problem "no '## Group evidence' block in input"
  TEXT=""
fi

LINE_RE='^#([0-9]+):[[:space:]]+(proven|unproven)[[:space:]]+[|][[:space:]]*(.*[^[:space:]])[[:space:]]*$'
FENCE_RE='^[[:space:]]*(```|~~~)[A-Za-z]*[[:space:]]*$'
# One slot per issue number: V[n] verdict, R[n] text.
V=(); R=()
while IFS= read -r line || [ -n "$line" ]; do
  [ -n "${line//[[:space:]]/}" ] || continue
  [[ "$line" =~ $FENCE_RE ]] && continue
  if ! [[ "$line" =~ $LINE_RE ]]; then problem "malformed line: $line"; continue; fi
  id="${BASH_REMATCH[1]}"; verdict="${BASH_REMATCH[2]}"; text="${BASH_REMATCH[3]}"
  case "$GROUP" in *" $id "*) ;; *) problem "#$id is not in the group"; continue ;; esac
  i=$((10#$id))
  if [ -n "${V[$i]:-}" ]; then problem "repeated issue #$id"; continue; fi
  V[$i]="$verdict"; R[$i]="$text"
done <<EOT
$TEXT
EOT

PROVEN=""; UNPROVEN=""; LEAD_PROVEN=no; REASONS=()
for id in $GROUP; do
  i=$((10#$id))
  case "${V[$i]:-}" in
    proven) PROVEN="$PROVEN${PROVEN:+,}$id"; [ "$id" = "$LEAD" ] && LEAD_PROVEN=yes ;;
    unproven) UNPROVEN="$UNPROVEN${UNPROVEN:+,}$id"; REASONS[${#REASONS[@]}]="$id ${R[$i]}" ;;
    *) problem "missing line for #$id" ;;
  esac
done

# body_check <keyword> <expected comma list>: the body's "<keyword> #<n>" lines name exactly that list.
body_check() {
  local have want n
  have=" $(tr -d '\r' < "$BODY" | sed -n "s/^$1 #\([0-9][0-9]*\)$/\1/p" | tr '\n' ' ') "
  want=" $(printf '%s' "$2" | tr ',' ' ') "
  for n in $want; do case "$have" in *" $n "*) ;; *) problem "body: missing '$1 #$n'" ;; esac; done
  for n in $have; do case "$want" in *" $n "*) ;; *) problem "body: unexpected '$1 #$n'" ;; esac; done
}
if [ "$HAVE_BODY" = 1 ]; then
  body_check Closes "$PROVEN"; body_check Refs "$UNPROVEN"
  closing_re="(^|[^a-z0-9])($SQUAD_CLOSE_WORDS)$SQUAD_ISSUE_TAIL"
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^Closes\ #[0-9]+$ ]] && continue
    low="$(printf '%s' "$line" | tr '[:upper:]' '[:lower:]')"
    [[ "$low" =~ $closing_re ]] && problem "body: closing keyword outside a 'Closes #<n>' line: $line"
  done < "$BODY"
  # The block must parse out of the body too: a resume reads it from there.
  if [ "$BODY" != "$FROM" ]; then
    body_err="$(bash "${BASH_SOURCE[0]}" --from "$BODY" --issues "$ISSUES" --lead "$LEAD" 2>&1 >/dev/null)" \
      || while IFS= read -r line; do problem "body: evidence block: $line"; done <<<"$body_err"
  fi
fi

squad_emit OUTCOME unchanged; squad_emit CHANGED no
squad_emit PROVEN "$PROVEN"; squad_emit UNPROVEN "$UNPROVEN"; squad_emit LEAD_PROVEN "$LEAD_PROVEN"
i=0
while [ "$i" -lt "${#REASONS[@]}" ]; do squad_emit REASON "${REASONS[$i]}"; i=$((i+1)); done
[ "$ERR" -eq 0 ] || exit 10
exit 0
