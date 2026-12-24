#!/usr/bin/env bash
# Tests scripts/ci-run-shard.sh in a small copy of the repo layout (#893). Plain bash 3.2.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-ci-run-shard TMP
R="$TMP/r"; mkdir -p "$R/scripts" "$R/lore/scripts"
cp "$REPO_ROOT/scripts/ci-run-shard.sh" "$R/scripts/"
echo 'echo ran-lore-own' > "$R/lore/scripts/test-own.sh"
echo '[ -d lore ] && echo ran-user' > "$R/scripts/test-user.sh"                 # says lore
echo 'echo ran-plain' > "$R/scripts/test-plain.sh"
printf 'd=lo; d="${d}re"; [ -d "$d" ] && echo ran-secret\n' > "$R/scripts/test-secret.sh"  # needs it, does not say so
echo 'echo ran-broken; exit 3' > "$R/scripts/test-broken.sh"
cat > "$R/scripts/ci-shards.txt" <<'S'
# list
lore-1 lore/scripts/test-own.sh
squad-1 scripts/test-user.sh
squad-1 scripts/test-plain.sh
squad-2 scripts/test-secret.sh
squad-3 scripts/test-broken.sh
squad-3 scripts/test-plain.sh
S
go() { out="$(bash "$R/scripts/ci-run-shard.sh" "$@" 2>&1)"; rc=$?; }
has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

go lore-1;  [ "$rc" -eq 0 ] && has ran-lore-own && ok "named shard runs" || bad "named shard: $rc $out"
go squad-1; [ "$rc" -eq 0 ] && has ran-user && has ran-plain && ok "all tests of the shard run" || bad "all tests: $rc $out"
go squad-1 --uses-lore; [ "$rc" -eq 0 ] && has ran-user && ! has ran-plain && ok "--uses-lore runs only the users" || bad "--uses-lore: $rc $out"
go squad-3 --uses-lore; [ "$rc" -eq 0 ] && has "no test to run" && ok "--uses-lore with no user passes" || bad "--uses-lore, none: $rc $out"
go squad-1 --isolate-lore; [ "$rc" -eq 0 ] && has ran-user && has ran-plain && ok "--isolate-lore keeps lore/ for the users" || bad "--isolate-lore: $rc $out"
go squad-2; [ "$rc" -eq 0 ] && ok "a silent user passes without isolation" || bad "silent user: $rc $out"
go squad-2 --isolate-lore; [ "$rc" -eq 1 ] && has "FAILED shard squad-2: scripts/test-secret.sh" && ok "--isolate-lore catches a silent user" || bad "silent user not caught: $rc $out"
[ -f "$R/lore/scripts/test-own.sh" ] && [ ! -e "$R/.ci-hidden-lore" ] && ok "lore/ is back after a failure" || bad "lore/ was not restored"
go squad-3; [ "$rc" -eq 1 ] && has ran-plain && ok "a failure does not stop the shard" || bad "failure stops: $rc $out"
go squad-9; [ "$rc" -eq 2 ] && ok "unknown shard exits 2" || bad "unknown shard: $rc"
go;         [ "$rc" -eq 2 ] && ok "no argument exits 2" || bad "no argument: $rc"
go squad-1 --bogus; [ "$rc" -eq 2 ] && ok "unknown option exits 2" || bad "unknown option: $rc"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
