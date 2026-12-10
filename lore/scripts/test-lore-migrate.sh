#!/usr/bin/env bash
# Tests `lore migrate okf` and the OKF_MIGRATE key of `lore check` (#656). Plain bash 3.2; fixture vault in a temp dir.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-migrate
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
export SECOND_BRAIN_PATH="$TMPROOT/no-default-vault"  # never the real vault
LORE="$REPO_ROOT/lore/hooks/lore"
COMMON="$REPO_ROOT/lore/hooks/lore-common.sh"
gat() { ( . "$COMMON"; lore_generated_at "$1" ); }
V="$TMPROOT/vault"
git init -q -b main "$V"; mkdir -p "$V/projects/p" "$V/projects/q" "$V/preferences"
S="$V/projects/p/status.md"; D="$V/projects/p/decisions.md"; G="$V/projects/p/golden.md"
printf -- '---\nproject: p\n---\n# Status\n\nLast updated: 2026-11-01 09:00 by seed\n\nbody\n' > "$S"
printf -- '---\nproject: a\nx-lore-project: b\ntitle: T\n---\n# Decisions\n' > "$D"
printf -- '---\ntype: Custom\nproject: p\n---\n# Dec\n' > "$V/projects/q/decisions.md"
printf -- '---\ntitle: dev\n---\n# Dev\n' > "$V/preferences/development.md"
git -C "$V" add -A && git -C "$V" commit -qm init
# golden.md: no frontmatter and no commit of its own.
printf '# Golden\n\nno block\n' > "$G"

run() { OUT="$(bash "$LORE" migrate okf --vault "$V" "$@" 2>"$TMPROOT/err")"; RC=$?; }
snap() { (cd "$V" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs cat | cksum; git rev-parse HEAD); }

# 1. dry run: byte-identical vault, PLAN lines.
BEFORE="$(snap)"
run
check "dry run exit 0" 0 "$RC"
check "dry run writes nothing" "$BEFORE" "$(snap)"
case "$OUT" in *"OUTCOME=unchanged"*"CHANGED=no"*) ok "dry run unchanged/no" ;; *) bad "dry run outcome ($OUT)" ;; esac
case "$OUT" in *"PLAN=projects/p/status.md|add-type Project Status"*) ok "PLAN add-type" ;; *) bad "PLAN add-type ($OUT)" ;; esac
case "$OUT" in *"PLAN=projects/p/status.md|add-generated 2026-11-01T09:00:00"*) ok "PLAN add-generated from Last updated" ;; *) bad "PLAN add-generated ($OUT)" ;; esac
case "$OUT" in *"PLAN=projects/p/status.md|rename-key project"*) ok "PLAN rename-key" ;; *) bad "PLAN rename-key" ;; esac
case "$OUT" in *"PLAN=projects/p/status.md|drop-line Last updated"*) ok "PLAN drop-line" ;; *) bad "PLAN drop-line" ;; esac
case "$OUT" in *"PLAN=projects/p/decisions.md|drop-key project"*) ok "PLAN drop-key" ;; *) bad "PLAN drop-key" ;; esac
case "$OUT" in *"PLAN=projects/p/golden.md|add-frontmatter"*) ok "PLAN add-frontmatter" ;; *) bad "PLAN add-frontmatter" ;; esac

# 2. check prints OKF_MIGRATE once on the unmigrated vault.
CK="$(bash "$LORE" check check --all --vault "$V" 2>&1)"
check "OKF_MIGRATE once" 1 "$(printf '%s\n' "$CK" | grep -c '^OKF_MIGRATE=lore migrate okf$')"
case "$(printf '%s\n' "$CK" | bash "$LORE" check render 2>&1)" in *'run `lore migrate okf` to add the OKF keys'*) ok "render hint" ;; *) bad "render hint" ;; esac

