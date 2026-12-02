#!/usr/bin/env bash
# trackers/github/create-ticket.sh <draft> <config|-> <parent-key> <blocked-by-csv> <labels-file> (#542)
# GitHub create verb of create-ticket: `gh issue create` through squad_gh_write_out, then, when
# the draft names a project (meta.project = <owner>/<number>), `gh project item-add` as a
# separate step (an item-add failure never loses the created issue). Parent and blocking issues
# arrive as real issue numbers (empty = none); labels one per line in <labels-file>.
# Repo: github.repo of the config when set, else gh's own default (the working directory's repo).
# Mode: TRACKER_MODE from create-ticket, else resolved here.
# Stdout KEY=<number>, URL=<issue url>, PROJECT_ADD=added|failed|skipped (REASON= on failure).
# Exit 0 created, 2 usage, 20 failure (nothing created).

. "$(dirname "${BASH_SOURCE[0]}")/../../squad-common.sh"

DRAFT="${1:-}"; CONFIG="${2:--}"; PARENT="${3:-}"; BLOCKERS="${4:-}"; LABELS="${5:-}"
[ -n "$DRAFT" ] || squad_fail 2 "usage: create-ticket.sh <draft> <config|-> <parent-key> <blocked-by-csv> <labels-file>"
fail20() { squad_emit REASON "$1"; squad_fail 20 "$2"; }
command -v gh >/dev/null 2>&1 || fail20 gh-missing "create-ticket: gh not found"
command -v jq >/dev/null 2>&1 || fail20 jq-missing "create-ticket: jq not found"
[ -f "$DRAFT" ] || fail20 no-draft "create-ticket: $DRAFT not found"
for n in $PARENT $(printf '%s' "$BLOCKERS" | tr ',' ' '); do
  case "$n" in *[!0-9]*) squad_fail 2 "github issue keys are numbers, got '$n'" ;; esac
done
TITLE="$(jq -r '.title' "$DRAFT")"
[ -n "$TITLE" ] || fail20 bad-draft "create-ticket: draft has no title"
BODY="$(jq -r '.description' "$DRAFT")"

if [ -z "${TRACKER_MODE:-}" ]; then
  squad_resolve || fail20 not-configured "create-ticket: path resolution failed"
fi

set -- issue create
REPO=""
[ "$CONFIG" != "-" ] && [ -f "$CONFIG" ] && REPO="$(jq -r '(.github.repo // empty) | strings' "$CONFIG" 2>/dev/null)"
[ -n "$REPO" ] && set -- "$@" --repo "$REPO"
set -- "$@" --title "$TITLE" --body "$BODY"
[ -n "$PARENT" ] && set -- "$@" --parent "$PARENT"
[ -n "$BLOCKERS" ] && set -- "$@" --blocked-by "$BLOCKERS"
if [ -n "$LABELS" ] && [ -f "$LABELS" ]; then
  while IFS= read -r l || [ -n "$l" ]; do
    [ -n "$l" ] && set -- "$@" --label "$l"
  done < "$LABELS"
fi

W="$(mktemp -d "${TMPDIR:-/tmp}/create-ticket-gh.XXXXXX")" || fail20 write-failed "mktemp failed"
trap 'rm -rf "$W"' EXIT   # lint:tmp-ok
squad_gh_write_out "$W/url" "$@" || fail20 gh-failed "create-ticket: gh issue create failed"
URL="$(grep -Eo 'https?://[^[:space:]]+/issues/[0-9]+' "$W/url" | tail -n 1)"
NUM="${URL##*/}"
[ -n "$URL" ] || fail20 no-url "create-ticket: gh printed no issue URL"
squad_emit KEY "$NUM"
squad_emit URL "$URL"

PROJ="$(jq -r '.meta.project // empty' "$DRAFT")"
if [ -z "$PROJ" ]; then
  squad_emit PROJECT_ADD skipped
elif squad_gh_write project item-add "${PROJ#*/}" --owner "${PROJ%%/*}" --url "$URL"; then
  squad_emit PROJECT_ADD added
else
  echo "WARNING: could not add #$NUM to project $PROJ" >&2
  squad_emit PROJECT_ADD failed
fi
exit 0
