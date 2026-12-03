#!/usr/bin/env bash
# trackers/github/read-ticket.sh <key> <config-file|-> <out-file>
# GitHub implementation of read-ticket (#536), with gh and its own login.
# Writes an issue-shape JSON to <out-file>. Stdout KEY=value (REASON= on failure).
# Exit 0 read, 2 usage (key not a number), 10 not found (gh stderr has
# "Could not resolve"), 20 gh missing, credential, network or repo failure.
# Repo: github.repo from the config file, else the origin remote of $PROJECT_ROOT
# (set by the dispatcher). Links come from the REST parent_issue_url and the
# GraphQL blockedBy/blocking fields; sub-issues from REST (all pages). A failed link lookup
# or sub-issue page 1 gives [] and no error; a later sub-issue page failing exits 20. Never writes a credential anywhere.

. "$(dirname "${BASH_SOURCE[0]}")/../../squad-common.sh"

KEY="${1:-}"; CONFIG="${2:--}"; OUT="${3:-}"
[ -n "$KEY" ] && [ -n "$OUT" ] || squad_fail 2 "usage: read-ticket.sh <key> <config|-> <out-file>"
case "$KEY" in
  ''|*[!0-9]*) squad_fail 2 "github ticket key must be an issue number, got '$KEY'" ;;
esac
# 012 is issue 12: strip leading zeros (sed, not arithmetic: no octal, no overflow).
KEY="$(printf '%s' "$KEY" | sed 's/^0*//')"; [ -n "$KEY" ] || KEY=0

fail20() { squad_emit REASON "$1"; squad_fail 20 "$2"; }
command -v gh >/dev/null 2>&1 || fail20 gh-missing "read-ticket: gh not found"
command -v jq >/dev/null 2>&1 || fail20 jq-missing "read-ticket: jq not found"

REPO="$(squad_github_repo "$CONFIG")"
case "$REPO" in
  */*) ;;
  *) fail20 no-repo "read-ticket: no github.repo in config and no usable origin remote" ;;
esac

W="$(mktemp -d "${TMPDIR:-/tmp}/read-ticket.XXXXXX")" || fail20 write-failed "mktemp failed"
trap 'rm -rf "$W"' EXIT

if ! gh issue view "$KEY" --repo "$REPO" \
     --json number,title,body,comments,labels,state,url,author,assignees \
     >"$W/issue.json" 2>"$W/err"; then
  if grep -q 'Could not resolve' "$W/err"; then
    squad_emit REASON not-found
    squad_fail 10 "issue #$KEY not found in $REPO"
  fi
  squad_emit REASON gh-failed
  squad_fail 20 "gh issue view failed: $(head -n 1 "$W/err")"
fi
jq -e 'type == "object"' "$W/issue.json" >/dev/null 2>&1 || fail20 gh-failed "gh returned unreadable JSON"

# Optional lookups: any failure leaves the default.
echo '{}' > "$W/rest.json"; echo '[]' > "$W/sub.json"; echo '{}' > "$W/gql.json"
gh api -X GET "repos/$REPO/issues/$KEY" >"$W/rest.json.n" 2>/dev/null && mv "$W/rest.json.n" "$W/rest.json"
# Sub-issues: page through until an empty page (default page size is 30). A failed or
# non-array page 1 leaves []; a failed page after a good one, or no empty page within
# 50 pages, exits 20 (no file): a partial list must never read as the whole list.
SUB_PAGE=1; SUB_DONE=0; echo '[]' > "$W/sub.acc"
while [ "$SUB_PAGE" -le 50 ]; do
  if ! gh api -X GET "repos/$REPO/issues/$KEY/sub_issues?per_page=100&page=$SUB_PAGE" >"$W/sub.page" 2>/dev/null \
     || ! jq -e 'type == "array"' "$W/sub.page" >/dev/null 2>&1; then
    [ "$SUB_PAGE" -gt 1 ] && fail20 sub-issues-failed "sub-issues page $SUB_PAGE of #$KEY failed"
    echo '[]' > "$W/sub.acc"; SUB_DONE=1; break
  fi
  [ "$(jq 'length' "$W/sub.page")" -gt 0 ] || { SUB_DONE=1; break; }
  jq -s '.[0] + .[1]' "$W/sub.acc" "$W/sub.page" >"$W/sub.acc.n" && mv "$W/sub.acc.n" "$W/sub.acc" \
    || fail20 sub-issues-failed "could not merge sub-issues page $SUB_PAGE"
  SUB_PAGE=$((SUB_PAGE + 1))
done
[ "$SUB_DONE" = 1 ] || fail20 sub-issues-truncated "#$KEY has more than 50 pages of sub-issues"
mv "$W/sub.acc" "$W/sub.json"
OWNER="${REPO%%/*}"; NAME="${REPO#*/}"
gh api graphql -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){issue(number:$n){blockedBy(first:50){nodes{number}} blocking(first:50){nodes{number}}}}}' \
  -f o="$OWNER" -f r="$NAME" -F n="$KEY" >"$W/gql.json.n" 2>/dev/null && mv "$W/gql.json.n" "$W/gql.json"
for f in rest sub gql; do jq -e . "$W/$f.json" >/dev/null 2>&1 || { [ "$f" = sub ] && echo '[]' > "$W/$f.json" || echo '{}' > "$W/$f.json"; }; done

jq -n --slurpfile i "$W/issue.json" --slurpfile r "$W/rest.json" \
      --slurpfile s "$W/sub.json" --slurpfile g "$W/gql.json" '
  $i[0] as $i
  | (if ($r[0]|type) == "object" then $r[0] else {} end) as $r
  | (if ($s[0]|type) == "array" then $s[0] else [] end) as $s
  | (if ($g[0]|type) == "object" then $g[0] else {} end) as $g
  | ($g.data.repository.issue // {}) as $gi
  | ($i.author.login // "") as $rep
  | [($i.assignees // [])[] | .login] as $asg
  | {
      key: ($i.number | tostring),
      title: ($i.title // ""),
      description: ($i.body // ""),
      status: (($i.state // "") | ascii_downcase),
      labels: [($i.labels // [])[] | .name],
      fields: {},
      comments: [($i.comments // [])[]
        | (.author.login // "") as $a
        | { author_role: (if $a != "" and $a == $rep then "reporter"
                          elif $a != "" and ($asg | index($a)) != null then "assignee"
                          else "other" end),
            created: (.createdAt // ""),
            body: (.body // "") }],
      subtasks: [$s[] | select(type == "object" and .number != null)
        | { key: (.number | tostring), title: (.title // ""), status: ((.state // "") | ascii_downcase) }],
      links: (
        (if ($r.parent_issue_url // "") != ""
           then [{type: "parent", key: ($r.parent_issue_url | split("/") | last)}] else [] end)
        + [($gi.blockedBy.nodes // [])[] | select(.number != null) | {type: "blocked_by", key: (.number | tostring)}]
        + [($gi.blocking.nodes // [])[] | select(.number != null) | {type: "blocking", key: (.number | tostring)}]
      ),
      source: { tracker: "github", url: ($i.url // "") }
    }' > "$OUT" 2>"$W/jqerr" || fail20 map-failed "could not map the issue: $(head -n 1 "$W/jqerr")"

exit 0
