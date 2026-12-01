#!/usr/bin/env bash
# squad-suite.sh -- run the full bash suite once on a branch and compare its
# failures with the base's (Ralph Phase 2e, before Reven). Contract:
# SCRIPT_CONTRACT.md. Bash 3.2 compatible; no jq, no gh.
#
# Usage:
#   squad-suite.sh run --base <ref> [--repo <dir>] [--suite-dir <rel>] [--pattern <glob>]
#                      [--cache-dir <dir>]
#
# run: runs every <repo>/<suite-dir>/<pattern> (default scripts/test-*.sh) with bash,
#   in <repo> as it is checked out (the branch under review). A test that fails is
#   re-run once on the branch; passing the second time is FLAKY, not a failure.
#   Each remaining failure is then run on the base: the base is exported with
#   `git archive` into a temp dir under the safe temp base and removed afterwards.
#   `git archive` writes nothing into the repository (no worktree metadata, no
#   index, no HEAD change), so a crash cannot leave a half-registered worktree in
#   the user's checkout; the tests resolve their paths from their own location, so
#   the exported tree is self-contained. Only the branch's failures are run on the
#   base (a test that passes on the branch needs no base run). A base verdict is
#   cached per base SHA and test name in <cache-dir> (default
#   <git-common-dir>/squad-suite-cache), so a batch runs each base test once.
#   A failing test that does not exist on the base is NEW (its own test).
#   Emits TESTS_RUN, TESTS_FAILED, FAILED_TESTS (comma list of names), BASE_SHA,
#   BASE_FAILED_TESTS (the branch failures that also fail on the base),
#   NEW_FAILURES (failing on the branch only), PRE_EXISTING (same as
#   BASE_FAILED_TESTS), FLAKY, DURATION_S, OUTCOME=unchanged, CHANGED=no.
#   Reaching the end is exit 0 whatever the failures are; the caller reads the keys.
#
# Exit: 0 done, 2 usage, 10 not a git repository, base ref unresolvable or no tests
#   found, 20 archive or temp directory failure.

. "$(dirname "${BASH_SOURCE[0]}")/squad-common.sh"

[ "${1:-}" = run ] || squad_fail 2 "usage: squad-suite.sh run --base <ref> [--repo <dir>] [--suite-dir <rel>] [--pattern <glob>] [--cache-dir <dir>]"
shift
BASE=""; REPO="."; SUITE="scripts"; PATTERN="test-*.sh"; CACHE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base|--repo|--suite-dir|--pattern|--cache-dir)
      [ $# -ge 2 ] || squad_fail 2 "$1 needs a value" ;;
  esac
  case "$1" in
    --base) BASE="$2"; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    --suite-dir) SUITE="$2"; shift 2 ;;
    --pattern) PATTERN="$2"; shift 2 ;;
    --cache-dir) CACHE="$2"; shift 2 ;;
    *) squad_fail 2 "unknown argument: $1" ;;
  esac
done
[ -n "$BASE" ] || squad_fail 2 "--base is required"

REPO="$(cd "$REPO" 2>/dev/null && pwd -P)" || squad_fail 10 "repo directory not found"
git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || squad_fail 10 "not a git repository: $REPO"
BASE_SHA="$(git -C "$REPO" rev-parse --verify --quiet "$BASE^{commit}")" || squad_fail 10 "base ref does not resolve: $BASE"
[ -n "$BASE_SHA" ] || squad_fail 10 "base ref does not resolve: $BASE"
[ -d "$REPO/$SUITE" ] || squad_fail 10 "suite directory not found: $SUITE"

TESTS=""
for f in "$REPO/$SUITE"/$PATTERN; do
  [ -f "$f" ] && TESTS="$TESTS ${f##*/}"
done
[ -n "$TESTS" ] || squad_fail 10 "no tests match $SUITE/$PATTERN"

if [ -z "$CACHE" ]; then
  GC="$(squad_git_common_dir "$REPO")"
  [ -n "$GC" ] && CACHE="$GC/squad-suite-cache"
fi
[ -n "$CACHE" ] && mkdir -p "$CACHE" 2>/dev/null
CFILE=""; [ -n "$CACHE" ] && [ -d "$CACHE" ] && CFILE="$CACHE/$BASE_SHA.txt"

BASE_TMP=""; WORK=""
cleanup() {
  case "$BASE_TMP" in "$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P)"/?*) rm -rf "$BASE_TMP" ;; esac
  case "$WORK" in "$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P)"/?*) rm -rf "$WORK" ;; esac
}
trap cleanup EXIT
WORK="$(mktemp -d "${TMPDIR:-/tmp}/squad-suite.XXXXXX")" || squad_fail 20 "cannot create a temp directory"

START="$(date +%s)"
RUN=0; FAILED=""; FLAKY=""
for t in $TESTS; do
  RUN=$((RUN+1))
  if ! (cd "$REPO" && bash "$SUITE/$t" </dev/null >"$WORK/out.log" 2>&1); then
    if (cd "$REPO" && bash "$SUITE/$t" </dev/null >"$WORK/out.log" 2>&1); then
      FLAKY="$FLAKY $t"
    else
      FAILED="$FAILED $t"
    fi
  fi
done

cache_get() {  # cache_get <test> -> pass|fail|missing|"" (unknown)
  [ -n "$CFILE" ] && [ -f "$CFILE" ] || return 0
  sed -n "s/^$1 //p" "$CFILE" | tail -n 1
}

PRE=""; NEW=""
for t in $FAILED; do
  v="$(cache_get "$t")"
  if [ -z "$v" ]; then
    if [ -z "$BASE_TMP" ]; then
      BASE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/squad-suite-base.XXXXXX")" || squad_fail 20 "cannot create a temp directory"
      (cd "$REPO" && git archive "$BASE_SHA") 2>/dev/null | tar -x -C "$BASE_TMP" 2>/dev/null \
        || squad_fail 20 "git archive of $BASE_SHA failed"
    fi
    if [ ! -f "$BASE_TMP/$SUITE/$t" ]; then v=missing
    elif (cd "$BASE_TMP" && bash "$SUITE/$t" </dev/null >"$WORK/out.log" 2>&1); then v=pass
    else v=fail; fi
    [ -n "$CFILE" ] && printf '%s %s\n' "$t" "$v" >>"$CFILE" 2>/dev/null
  fi
  if [ "$v" = fail ]; then PRE="$PRE $t"; else NEW="$NEW $t"; fi
done

END="$(date +%s)"
csv() { local o="" x; for x in $1; do o="${o:+$o,}$x"; done; printf '%s' "$o"; }
NF=0; for t in $FAILED; do NF=$((NF+1)); done
squad_emit TESTS_RUN "$RUN"
squad_emit TESTS_FAILED "$NF"
squad_emit FAILED_TESTS "$(csv "$FAILED")"
squad_emit BASE_SHA "$BASE_SHA"
squad_emit BASE_FAILED_TESTS "$(csv "$PRE")"
squad_emit NEW_FAILURES "$(csv "$NEW")"
squad_emit PRE_EXISTING "$(csv "$PRE")"
squad_emit FLAKY "$(csv "$FLAKY")"
squad_emit DURATION_S "$((END-START))"
squad_emit OUTCOME unchanged
squad_emit CHANGED no
exit 0
