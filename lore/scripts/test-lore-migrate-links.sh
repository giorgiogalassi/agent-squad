#!/usr/bin/env bash
# Tests `lore migrate links` (#683). Plain bash 3.2; fixture vault in a temp dir; gh is a shim, never the real one.
set -u
for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-migrate-links
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
export SECOND_BRAIN_PATH="$TMPROOT/no-default-vault"  # never the real vault
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMPROOT/vault"
git init -q -b main "$V"
mkdir -p "$V/projects/a" "$V/projects/b" "$V/projects/other" "$V/a" "$V/b"
echo s > "$V/projects/b/status.md"; echo n > "$V/notes.md"; echo x > "$V/projects/other/x.md"
echo u > "$V/a/uniq.md"; echo d1 > "$V/a/dup.md"; echo d2 > "$V/b/Dup.md"; echo "z" > "$V/Case Name.md"
printf '%s\n' \
  '[[projects/b/status]]' \
  '[[notes|Notes]]' \
  '| [[projects/b/status\|b]] |' \
  '[[../other/x|X]]' \
  '[[UNIQ]]' \
  '[[Dup]] and [[nothing]]' \
  '[[notes#h]] [[pic.png]] [[Case Name]]' \
  '`[[p]]` and ![[img]]' \
  '```' '[[p]]' '```' \
  '[done](/notes.md) tail' > "$V/projects/a/y.md"
printf 'no newline [[notes]]' > "$V/a/nonl.md"
git -C "$V" add -A && git -C "$V" commit -qm init

run() { OUT="$(bash "$LORE" migrate links --vault "$V" "$@" 2>"$TMPROOT/err")"; RC=$?; }
key() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }
Y="$V/projects/a/y.md"

# 1. dry run: nothing written, counts, report lines.
run
check "dry exit 0" 0 "$RC"
check "dry git status clean" "" "$(git -C "$V" status --porcelain)"
check "dry OUTCOME" dry-run "$(key OUTCOME)"; check "dry CHANGED" no "$(key CHANGED)"
check "CONVERTED" 6 "$(key CONVERTED)"; check "UNRESOLVED" 1 "$(key UNRESOLVED)"
check "AMBIGUOUS" 1 "$(key AMBIGUOUS)"; check "EMBEDS" 1 "$(key EMBEDS)"
check "SKIPPED_CODE" 2 "$(key SKIPPED_CODE)"; check "ANCHORED" 1 "$(key ANCHORED)"
check "NONMD" 1 "$(key NONMD)"; check "SPACED" 1 "$(key SPACED)"
case "$OUT" in *"REPORT=AMBIGUOUS projects/a/y.md:6 [[Dup]]"*) ok "report names file:line" ;; *) bad "report ($OUT)" ;; esac
case "$OUT" in *"REPORT=UNRESOLVED projects/a/y.md:6 [[nothing]]"*) ok "report unresolved" ;; *) bad "report unresolved" ;; esac

# 2. apply.
BEFORE_Y="$(cat "$Y")"; HEAD0="$(git -C "$V" rev-parse HEAD)"
run --apply
check "apply exit 0" 0 "$RC"; check "apply OUTCOME" applied "$(key OUTCOME)"; check "apply CHANGED" yes "$(key CHANGED)"
check "one commit" 1 "$(git -C "$V" rev-list --count "$HEAD0"..HEAD)"
check "commit message" "[lore] migrate links" "$(git -C "$V" log -1 --format=%s)"
check "tree clean after apply" "" "$(git -C "$V" status --porcelain)"
check "[[p]]" '[projects/b/status](/projects/b/status.md)' "$(sed -n 1p "$Y")"
check "[[p|t]] at root" '[Notes](/notes.md)' "$(sed -n 2p "$Y")"
check "table-escaped" '| [b](/projects/b/status.md) |' "$(sed -n 3p "$Y")"
check "sibling ../" '[X](/projects/other/x.md)' "$(sed -n 4p "$Y")"
check "case-insensitive basename" '[UNIQ](/a/uniq.md)' "$(sed -n 5p "$Y")"
check "ambiguous and unresolved unchanged" '[[Dup]] and [[nothing]]' "$(sed -n 6p "$Y")"
check "anchor, non-md kept; spaced left" '[[notes#h]] [[pic.png]] [[Case Name]]' "$(sed -n 7p "$Y")"
check "inline code and embed untouched" '`[[p]]` and ![[img]]' "$(sed -n 8p "$Y")"
check "fenced code untouched" '[[p]]' "$(sed -n 10p "$Y")"
check "existing CommonMark untouched" '[done](/notes.md) tail' "$(sed -n 12p "$Y")"
check "missing final newline kept" 'no newline [notes](/notes.md)' "$(cat "$V/a/nonl.md")"
check "no trailing newline added" 0 "$(tail -c1 "$V/a/nonl.md" | wc -l | tr -d ' ')"

