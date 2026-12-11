#!/usr/bin/env bash
# squad-suite.sh -- run the full bash suite once on a branch and compare its
# failures with the base's (Ralph Phase 2e, before Reven). Contract:
# SCRIPT_CONTRACT.md. Bash 3.2 compatible; no jq, no gh.
#
# Usage:
#   squad-suite.sh run --base <ref> [--repo <dir>] [--suite-dir <rel[,rel]>] [--pattern <glob>]
#                      [--cache-dir <dir>] [--timeout <s>] [--only <a.sh,b.sh>]
#                      [--changed-since <ref>]
#
# run: runs every <repo>/<suite-dir>/<pattern> (default: scripts/test-*.sh plus
#   <plugin>/scripts/test-*.sh of every top-level plugin dir, e.g. lore/scripts) with bash,
#   Test names: bare (test-x.sh) for the first suite dir (scripts), repo-relative
#   (lore/scripts/test-x.sh) for the others, so a name is never ambiguous; --only and
#   every list key use these names.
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
#   Each test run (branch and base) is killed after --timeout seconds (default 600;
#   0 = no limit; portable, perl alarm, no GNU timeout); a timeout is a failure,
#   named in TIMED_OUT. A base failure is re-run once before `fail` is cached, so a
#   transient base failure never masks a real failure of that test later. The base
#   export is made a git repository (one commit) so a test that reads its own repo
#   behaves as in a checkout.
#   Narrowing (fix rounds): --only runs just the named tests; --changed-since <ref>
#   adds the tests whose file changed in <ref>..HEAD and the test-<name>.sh of every
#   changed file <name>.<ext>. With either flag the tests run are that selection.
#   Emits TESTS_RUN, TESTS_FAILED, FAILED_TESTS (comma list of names), BASE_SHA,
#   BASE_FAILED_TESTS (the branch failures that also fail on the base),
#   NEW_FAILURES (failing on the branch only), PRE_EXISTING (same as
#   BASE_FAILED_TESTS), FLAKY, TIMED_OUT, DURATION_S, OUTCOME=unchanged, CHANGED=no.
#   Reaching the end is exit 0 whatever the failures are; the caller reads the keys.
#
# Exit: 0 done, 2 usage, 10 not a git repository, base ref unresolvable or no tests
#   found, 20 archive or temp directory failure.

. "$(dirname "${BASH_SOURCE[0]}")/../core/hooks/squad-common.sh"

[ "${1:-}" = run ] || squad_fail 2 "usage: squad-suite.sh run --base <ref> [--repo <dir>] [--suite-dir <rel[,rel]>] [--pattern <glob>] [--cache-dir <dir>] [--timeout <s>] [--only <list>] [--changed-since <ref>]"
shift
BASE=""; REPO="."; SUITE=""; PATTERN="test-*.sh"; CACHE=""; TMO=600; ONLY=""; SINCE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base|--repo|--suite-dir|--pattern|--cache-dir|--timeout|--only|--changed-since)
      [ $# -ge 2 ] || squad_fail 2 "$1 needs a value" ;;
  esac
  case "$1" in
    --base) BASE="$2"; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    --suite-dir) SUITE="$2"; shift 2 ;;
    --pattern) PATTERN="$2"; shift 2 ;;
    --cache-dir) CACHE="$2"; shift 2 ;;
    --timeout) TMO="$2"; shift 2 ;;
    --only) ONLY="$2"; shift 2 ;;
    --changed-since) SINCE="$2"; shift 2 ;;
    *) squad_fail 2 "unknown argument: $1" ;;
  esac
done
[ -n "$BASE" ] || squad_fail 2 "--base is required"
case "$TMO" in ''|*[!0-9]*) squad_fail 2 "--timeout needs whole seconds" ;; esac

REPO="$(cd "$REPO" 2>/dev/null && pwd -P)" || squad_fail 10 "repo directory not found"
git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || squad_fail 10 "not a git repository: $REPO"
BASE_SHA="$(git -C "$REPO" rev-parse --verify --quiet "$BASE^{commit}")" || squad_fail 10 "base ref does not resolve: $BASE"
[ -n "$BASE_SHA" ] || squad_fail 10 "base ref does not resolve: $BASE"
# suite dirs: --suite-dir (comma list, each must exist) or scripts + every <plugin>/scripts
SUITES=""
if [ -n "$SUITE" ]; then
  for d in $(printf '%s' "$SUITE" | tr ',' ' '); do
    d="${d%/}"
    [ -d "$REPO/$d" ] || squad_fail 10 "suite directory not found: $d"
    SUITES="$SUITES $d"
  done
else
  [ -d "$REPO/scripts" ] && SUITES=" scripts"
  for d in "$REPO"/*/scripts; do
    [ -d "$d" ] && SUITES="$SUITES ${d#"$REPO"/}"
  done
  [ -n "$SUITES" ] || squad_fail 10 "suite directory not found: scripts"
fi
set -- $SUITES; SUITE1="$1"

# tname <suite-dir> <file>: bare for the first suite dir, repo-relative otherwise.
# tpath <name>: the repo-relative path of a test name.
tname() { if [ "$1" = "$SUITE1" ]; then printf '%s' "$2"; else printf '%s/%s' "$1" "$2"; fi; }
tpath() { case "$1" in */*) printf '%s' "$1" ;; *) printf '%s/%s' "$SUITE1" "$1" ;; esac; }

