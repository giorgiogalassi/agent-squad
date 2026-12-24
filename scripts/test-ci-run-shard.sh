#!/usr/bin/env bash
# Tests scripts/ci-run-shard.sh in a small copy of the repo layout. Plain bash 3.2.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-ci-run-shard TMP
R="$TMP/r"; mkdir -p "$R/scripts"
cp "$REPO_ROOT/scripts/ci-run-shard.sh" "$R/scripts/"
echo 'echo ran-good' > "$R/scripts/test-good.sh"
echo 'echo ran-broken; exit 3' > "$R/scripts/test-broken.sh"
printf '# list\na-1 scripts/test-good.sh\na-2 scripts/test-broken.sh\na-2 scripts/test-good.sh\n' > "$R/scripts/ci-shards.txt"
go() { out="$(bash "$R/scripts/ci-run-shard.sh" "$@" 2>&1)"; rc=$?; }
has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

go a-1; [ "$rc" -eq 0 ] && has ran-good && ok "a green shard exits 0" || bad "green: $rc $out"
go a-2; [ "$rc" -eq 1 ] && has ran-good && has "FAILED shard a-2: scripts/test-broken.sh" && ok "a failure is reported and does not stop the shard" || bad "failure: $rc $out"
go a-9; [ "$rc" -eq 2 ] && ok "unknown shard exits 2" || bad "unknown shard: $rc"
go;     [ "$rc" -eq 2 ] && ok "no argument exits 2" || bad "no argument: $rc"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
