#!/usr/bin/env bash
# Run one shard of the tests listed in scripts/ci-shards.txt (#737, #893).
# Usage: scripts/ci-run-shard.sh <shard> [--uses-lore] [--isolate-lore]
#   --uses-lore      run only the squad tests that use Lore (for a PR that changes lore/ only)
#   --isolate-lore   move lore/ away while the other squad tests run (CI only: it changes
#                    the checkout). Such a test then fails if it needs Lore after all.
# A squad test uses Lore when its text contains the word "lore", in any case. That is the
# whole list: there is nothing to keep up to date, and --isolate-lore proves it is complete.
# Runs every script of the shard (does not stop at the first failure) and exits 1
# if any failed. On macOS the scripts run under /bin/bash (3.2), as the old
# per-script steps did; test-worktree.sh keeps plain `bash` as before.
set -u
cd "$(dirname "$0")/.." || exit 2
usage() { echo "usage: $0 <shard> [--uses-lore] [--isolate-lore]" >&2; exit 2; }
shard="${1:-}"; [ "$#" -gt 0 ] && shift
case "$shard" in ''|*[!a-z0-9-]*|-*) usage ;; esac
only_users=0; isolate=0
for a in "$@"; do
  case "$a" in --uses-lore) only_users=1 ;; --isolate-lore) isolate=1 ;; *) usage ;; esac
done
scripts="$(awk -v s="$shard" '$1 == s { print $2 }' scripts/ci-shards.txt)"
if [ -z "$scripts" ]; then echo "no scripts in shard $shard" >&2; exit 2; fi

users=""; others=""
for t in $scripts; do
  case "$t" in
    lore/*) users="$users $t" ;;
    *) if grep -qi lore "$t"; then users="$users $t"; else others="$others $t"; fi ;;
  esac
done
[ "$only_users" -eq 1 ] && others=""

HIDDEN=".ci-hidden-lore"
restore() { [ -d "$HIDDEN" ] && mv "$HIDDEN" lore; return 0; }
trap restore EXIT
trap 'exit 130' INT TERM

failed=""
run() {
  local t="$1" sh=bash start rc
  if [ "$(uname -s)" = "Darwin" ] && [ "$t" != "scripts/test-worktree.sh" ]; then sh=/bin/bash; fi
  echo "::group::$t"
  start=$(date +%s)
  if "$sh" "$t"; then rc=0; else rc=$?; fi
  echo "::endgroup::"
  echo "$t: exit $rc in $(( $(date +%s) - start ))s"
  [ "$rc" -eq 0 ] || failed="$failed $t"
}
for t in $users; do run "$t"; done
if [ -n "$others" ]; then
  if [ "$isolate" -eq 1 ] && [ -d lore ]; then
    mv lore "$HIDDEN" || exit 2
    echo "lore/ is hidden for the next tests. If one fails here only, it uses Lore: say so in a comment in that test."
  fi
  for t in $others; do run "$t"; done
fi
if [ -n "$failed" ]; then echo "FAILED shard $shard:$failed" >&2; exit 1; fi
if [ -z "$users$others" ]; then echo "shard $shard: no test to run"; else echo "shard $shard: all passed"; fi
