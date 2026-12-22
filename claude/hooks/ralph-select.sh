#!/usr/bin/env bash
# ralph-select.sh -- selects the open issues of one area label for `/ralph --area` (#887).
# Contract: SCRIPT_CONTRACT.md. Bash 3.2 compatible; needs jq. Reads only, writes nothing.
#
# Usage: ralph-select.sh --area <name>|area:<name>
#
# Label names (state_labels.{in_progress,in_review,blocked} required, review_label
# absent/"none" = not configured) come only from chisel-config.json.
# Emits: OUTCOME=unchanged, CHANGED=no, AREA, BATCH_IDS and SKIPPED_{CONTAINER,SPIKE,
# BLOCKED,REVIEW,ACTIVE,OPEN_BLOCKER} (comma lists, ascending). An issue is listed under
# the first reason that applies, in that order.
# Exit: 0 ok, 2 usage, 10 (REASON=detached|unknown-area|empty-batch), 20 gh, config or
# jq failure.

. "$(dirname "${BASH_SOURCE[0]}")/../core/hooks/squad-common.sh"

USAGE="usage: ralph-select.sh --area <name>"
AREA_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --area)
      [ $# -ge 2 ] || squad_fail 2 "--area requires a value"
      AREA_ARG="$2"; shift 2 ;;
    *) squad_fail 2 "unknown argument '$1'; $USAGE" ;;
  esac
done
WANT="$(printf '%s' "$AREA_ARG" | tr '[:upper:]' '[:lower:]')"
WANT="${WANT#area:}"
[ -n "$WANT" ] || squad_fail 2 "$USAGE"
WANT="area:$WANT"

fail20() { squad_fail_incident ralph-select 20 "$1"; }
# refuse <reason-key> <message>: the exit 10 form.
refuse() {
  squad_emit OUTCOME unchanged; squad_emit CHANGED no
  squad_emit REASON "$1"
  squad_fail 10 "$2"
}

squad_resolve || fail20 "cannot resolve project paths"
CFG="${STATE_DIR:-}/chisel-config.json"
[ -f "$CFG" ] && [ -r "$CFG" ] || fail20 "chisel-config.json missing or unreadable: $CFG"
[ "$TRACKER_MODE" = connected ] || refuse detached "--area needs connected mode"
command -v jq >/dev/null 2>&1 || fail20 "jq not found"

# cfgval <jq path>: the string value, empty when absent.
cfgval() { jq -r "($1 // empty) | strings" "$CFG" 2>/dev/null; }
jq -e . "$CFG" >/dev/null 2>&1 || fail20 "chisel-config.json is not valid JSON: $CFG"
L_IP="$(cfgval .chisel.state_labels.in_progress)"
L_IR="$(cfgval .chisel.state_labels.in_review)"
L_BL="$(cfgval .chisel.state_labels.blocked)"
L_RV="$(cfgval .chisel.review_label)"; [ "$L_RV" != none ] || L_RV=""
[ -n "$L_IP" ] || fail20 "chisel.state_labels.in_progress missing in $CFG"
[ -n "$L_IR" ] || fail20 "chisel.state_labels.in_review missing in $CFG"
[ -n "$L_BL" ] || fail20 "chisel.state_labels.blocked missing in $CFG"

REPO_JSON="$(gh repo view --json nameWithOwner)" || fail20 "gh repo view failed"
REPO="$(jq -r '.nameWithOwner // empty' <<<"$REPO_JSON" 2>/dev/null)"
[ -n "$REPO" ] || fail20 "cannot determine owner/repo"

LABELS="$(gh label list -R "$REPO" --limit 1000 --json name)" || fail20 "gh label list failed"
AREA="$(jq -r --arg w "$WANT" 'first(.[] | .name | select(ascii_downcase == $w)) // empty' <<<"$LABELS")" \
  || fail20 "cannot read the label list"
[ -n "$AREA" ] || refuse unknown-area "no label '$WANT' in $REPO"

ISSUES="$(gh issue list -R "$REPO" --state open --label "$AREA" -L 200 --json number,labels,subIssuesSummary,blockedBy)" \
  || fail20 "gh issue list failed"
COUNT="$(jq 'length' <<<"$ISSUES")" || fail20 "cannot read the issue list"
[ "$COUNT" -lt 200 ] || echo "ralph-select: 200 issues returned; the list may be truncated" >&2

# One line per key, `KEY<space>ids`. An open blocker that is outside the batch (another
# repo, or past the returned page of blockedBy) can never be satisfied ("outside").
RESULT="$(jq -r --arg area "$WANT" --arg ip "$L_IP" --arg ir "$L_IR" --arg bl "$L_BL" \
  --arg rv "$L_RV" --arg repo "$REPO" '
  def low: ascii_downcase;
  def has_label($l): $l != "" and (.names | index($l | low)) != null;
  def closure:
    . as $b | ($b | map(.number)) as $ids
    | map(select((.open - $ids) == []))
    | if length == ($b | length) then . else closure end;
  def blockers:
    ("/" + ($repo | low) + "/issues/") as $here
    | [ .blockedBy.nodes[]? | select(.state != "CLOSED")
        | if (.url // "") == "" or (.url | low | contains($here)) then .number else "outside" end ]
      + (if (.blockedBy.totalCount // 0) > ((.blockedBy.nodes // []) | length) then ["outside"] else [] end);
  [ .[]
    | .names = [ .labels[]?.name | low ]
    | select(has_label($area))
    | .open = blockers
    | .why = (if (.subIssuesSummary.total // 0) > 0 then "CONTAINER"
              elif has_label("spike") then "SPIKE"
              elif has_label($bl) then "BLOCKED"
              elif has_label($rv) then "REVIEW"
              elif has_label($ip) or has_label($ir) then "ACTIVE"
              else "" end) ] as $all
  | ($all | map(select(.why == ""))) as $free
  | ($free | closure | map(.number)) as $batch
  | def list: sort | map(tostring) | join(",");
    "BATCH_IDS " + ($batch | list),
    ( ("CONTAINER", "SPIKE", "BLOCKED", "REVIEW", "ACTIVE") as $k
      | "SKIPPED_" + $k + " " + ([ $all[] | select(.why == $k) | .number ] | list) ),
    "SKIPPED_OPEN_BLOCKER " + (($free | map(.number)) - $batch | list)
  ' <<<"$ISSUES")" || fail20 "cannot classify the issues"

BATCH=""
while read -r key val; do [ "$key" = BATCH_IDS ] && BATCH="$val"; done <<<"$RESULT"

squad_emit OUTCOME unchanged; squad_emit CHANGED no
squad_emit AREA "$AREA"
[ -z "$BATCH" ] || squad_emit BATCH_IDS "$BATCH"
while read -r key val; do
  [ "$key" = BATCH_IDS ] || squad_emit "$key" "$val"
done <<<"$RESULT"
if [ -z "$BATCH" ]; then
  squad_emit REASON empty-batch
  squad_fail 10 "no issue to run in $AREA"
fi
exit 0