NARROWED=no; UNMATCHED=""
TESTS=""
for d in $SUITES; do
  for f in "$REPO/$d"/$PATTERN; do
    [ -f "$f" ] && TESTS="$TESTS $(tname "$d" "${f##*/}")"
  done
done
if [ -n "$ONLY" ] || [ -n "$SINCE" ]; then
  NARROWED=yes
  WANT=" $(printf '%s' "$ONLY" | tr ',' ' ') "
  if [ -n "$SINCE" ]; then
    git -C "$REPO" rev-parse --verify --quiet "$SINCE^{commit}" >/dev/null || squad_fail 10 "ref does not resolve: $SINCE"
    for c in $(git -C "$REPO" diff --name-only "$SINCE"..HEAD 2>/dev/null); do
      b="${c##*/}"; b="${b%.*}"; found=no
      for d in $SUITES; do
        WANT="$WANT $(tname "$d" "test-$b.sh") "
        [ -f "$REPO/$d/test-$b.sh" ] && found=yes
        case "$c" in "$d"/*) [ "${c#"$d"/}" = "${c##*/}" ] && WANT="$WANT $(tname "$d" "${c##*/}") " ;; esac
      done
      if [ "$found" = no ]; then
        hit=no
        for d in $SUITES; do case " $TESTS " in *" $(tname "$d" "${c##*/}") "*) [ "$c" = "$d/${c##*/}" ] && hit=yes ;; esac; done
        [ "$hit" = yes ] || UNMATCHED="${UNMATCHED:+$UNMATCHED,}$c"
      fi
    done
  fi
  SEL=""
  for t in $TESTS; do case "$WANT" in *" $t "*) SEL="$SEL $t" ;; esac; done
  TESTS="$SEL"
fi
# a narrowed run may legitimately select nothing: report it (NARROWED=yes, TESTS_RUN=0),
# never exit 10, so the caller cannot skip it silently
[ -n "$TESTS" ] || [ "$NARROWED" = yes ] || squad_fail 10 "no tests match $PATTERN in:$SUITES"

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

# run_test <dir> <test>: bash <suite>/<test> in <dir>, killed (whole process group)
# after $TMO seconds; exit 124 on timeout. perl is in the base macOS/Linux install.
run_test() {
  if [ "$TMO" -gt 0 ]; then
    (cd "$1" && perl -e '
      my $t = shift; my $pid = fork();
      if (!$pid) { setpgrp(0, 0); open(STDIN, "<", "/dev/null"); exec @ARGV; exit 127 }
      $SIG{ALRM} = sub { kill "TERM", -$pid; select(undef, undef, undef, 0.5); kill "KILL", -$pid; waitpid($pid, 0); exit 124 };
      alarm $t; waitpid($pid, 0); my $s = $?; alarm 0;
      kill "KILL", -$pid; exit($s & 127 ? 128 + ($s & 127) : $s >> 8)
    ' "$TMO" bash "$(tpath "$2")" >"$WORK/out.log" 2>&1)
  else
    (cd "$1" && bash "$(tpath "$2")" </dev/null >"$WORK/out.log" 2>&1)
  fi
}

START="$(date +%s)"
RUN=0; FAILED=""; FLAKY=""; TIMED=""
for t in $TESTS; do
  RUN=$((RUN+1))
  run_test "$REPO" "$t"; rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ]; then
      FAILED="$FAILED $t"; TIMED="$TIMED $t"
    elif run_test "$REPO" "$t"; then
      FLAKY="$FLAKY $t"
    else
      FAILED="$FAILED $t"
    fi
  fi
done

cache_get() {  # cache_get <test> -> pass|fail|missing|"" (unknown)
  [ -n "$CFILE" ] && [ -f "$CFILE" ] || return 0
  awk -v k="$1" 'index($0, k " ") == 1 { v = substr($0, length(k) + 2) } END { if (v != "") print v }' "$CFILE"
}

PRE=""; NEW=""
for t in $FAILED; do
  v="$(cache_get "$t")"; NOCACHE=no
  if [ -z "$v" ]; then
    if [ -z "$BASE_TMP" ]; then
      BASE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/squad-suite-base.XXXXXX")" || squad_fail 20 "cannot create a temp directory"
      (cd "$REPO" && git archive "$BASE_SHA") 2>/dev/null | tar -x -C "$BASE_TMP" 2>/dev/null \
        || squad_fail 20 "git archive of $BASE_SHA failed"
      # a test that reads its repo (git log, rev-parse) must see one, as in a checkout
      # (plumbing: a throwaway commit in the temp export, never the vault)
      (cd "$BASE_TMP" && git init -q && git add -A \
        && export GIT_AUTHOR_NAME=squad GIT_AUTHOR_EMAIL=squad@localhost GIT_COMMITTER_NAME=squad GIT_COMMITTER_EMAIL=squad@localhost \
        && git update-ref HEAD "$(git write-tree | xargs git commit-tree -m base)") >/dev/null 2>&1 \
        || squad_fail 20 "cannot initialise the base export as a git repository"
    fi
    if [ ! -f "$BASE_TMP/$(tpath "$t")" ]; then v=missing
    elif run_test "$BASE_TMP" "$t"; then v=pass
    else
      run_test "$BASE_TMP" "$t"; brc=$?  # one retry: never cache a transient fail
      if [ "$brc" -eq 0 ]; then v=pass
      else
        v=fail
        [ "$brc" -eq 124 ] && NOCACHE=yes  # a base timeout depends on --timeout: do not cache it
      fi
    fi
    [ -n "$CFILE" ] && [ "$NOCACHE" != yes ] && printf '%s %s\n' "$t" "$v" >>"$CFILE" 2>/dev/null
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
squad_emit NARROWED "$NARROWED"
squad_emit UNMATCHED_CHANGED "$UNMATCHED"
squad_emit TIMED_OUT "$(csv "$TIMED")"
squad_emit DURATION_S "$((END-START))"
squad_emit OUTCOME unchanged
squad_emit CHANGED no
exit 0
