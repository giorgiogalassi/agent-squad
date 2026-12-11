#!/usr/bin/env bash
# Tests for claude/hooks/squad-suite.sh with a tiny fake suite in a throwaway
# git repo (a passing, a newly failing, a base-failing and a flaky test). The real
# suite is never run here.
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$REPO_ROOT/claude/hooks/squad-suite.sh"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-squad-suite TMP
PASS=0; FAIL=0
check() {  # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   - $1"
  else FAIL=$((FAIL+1)); echo "FAIL - $1"; echo "  expected: $2"; echo "  actual:   $3"; fi
}
key() { sed -n "s/^$1=//p" <<<"$OUT" | head -n 1; }

R="$TMP/repo"; mkdir -p "$R/scripts"
g() { git -C "$R" -c user.email=t@t -c user.name=t "$@"; }
git -C "$R" init -q
printf '#!/usr/bin/env bash\nexit 0\n' > "$R/scripts/test-ok.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$R/scripts/test-safe-tmproot.sh"
printf '#!/usr/bin/env bash\necho base red; exit 1\n' > "$R/scripts/test-vault-check.sh"
g add -A >/dev/null; g commit -q -m base
g branch -M main

# 1. branch breaks test-safe-tmproot only (and the base already has a red test)
g checkout -q -b feat
printf '#!/usr/bin/env bash\nexit 1\n' > "$R/scripts/test-safe-tmproot.sh"
g commit -q -am break
OUT="$(bash "$S" run --base main --repo "$R" --cache-dir "$TMP/cache" 2>"$TMP/err")"; RC=$?
check "exit 0" 0 "$RC"
check "tests run" 3 "$(key TESTS_RUN)"
check "tests failed" 2 "$(key TESTS_FAILED)"
check "new failure names the broken test" test-safe-tmproot.sh "$(key NEW_FAILURES)"
check "base failure is pre-existing" test-vault-check.sh "$(key PRE_EXISTING)"
check "base failed tests" test-vault-check.sh "$(key BASE_FAILED_TESTS)"
check "base sha" "$(git -C "$R" rev-parse main)" "$(key BASE_SHA)"
check "duration present" yes "$([ -n "$(key DURATION_S)" ] && echo yes)"
check "checkout untouched" "feat" "$(git -C "$R" branch --show-current)"
check "no worktree left" 1 "$(git -C "$R" worktree list | wc -l | tr -d ' ')"
check "base verdict cached" "test-safe-tmproot.sh pass" "$(grep safe "$TMP/cache/$(key BASE_SHA).txt")"

# 2. cache hit: a poisoned cache is trusted, proving the base is not re-run
printf 'test-vault-check.sh pass\n' > "$TMP/cache/$(key BASE_SHA).txt"
OUT="$(bash "$S" run --base main --repo "$R" --cache-dir "$TMP/cache" 2>/dev/null)"
check "cached base verdict used" "test-safe-tmproot.sh,test-vault-check.sh" "$(key NEW_FAILURES)"
rm -rf "$TMP/cache"

# 3. a new test that fails is NEW (missing on the base); a flaky one is not a failure
printf '#!/usr/bin/env bash\nexit 0\n' > "$R/scripts/test-safe-tmproot.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R/scripts/test-new.sh"
printf '#!/usr/bin/env bash\nf="$(dirname "$0")/.flaky"\nif [ -f "$f" ]; then exit 0; fi\n: > "$f"; exit 1\n' > "$R/scripts/test-flaky.sh"
OUT="$(bash "$S" run --base main --repo "$R" --cache-dir "$TMP/cache" 2>/dev/null)"
check "new failing test is NEW" test-new.sh "$(key NEW_FAILURES)"
check "flaky reported, not failed" test-flaky.sh "$(key FLAKY)"
check "pre-existing still listed" test-vault-check.sh "$(key PRE_EXISTING)"

# 4. clean branch
rm -f "$R/scripts/test-new.sh" "$R/scripts/test-flaky.sh" "$R/scripts/.flaky"
OUT="$(bash "$S" run --base main --repo "$R" --cache-dir "$TMP/cache" 2>/dev/null)"
check "no new failures" "" "$(key NEW_FAILURES)"

