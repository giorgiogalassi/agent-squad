#!/usr/bin/env bash
# Tests lore/hooks/lore-status-seed.sh (#465): /seed's status.md is dated and
# agrees with the INDEX row; an existing status.md is untouched. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-status-seed
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
lacks() { case "$3" in *"$2"*) bad "$1 (unexpected [$2] in [$3])" ;; *) ok "$1" ;; esac; }

export SQUAD_INCIDENTS=off
mkdir -p "$TMPROOT/hooks"
mkdir -p "$TMPROOT/hooks/" "$TMPROOT/hooks/../core/hooks"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/squad-incidents.sh "$TMPROOT/hooks/"; test_lore_stub "$TMPROOT/hooks"
mkdir -p "$TMPROOT/lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-common.sh} "$TMPROOT/hooks/../core/hooks"
SS="$TMPROOT/lore/hooks/lore-status-seed.sh"
VC="$TMPROOT/lore/hooks/vault-check.sh"
V="$TMPROOT/v"; mkdir -p "$V"
TODAY="$(date '+%Y-%m-%d')"
printf '# Second Brain\n\n## Projects\n\n| Project | Status | Last updated |\n|---------|--------|--------------|\n| [p](/projects/p/status.md) | active | %s |\n' "$TODAY" > "$V/INDEX.md"
printf '# Decisions -- p\n' > "$TMPROOT/dec.md"
mkdir -p "$V/projects/p"; cp "$TMPROOT/dec.md" "$V/projects/p/decisions.md"

out="$(bash "$SS" --vault "$V" --project p --goal "Reservation app for restaurants")"
has "new status: applied" "OUTCOME=applied" "$out"
S="$V/projects/p/status.md"
check "no Last updated line" "0" "$(grep -c '^Last updated:' "$S")"
. "$TMPROOT/lore/hooks/lore-common.sh"
check "generated.at is today" "1" "$(lore_generated_at "$S" | grep -c "^${TODAY}T")"
check "generated local date is today" "$TODAY" "$(lore_generated_local "$S" | cut -c1-10)"
check "goal filled" "Reservation app for restaurants" "$(awk '/^## Goal/{getline; print; exit}' "$S")"

vc="$(bash "$VC" check --vault "$V" --project p 2>&1)"
lacks "no INDEX row date finding" "INDEX_ROW" "$vc"
# An INDEX row older than generated.at trips the finding.
sed 's/| [0-9-]* |$/| 2000-01-01 |/' "$V/INDEX.md" > "$V/INDEX.tmp" && mv "$V/INDEX.tmp" "$V/INDEX.md"
has "old INDEX row trips INDEX_ROW_BEHIND" "INDEX_ROW_BEHIND" "$(bash "$VC" check --vault "$V" --project p 2>&1)"
rm "$V/projects/p/status.md"; bash "$SS" --vault "$V" --project p >/dev/null
S="$V/projects/p/status.md"

# Re-seed: untouched.
sum="$(cksum < "$S")"
out="$(bash "$SS" --vault "$V" --project p --goal "other")"
has "existing: unchanged" "OUTCOME=unchanged" "$out"
check "existing status.md untouched" "$sum" "$(cksum < "$S")"

# No goal / multi-line goal.
out="$(bash "$SS" --vault "$V" --project q --goal "$(printf 'a\nb')")"
check "multi-line goal joined" "a b" "$(awk '/^## Goal/{getline; print; exit}' "$V/projects/q/status.md")"
bash "$SS" --vault "$V" --project r >/dev/null
check "no goal placeholder" "—" "$(awk '/^## Goal/{getline; print; exit}' "$V/projects/r/status.md")"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
