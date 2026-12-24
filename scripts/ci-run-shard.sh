#!/usr/bin/env bash
# Run one shard of the tests listed in scripts/ci-shards.txt (#737).
# Usage: scripts/ci-run-shard.sh <shard>
# Runs every script of the shard (does not stop at the first failure) and exits 1
# if any failed.
set -u
cd "$(dirname "$0")/.." || exit 2
shard="${1:-}"
[ -n "$shard" ] || { echo "usage: $0 <shard>" >&2; exit 2; }
scripts="$(awk -v s="$shard" '$1 == s { print $2 }' scripts/ci-shards.txt)"
if [ -z "$scripts" ]; then echo "no scripts in shard $shard" >&2; exit 2; fi
failed=""
for t in $scripts; do
  echo "::group::$t"
  start=$(date +%s)
  if bash "$t"; then rc=0; else rc=$?; fi
  echo "::endgroup::"
  echo "$t: exit $rc in $(( $(date +%s) - start ))s"
  [ "$rc" -eq 0 ] || failed="$failed $t"
done
if [ -n "$failed" ]; then echo "FAILED shard $shard:$failed" >&2; exit 1; fi
echo "shard $shard: all passed"