# 3. apply.
AT_BEFORE="$(gat "$S")"
run --apply
check "apply exit 0" 0 "$RC"
case "$OUT" in *"OUTCOME=applied"*"CHANGED=yes"*) ok "apply applied/yes" ;; *) bad "apply outcome ($OUT)" ;; esac
check "status type" "type: Project Status" "$(sed -n 2p "$S")"
check "status x-lore-project" 1 "$(grep -c '^x-lore-project: p$' "$S")"
check "status no project:" 0 "$(grep -c '^project:' "$S")"
check "status no Last updated" 0 "$(grep -c '^Last updated:' "$S")"
check "generated.at equals old instant" "$AT_BEFORE" "$(gat "$S")"
check "instant is 09:00 on 2026-11-01" "2026-11-01T09:00:00" "$(gat "$S" | cut -c1-19)"
check "custom type kept" 1 "$(grep -c '^type: Custom$' "$V/projects/q/decisions.md")"
check "custom: single type" 1 "$(grep -c '^type:' "$V/projects/q/decisions.md")"
check "both keys: x-lore-project b kept" 1 "$(grep -c '^x-lore-project: b$' "$D")"
check "both keys: project dropped" 0 "$(grep -c '^project:' "$D")"
check "golden gains type" 1 "$(grep -c '^type: Golden Set$' "$G")"
check "golden generated from mtime" 1 "$(grep -c "^generated: {by: \"lore/.*\", at: \"$(date +%Y)-" "$G")"
check "golden body kept" 1 "$(grep -c '^no block$' "$G")"
check "preferences type" 1 "$(grep -c '^type: Preferences$' "$V/preferences/development.md")"
check "no verified written" 0 "$(cat "$S" "$D" "$G" "$V/preferences/development.md" | grep -c '^verified')"
check "generated after existing keys" "generated" "$(sed -n 4p "$V/preferences/development.md" | cut -d: -f1)"
check "tracked files committed" "" "$(git -C "$V" status --porcelain -- projects/p/status.md projects/p/decisions.md projects/q preferences)"
CK="$(bash "$LORE" check check --all --vault "$V" 2>&1)"
check "no OKF_TYPE_MISSING" 0 "$(printf '%s\n' "$CK" | grep -c '^OKF_TYPE_MISSING')"
check "no OKF_KEY_UNPREFIXED" 0 "$(printf '%s\n' "$CK" | grep -c '^OKF_KEY_UNPREFIXED')"
check "no OKF_MIGRATE after" 0 "$(printf '%s\n' "$CK" | grep -c '^OKF_MIGRATE')"

# 4. second apply: nothing to do.
run --apply
check "second apply exit 0" 0 "$RC"
check "second apply no PLAN" 0 "$(printf '%s\n' "$OUT" | grep -c '^PLAN=')"
case "$OUT" in *"CHANGED=no"*) ok "second apply CHANGED=no" ;; *) bad "second apply CHANGED ($OUT)" ;; esac

# 5. malformed frontmatter: skipped, byte-identical, rest migrated.
V2="$TMPROOT/vault2"
git init -q -b main "$V2"; mkdir -p "$V2/projects/p"
printf -- '---\ntitle: a\ntitle: b\n---\n# D\n' > "$V2/projects/p/decisions.md"
printf -- '---\nproject: p\n---\n# S\n' > "$V2/projects/p/status.md"
git -C "$V2" add -A && git -C "$V2" commit -qm init
cp "$V2/projects/p/decisions.md" "$TMPROOT/dec.before"
OUT="$(bash "$LORE" migrate okf --apply --vault "$V2" 2>"$TMPROOT/err")"; RC=$?
check "malformed: exit 0" 0 "$RC"
check "malformed: file byte-identical" 0 "$(cmp -s "$TMPROOT/dec.before" "$V2/projects/p/decisions.md"; echo $?)"
case "$OUT" in *"PLAN=projects/p/decisions.md|skip malformed-frontmatter"*) ok "malformed: skip PLAN" ;; *) bad "malformed: skip PLAN ($OUT)" ;; esac
case "$(cat "$TMPROOT/err")" in *projects/p/decisions.md*) ok "malformed: stderr names file" ;; *) bad "malformed: stderr" ;; esac
check "malformed: other file migrated" 1 "$(grep -c '^type: Project Status$' "$V2/projects/p/status.md")"

# 6. usage and no-vault exits.
bash "$LORE" migrate nope >/dev/null 2>&1; check "unknown target exit 2" 2 "$?"
bash "$LORE" migrate okf --vault "$TMPROOT/none" >/dev/null 2>&1; check "no vault exit 10" 10 "$?"
mkdir -p "$TMPROOT/plain"; bash "$LORE" migrate okf --vault "$TMPROOT/plain" >/dev/null 2>&1; check "not a repo exit 10" 10 "$?"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