# 5. hardening: timeout, base retry, git in the base export, narrowed runs
R2="$TMP/repo2"; mkdir -p "$R2/scripts"
g2() { git -C "$R2" -c user.email=t@t -c user.name=t "$@"; }
git -C "$R2" init -q
printf '#!/usr/bin/env bash\nexit 0\n' > "$R2/scripts/test-hang.sh"
printf '#!/usr/bin/env bash\nm="$(dirname "$0")/.m"\nif [ -f "$m" ]; then exit 0; fi\n: > "$m"; exit 1\n' > "$R2/scripts/test-basefl.sh"
printf '#!/usr/bin/env bash\ngit -C "$(dirname "$0")/.." log -1 --format=%%H >/dev/null 2>&1\n' > "$R2/scripts/test-gitlog.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$R2/scripts/test-other.sh"
printf '#!/usr/bin/env bash\nsleep 30\n' > "$R2/scripts/test-basehang.sh"
g2 add -A >/dev/null; g2 commit -q -m base; g2 branch -M main
g2 checkout -q -b feat
printf '#!/usr/bin/env bash\nsleep 30\n' > "$R2/scripts/test-hang.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R2/scripts/test-basefl.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R2/scripts/test-gitlog.sh"
g2 commit -q -am change
T0="$(date +%s)"
OUT="$(bash "$S" run --base main --repo "$R2" --cache-dir "$TMP/cache2" --timeout 2 2>/dev/null)"
check "hang finishes quickly" yes "$([ $(( $(date +%s) - T0 )) -lt 25 ] && echo yes)"
check "timeout is reported" test-basehang.sh,test-hang.sh "$(key TIMED_OUT)"
case ",$(key FAILED_TESTS)," in *,test-hang.sh,*) r=yes ;; *) r=no ;; esac
check "timeout counts as a failure" yes "$r"
check "base fail-once-then-pass is cached pass" "test-basefl.sh pass" "$(grep basefl "$TMP/cache2/$(key BASE_SHA).txt")"
check "git test passes in the base export" "test-gitlog.sh pass" "$(grep gitlog "$TMP/cache2/$(key BASE_SHA).txt")"
check "base timeout is not cached" "" "$(grep basehang "$TMP/cache2/$(key BASE_SHA).txt")"
case ",$(key PRE_EXISTING)," in *,test-basehang.sh,*) r=yes ;; *) r=no ;; esac
check "base timeout still reported as pre-existing" yes "$r"
rm -rf "$TMP/cache2"
OUT="$(bash "$S" run --base main --repo "$R2" --cache-dir "$TMP/cache2" --only test-other.sh 2>/dev/null)"
check "--only runs the selection" 1 "$(key TESTS_RUN)"
OUT="$(bash "$S" run --base main --repo "$R2" --cache-dir "$TMP/cache2" --changed-since main --timeout 2 2>/dev/null)"
check "--changed-since runs the changed tests" 3 "$(key TESTS_RUN)"
OUT="$(bash "$S" run --base main --repo "$R2" --cache-dir "$TMP/cache2" --only test-nope.sh 2>/dev/null)"; rc=$?
check "empty narrowed selection is exit 0" 0 "$rc"
check "empty narrowed selection reports NARROWED=yes" yes "$(key NARROWED)"
check "empty narrowed selection runs nothing" 0 "$(key TESTS_RUN)"
git -C "$R2" -c user.email=t@t -c user.name=t commit -q --allow-empty -m e
printf 'x\n' > "$R2/scripts/shared-lib.sh"; git -C "$R2" add -A; git -C "$R2" -c user.email=t@t -c user.name=t commit -q -m shared
OUT="$(bash "$S" run --base main --repo "$R2" --cache-dir "$TMP/cache2" --only test-nope.sh --changed-since HEAD~1 2>/dev/null)"
check "unmatched changed file is reported" scripts/shared-lib.sh "$(key UNMATCHED_CHANGED)"
bash "$S" run --base main --repo "$R2" --pattern 'nomatch-*.sh' >/dev/null 2>&1; check "no tests at all is exit 10" 10 "$?"
rm -rf "$TMP/cache3"
OUT="$(env -i PATH="$PATH" HOME=/nonexistent GIT_CONFIG_NOSYSTEM=1 TMPDIR="$TMP" bash "$S" run --base main --repo "$R2" --cache-dir "$TMP/cache3" --timeout 2 2>/dev/null)"; rc=$?
check "base export works without a git identity" 0 "$rc"
bash "$S" run --base main --repo "$R2" --timeout x >/dev/null 2>&1; check "bad timeout is exit 2" 2 "$?"

