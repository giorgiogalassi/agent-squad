#!/usr/bin/env bash
# Turn the jobs of a nightly run into a report (#893).
# Usage: scripts/ci-nightly-report.sh <run-url> < jobs.json
# jobs.json is an array of job objects from the GitHub Actions API.
# Prints Markdown. Exit: 0 all jobs passed, 10 at least one did not, 2 bad input.
# A job that ran no step never got a runner: that is infrastructure, not a test failure.
set -u
url="${1:-}"
[ -n "$url" ] || { echo "usage: $0 <run-url> < jobs.json" >&2; exit 2; }
json="$(cat)"
printf '%s' "$json" | jq -e 'type == "array" and length > 0' >/dev/null 2>&1 \
  || { echo "no jobs in the input" >&2; exit 2; }
names() {  # names <kind>: the jobs of that kind, one Markdown bullet each
  printf '%s' "$json" | jq -r --arg k "$1" '
    def kind:
      if .conclusion == "success" then "ok"
      elif ((.steps // []) | map(select(.conclusion != null and .conclusion != "skipped")) | length) == 0 then "infra"
      elif .conclusion == "cancelled" then "cancelled"
      else "failed" end;
    .[] | select(kind == $k)
    | "- [\(.name)](\(.html_url // ""))"
      + (if $k == "failed" then ": " + ([.steps[] | select(.conclusion == "failure" or .conclusion == "timed_out") | .name] | join(", ")) else "" end)'
}
failed="$(names failed)"; infra="$(names infra)"; cancelled="$(names cancelled)"
if [ -z "$failed$infra$cancelled" ]; then echo "All macOS jobs passed: [run]($url)."; exit 0; fi
if [ -n "$failed" ]; then echo "The nightly macOS run has test failures: [run]($url)."
else echo "The nightly macOS run is incomplete, with no test failure: [run]($url)."; fi
[ -n "$failed" ] && printf '\n### Test failures\n%s\n' "$failed"
[ -n "$infra" ] && printf '\n### Infrastructure: no runner was assigned\n%s\n' "$infra"
[ -n "$cancelled" ] && printf '\n### Cancelled while running\n%s\n' "$cancelled"
exit 10