# 3. idempotent.
run
check "second dry run CONVERTED=0" 0 "$(key CONVERTED)"
run --apply
check "second apply unchanged" unchanged "$(key OUTCOME)"
check "second apply no new commit" 1 "$(git -C "$V" rev-list --count "$HEAD0"..HEAD)"

# 3b. wrong-case targets resolve to the real file name (a case-insensitive FS makes [ -f ] succeed on them).
V2="$TMPROOT/vault2"; git init -q -b main "$V2"; mkdir -p "$V2/a"
echo n > "$V2/notes.md"; echo z > "$V2/a/z.md"; printf '[[NOTES]] [[a/Z]] [[A/z]]\n' > "$V2/-c.md"
git -C "$V2" add -A; git -C "$V2" commit -qm init
OUT="$(bash "$LORE" migrate links --vault "$V2" --apply 2>"$TMPROOT/err")"; RC=$?
check "case: apply exit 0" 0 "$RC"
# Path targets in the wrong case resolve only where [ -f ] ignores case (macOS
# default); on a case-sensitive FS (Linux CI) they stay unconverted, as unresolved.
if [ -f "$V2/A/Z.md" ]; then
  check "case: real-case targets, dash-named file" '[NOTES](/notes.md) [a/Z](/a/z.md) [A/z](/a/z.md)' "$(cat "$V2/-c.md")"
else
  check "case: real-case targets, dash-named file (case-sensitive FS)" '[NOTES](/notes.md) [[a/Z]] [[A/z]]' "$(cat "$V2/-c.md")"
fi

# 4. usage and a non-git vault.
OUT="$(bash "$LORE" migrate links --bogus 2>&1)"; RC=$?; check "usage exit 2" 2 "$RC"
OUT="$(bash "$LORE" migrate links --vault "$TMPROOT/none" 2>&1)"; RC=$?; check "no vault exit 10" 10 "$RC"

# 5. open work blocks --apply.
printf 'again [[notes]]\n' > "$V/again.md"; git -C "$V" add -A; git -C "$V" commit -qm again
git -C "$V" worktree add -q -b lore/other-2026-12-08 "$TMPROOT/wt-other" 2>/dev/null
run --apply
check "other lore worktree exit 10" 10 "$RC"
case "$(cat "$TMPROOT/err") $OUT" in *wt-other*lore/other-2026-12-08*|*lore/other-2026-12-08*wt-other*) ok "blocker named" ;; *) bad "blocker named ($OUT)" ;; esac
check "blocked: file untouched" 'again [[notes]]' "$(cat "$V/again.md")"
check "blocked: no commit" "again" "$(git -C "$V" log -1 --format=%s)"
run
check "dry run is not blocked" 0 "$RC"
git -C "$V" worktree remove --force "$TMPROOT/wt-other"; git -C "$V" branch -q -D lore/other-2026-12-08

# 6. PR mode: gh shim.
mkdir -p "$TMPROOT/bin"
cat > "$TMPROOT/bin/gh" <<'SH'
#!/bin/sh
echo "$@" >> "$GH_LOG"
[ "${GH_FAIL:-0}" = 1 ] && { echo "gh: boom" >&2; exit 1; }
printf '%s\n' "${GH_PRS:-}"
SH
chmod +x "$TMPROOT/bin/gh"
export GH_LOG="$TMPROOT/gh.log"; : > "$GH_LOG"
printf '{"vault_main":"pr"}\n' > "$V/lore-config.json"; git -C "$V" add -A; git -C "$V" commit -qm cfg
OLDPATH="$PATH"; export PATH="$TMPROOT/bin:$PATH"
run
check "dry run in PR mode never calls gh" "" "$(cat "$GH_LOG")"
GH_FAIL=1 run --apply
check "gh failure exit 20" 20 "$RC"; check "gh failure leaves file" 'again [[notes]]' "$(cat "$V/again.md")"
GH_PRS="lore/agent-squad-2026-12-08" run --apply
check "open vault PR exit 10" 10 "$RC"
case "$(cat "$TMPROOT/err") $OUT" in *lore/agent-squad-2026-12-08*) ok "PR named" ;; *) bad "PR named" ;; esac
case "$(cat "$GH_LOG")" in *"pr list"*"--state open"*"headRefName"*) ok "gh pr list args" ;; *) bad "gh args ($(cat "$GH_LOG"))" ;; esac
PATH="$OLDPATH"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
