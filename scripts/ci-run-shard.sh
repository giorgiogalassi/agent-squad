#!/usr/bin/env bash
# Run one shard of the hook tests listed in scripts/ci-shards.txt (#737).
# Usage: scripts/ci-run-shard.sh <shard>
# Runs every script of the shard (does not stop at the first failure) and exits 1
# if any failed. On macOS the scripts run under /bin/bash (3.2), as the old
# per-script steps did; test-worktree.sh keeps plain `bash` as before.
set -u
cd "$(dirname "$0")/.." || exit 2
shard="${1:-}"
case "$shard" in ''|*[!0-9]*) echo "usage: $0 <shard>" >&2; exit 2;; esac
scripts="$(awk -v s="$shard" '$1 == s { print $2 }' scripts/ci-shards.txt)"
if [ -z "$scripts" ]; then echo "no scripts in shard $shard" >&2; exit 2; fi
failed=""
for t in $scripts; do
  sh=bash
  if [ "$(uname -s)" = "Darwin" ] && [ "$t" != "scripts/test-worktree.sh" ]; then sh=/bin/bash; fi
  echo "::group::$t"
  start=$(date +%s)
  if "$sh" "$t"; then rc=0; else rc=$?; fi
  echo "::endgroup::"
  echo "$t: exit $rc in $(( $(date +%s) - start ))s"
  [ "$rc" -eq 0 ] || failed="$failed $t"
done
if [ -n "$failed" ]; then echo "FAILED shard $shard:$failed" >&2; exit 1; fi
echo "shard $shard: all passed"