# 5b. plugin suite dirs (lore/scripts): discovered by default, prefixed names, base comparison
R3="$TMP/repo3"; mkdir -p "$R3/scripts" "$R3/lore/scripts"
g3() { git -C "$R3" -c user.email=t@t -c user.name=t "$@"; }
git -C "$R3" init -q
printf '#!/usr/bin/env bash\nexit 0\n' > "$R3/scripts/test-a.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$R3/scripts/test-same.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$R3/lore/scripts/test-same.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$R3/lore/scripts/test-lorefix.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R3/lore/scripts/test-lorered.sh"
g3 add -A >/dev/null; g3 commit -q -m base; g3 branch -M main
g3 checkout -q -b feat
printf '#!/usr/bin/env bash\nexit 1\n' > "$R3/lore/scripts/test-lorefix.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R3/lore/scripts/test-lorenew.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$R3/scripts/test-same.sh"
printf 'x\n' > "$R3/lore/scripts/helper.sh"
g3 add -A >/dev/null; g3 commit -q -m change
OUT="$(bash "$S" run --base main --repo "$R3" --cache-dir "$TMP/cache4" 2>/dev/null)"
check "default suite covers scripts and lore/scripts" 6 "$(key TESTS_RUN)"
check "lore failures are prefixed, same-named tests stay distinct" "test-same.sh,lore/scripts/test-lorefix.sh,lore/scripts/test-lorenew.sh,lore/scripts/test-lorered.sh" "$(key FAILED_TESTS)"
check "lore new failures (base-passing and missing)" "test-same.sh,lore/scripts/test-lorefix.sh,lore/scripts/test-lorenew.sh" "$(key NEW_FAILURES)"
check "lore base failure is pre-existing" lore/scripts/test-lorered.sh "$(key PRE_EXISTING)"
check "lore base verdict cached under the prefixed name" "lore/scripts/test-lorefix.sh pass" "$(grep lorefix "$TMP/cache4/$(key BASE_SHA).txt")"
OUT="$(bash "$S" run --base main --repo "$R3" --cache-dir "$TMP/cache4" --only lore/scripts/test-lorefix.sh 2>/dev/null)"
check "--only accepts a prefixed name" lore/scripts/test-lorefix.sh "$(key FAILED_TESTS)"
OUT="$(bash "$S" run --base main --repo "$R3" --cache-dir "$TMP/cache4" --only test-same.sh 2>/dev/null)"
check "--only bare name means scripts/" 1 "$(key TESTS_RUN)"
OUT="$(bash "$S" run --base main --repo "$R3" --cache-dir "$TMP/cache4" --changed-since main 2>/dev/null)"
check "--changed-since reports unmatched lore files" "lore/scripts/helper.sh" "$(key UNMATCHED_CHANGED)"
check "--changed-since runs changed lore and scripts tests" 3 "$(key TESTS_RUN)"
OUT="$(bash "$S" run --base main --repo "$R3" --cache-dir "$TMP/cache4" --suite-dir scripts 2>/dev/null)"
check "--suite-dir limits the suite" 2 "$(key TESTS_RUN)"
OUT="$(bash "$S" run --base main --repo "$R3" --cache-dir "$TMP/cache4" --suite-dir lore/scripts 2>/dev/null)"
check "--suite-dir alone names its tests bare" "test-lorefix.sh,test-lorenew.sh,test-lorered.sh" "$(key FAILED_TESTS)"

# 6. usage and preconditions
bash "$S" run --repo "$R" >/dev/null 2>&1; check "missing --base is exit 2" 2 "$?"
bash "$S" run --base nope --repo "$R" >/dev/null 2>&1; check "bad base is exit 10" 10 "$?"
bash "$S" run --base main --repo "$TMP" >/dev/null 2>&1; check "not a repo is exit 10" 10 "$?"
bash "$S" bogus >/dev/null 2>&1; check "unknown verb is exit 2" 2 "$?"

echo; echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
