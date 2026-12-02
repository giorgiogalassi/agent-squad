#!/usr/bin/env bash
# trackers/github/update-ticket.sh <key> <patched-file> (#539)
# GitHub write verb of apply-readiness: sets the issue's title and body from an
# issue-shape file (the patched ticket) with `gh issue edit`, through squad_gh_write.
# Labels are not touched here (squad-labels.sh owns them). GitHub issues carry no
# custom fields: a patched file with a non-empty `fields` object is refused.
# Repo: github.repo from $SQUAD_TRACKER_CONFIG (a config file path, optional), else
# the origin remote of $PROJECT_ROOT. Stdout KEY=value (REASON= on failure).
# Exit 0 written, 2 usage, 20 write failure (nothing or only part written).

. "$(dirname "${BASH_SOURCE[0]}")/../../squad-common.sh"

KEY="${1:-}"; PATCHED="${2:-}"
[ -n "$KEY" ] && [ -n "$PATCHED" ] || squad_fail 2 "usage: update-ticket.sh <key> <patched-file>"
case "$KEY" in
  ''|*[!0-9]*) squad_fail 2 "github ticket key must be an issue number, got '$KEY'" ;;
esac

fail20() { squad_emit REASON "$1"; squad_fail 20 "$2"; }
command -v gh >/dev/null 2>&1 || fail20 gh-missing "update-ticket: gh not found"
command -v jq >/dev/null 2>&1 || fail20 jq-missing "update-ticket: jq not found"
[ -f "$PATCHED" ] || fail20 no-patched-file "update-ticket: $PATCHED not found"

if [ "$(jq -r '(.fields // {}) | length' "$PATCHED" 2>/dev/null)" != 0 ]; then
  fail20 fields-unsupported "update-ticket: GitHub issues have no custom fields"
fi
TITLE="$(jq -r '.title // empty' "$PATCHED" 2>/dev/null)"
[ -n "$TITLE" ] || fail20 bad-patched-file "update-ticket: patched file has no title"

REPO="$(squad_github_repo "${SQUAD_TRACKER_CONFIG:--}")"
case "$REPO" in
  */*) ;;
  *) fail20 no-repo "update-ticket: no github.repo in config and no usable origin remote" ;;
esac

# Mode: inherited from apply-readiness; resolved here when run alone.
if [ -z "${TRACKER_MODE:-}" ]; then
  squad_resolve || fail20 not-configured "update-ticket: path resolution failed"
fi

W="$(mktemp -d "${TMPDIR:-/tmp}/update-ticket.XXXXXX")" || fail20 write-failed "mktemp failed"
trap 'rm -rf "$W"' EXIT
jq -j '.description // ""' "$PATCHED" > "$W/body.md" || fail20 bad-patched-file "cannot read the description"

squad_gh_write issue edit "$KEY" --repo "$REPO" --title "$TITLE" --body-file "$W/body.md" \
  || fail20 gh-failed "update-ticket: gh issue edit failed"
squad_emit OUTCOME written
exit 0
