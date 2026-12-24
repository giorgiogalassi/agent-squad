#!/usr/bin/env bash
# Tests scripts/ci-nightly-report.sh: jobs of a nightly run -> report (#893). Needs jq.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
command -v jq >/dev/null || { echo "jq required"; exit 1; }
job() {  # job <name> <conclusion> [<step> <conclusion>]
  if [ "$#" -gt 2 ]; then s="[{\"name\":\"Set up job\",\"conclusion\":\"success\"},{\"name\":\"$3\",\"conclusion\":\"$4\"}]"; else s='[]'; fi
  printf '{"name":"%s","conclusion":"%s","html_url":"https://x/%s","steps":%s}' "$1" "$2" "$1" "$s"
}
go() { local IFS=,; out="$(printf '[%s]' "$*" | bash "$REPO_ROOT/scripts/ci-nightly-report.sh" https://run 2>&1)"; rc=$?; }
has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

OKJ="$(job a success 'Run shard' success)"
go "$OKJ"; [ "$rc" -eq 0 ] && has "All macOS jobs passed" && ok "all green exits 0" || bad "green: $rc $out"
go "$OKJ" "$(job b failure 'Run shard' failure)"
[ "$rc" -eq 10 ] && has "### Test failures" && has "[b](https://x/b): Run shard" && ! has Infrastructure && ok "failed step is a test failure" || bad "failure: $rc $out"
has "[a]" && bad "a green job is listed" || ok "green jobs are not listed"
go "$OKJ" "$(job c cancelled)"
[ "$rc" -eq 10 ] && has "no runner was assigned" && has "with no test failure" && ! has "### Test failures" && ok "cancelled with no step is infrastructure" || bad "no runner: $rc $out"
go "$(job d failure)"; [ "$rc" -eq 10 ] && has "no runner was assigned" && ! has "### Test failures" && ok "failed with no step is infrastructure" || bad "failed, no step: $rc $out"
go "$(job e cancelled 'Run shard' cancelled)"; [ "$rc" -eq 10 ] && has "### Cancelled while running" && ok "cancelled in a step is kept apart" || bad "cancelled: $rc $out"
go "$(job b failure 'Run shard' failure)" "$(job c cancelled)"
has "### Test failures" && has "### Infrastructure" && ok "both kinds are reported" || bad "both: $out"
out="$(printf '[]' | bash "$REPO_ROOT/scripts/ci-nightly-report.sh" https://run 2>&1)"; [ "$?" -eq 2 ] && ok "no jobs exits 2" || bad "no jobs"
out="$(printf 'x' | bash "$REPO_ROOT/scripts/ci-nightly-report.sh" https://run 2>&1)"; [ "$?" -eq 2 ] && ok "bad input exits 2" || bad "bad input"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
