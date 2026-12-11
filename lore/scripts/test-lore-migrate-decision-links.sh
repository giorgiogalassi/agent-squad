#!/usr/bin/env bash
# Tests `lore migrate decision-links` and the link checks of decisions-lint.sh (#718). Plain bash 3.2; fixture vault in a temp dir.
set -u
for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-migrate-decision-links
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
export SECOND_BRAIN_PATH="$TMPROOT/no-default-vault"  # never the real vault
LORE="$REPO_ROOT/lore/hooks/lore"; LINT="$REPO_ROOT/lore/hooks/decisions-lint.sh"
V="$TMPROOT/vault"
git init -q -b main "$V"
mkdir -p "$V/projects/hive" "$V/projects/dinova" "$V/projects/secret"
# hive: the marker title differs from the heading (no entry matches).
printf '# Decisions\n\n## [2026-12-09] Old rule\nbody\n\n## [2026-12-09] New rule\nSupersedes: [2026-12-09] Old rule renamed\nbody\n' > "$V/projects/hive/decisions.md"
# dinova: two same-day, same-title entries in the archive; a later entry names that title.
cat > "$V/projects/dinova/decisions.md" <<'DEC'
# Decisions

## [2026-10-28] Admin store v2
Supersedes: [2026-10-22] Admin store (all of it)
body
DEC
cat > "$V/projects/dinova/decisions-archive.md" <<'DEC'
# Decisions archive

## [2026-10-01] Retired thing
Superseded by: [2026-11-02] retired: kept by memory
old

## [2026-10-22] Admin store
Superseded by: [2026-10-22] Admin store
first

## [2026-10-22] Admin store
Superseded by: [2026-10-28] Admin store v2
Supersedes: [2026-10-22] Admin store
second
DEC
printf '## [2026-01-01] Local A\nbody\n\n## [2026-01-02] Local B\nSupersedes: [2026-01-01] Local A\nbody\n' > "$V/projects/secret/decisions.md"
echo 'projects/secret/' >> "$V/.git/info/exclude"
git -C "$V" add -A && git -C "$V" commit -qm init
run() { OUT="$(bash "$LORE" migrate decision-links --vault "$V" "$@" 2>"$TMPROOT/err")"; RC=$?; }
key() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }

# 1. dry run: counts, report, nothing written.
run
check "dry exit 0" 0 "$RC"; check "dry OUTCOME" dry-run "$(key OUTCOME)"
check "dry tree clean" "" "$(git -C "$V" status --porcelain)"
check "hive: title differs -> UNRESOLVED" 1 "$(key UNRESOLVED)"
check "dinova: duplicate title resolved to the chain head" 0 "$(key AMBIGUOUS)"
case "$OUT" in *"REPORT=UNRESOLVED projects/hive/decisions.md:7"*) ok "unresolved names file:line" ;; *) bad "unresolved report ($OUT)" ;; esac
check "retired marker is neither converted nor unresolved" 5 "$(key CONVERTED)"

# 2. apply refuses while UNRESOLVED remains.
run --apply
check "apply refuses with UNRESOLVED" 10 "$RC"
check "refused apply writes nothing" "" "$(git -C "$V" status --porcelain)"

# 3. fix the hive marker (vault content), then apply.
sed 's/Old rule renamed/Old rule/' "$V/projects/hive/decisions.md" > "$TMPROOT/h" && cat "$TMPROOT/h" > "$V/projects/hive/decisions.md"
git -C "$V" commit -qam fixhive; HEAD0="$(git -C "$V" rev-parse HEAD)"
run --apply
check "apply exit 0" 0 "$RC"; check "apply OUTCOME" applied "$(key OUTCOME)"
check "apply is one commit" 1 "$(git -C "$V" rev-list --count "$HEAD0"..HEAD)"
check "commit message" "[lore] migrate decision-links" "$(git -C "$V" log -1 --format=%s)"
check "ID under the heading" '<a id="d-2026-12-09-new-rule"></a>' "$(sed -n 9p "$V/projects/hive/decisions.md")"
check "marker is a link, text unchanged" 'Supersedes: [[2026-12-09] Old rule](/projects/hive/decisions.md#d-2026-12-09-old-rule)' "$(sed -n 10p "$V/projects/hive/decisions.md")"
check "back-link added" 'Superseded by: [[2026-12-09] New rule](/projects/hive/decisions.md#d-2026-12-09-new-rule)' "$(sed -n 5p "$V/projects/hive/decisions.md")"
check "same-title clash gets -2" 1 "$(grep -c 'id="d-2026-10-22-admin-store-2"' "$V/projects/dinova/decisions-archive.md")"
check "scope note kept after the link" 'Supersedes: [[2026-10-22] Admin store](/projects/dinova/decisions-archive.md#d-2026-10-22-admin-store-2) (all of it)' "$(grep '^Supersedes: .*Admin store' "$V/projects/dinova/decisions.md")"
check "retired marker untouched" 'Superseded by: [2026-11-02] retired: kept by memory' "$(grep '^Superseded by: .*retired' "$V/projects/dinova/decisions-archive.md")"
check "local-only project converted in place" 1 "$(grep -c '^Supersedes: \[\[2026-01-01\] Local A\](/projects/secret/decisions.md#d-2026-01-01-local-a)' "$V/projects/secret/decisions.md")"
check "local-only project not committed" "" "$(git -C "$V" ls-files projects/secret)"

# 4. lint is clean on the converted vault; idempotent.
for p in hive dinova; do
  check "lint clean: $p" "" "$(bash "$LINT" check "$V/projects/$p/decisions.md" | grep -E 'DECISIONS_(LINK|MARKER|MISSING)')"
done
run; check "second dry run converts nothing" "0 0" "$(key CONVERTED) $(key IDS)"
run --apply; check "second apply unchanged" unchanged "$(key OUTCOME)"

# 5. link findings on fixtures.
L="$TMPROOT/l/projects/lk"; mkdir -p "$L"
cat > "$L/decisions.md" <<'DEC'
# Decisions

## [2026-10-01] One
<a id="d-2026-10-01-one"></a>
Superseded by: [[2026-10-02] Two](/projects/lk/decisions.md#d-2026-10-02-two)

## [2026-10-02] Two
<a id="d-2026-10-02-two"></a>
Supersedes: [[2026-10-01] One](/projects/lk/decisions.md#d-2026-10-01-one)

## [2026-10-03] Three
<a id="d-2026-10-03-three"></a>
Supersedes: [[2026-10-02] Two](/projects/lk/decisions.md#d-2026-10-02-two)

## [2026-10-04] Four
<a id="d-2026-10-04-four"></a>
Supersedes: [[2026-10-03] Three](/projects/lk/decisions.md#d-2026-10-03-gone)
DEC
r="$(bash "$LINT" check "$L/decisions.md" | grep '^DECISIONS_LINK')"
check "unresolved anchor reported" "DECISIONS_LINK_UNRESOLVED=decisions.md:17" "$(printf '%s\n' "$r" | grep UNRESOLVED)"
check "one-way link reported" "DECISIONS_LINK_ONE_WAY=decisions.md:13" "$(printf '%s\n' "$r" | grep ONE_WAY)"
bash "$LINT" fix "$L/decisions.md" >/dev/null
check "fix adds the missing back-link" 'Superseded by: [[2026-10-03] Three](/projects/lk/decisions.md#d-2026-10-03-three)' "$(sed -n 9p "$L/decisions.md")"
check "fix leaves the unresolved link" 1 "$(bash "$LINT" check "$L/decisions.md" | grep -c LINK_UNRESOLVED)"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
