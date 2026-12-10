#!/usr/bin/env bash
# Tests that every reader of a status.md update time goes through lore_generated_at (#654):
# paired fixtures, one migrated (frontmatter `generated.at`) and one unmigrated (body
# `Last updated:` line) with the same instant, must give the same results for vault-check
# (STATUS_STALE, STATUS_CHECKPOINT_NEWER, INDEX_ROW_BEHIND, --fix), the checkpoint staleness
# rule and the INDEX sync. Writers (status-seed, rebuild, fold) write no `Last updated:`
# line. The INDEX row writers keep the index frontmatter byte-identical (P6).
# Plain bash 3.2; fixtures in a temp dir; claude is a fake.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MK="$REPO_ROOT/scripts/fixtures/make-fixture.sh"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-generated-readers
FIXROOTS=""
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
lacks() { case "$3" in *"$2"*) bad "$1 (found [$2] in [$3])" ;; *) ok "$1" ;; esac; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
mkdir -p "$TMPROOT/hooks" "$TMPROOT/core/hooks" "$TMPROOT/lore/hooks" "$TMPROOT/fakebin"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/squad-incidents.sh "$TMPROOT/hooks/"; test_lore_stub "$TMPROOT/hooks"
cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-run.sh,squad-lore,squad-common.sh} "$TMPROOT/core/hooks/"
VC="$TMPROOT/lore/hooks/vault-check.sh"
SUT="$TMPROOT/lore/hooks/lore-checkpoint.sh"
. "$TMPROOT/lore/hooks/lore-common.sh"

ago() { date -v-"$1"d "+%Y-%m-%d %H:%M" 2>/dev/null || date -d "$1 days ago" "+%Y-%m-%d %H:%M"; }
future() { date -v+"$1"d "+%Y-%m-%d %H:%M" 2>/dev/null || date -d "$1 days" "+%Y-%m-%d %H:%M"; }
# rfc <YYYY-MM-DD HH:MM>: the same instant as RFC 3339 with the local offset.
rfc() { local f="$TMPROOT/rfc.tmp"; printf 'Last updated: %s by x\n' "$1" > "$f"; lore_generated_at "$f"; }
# status_old|status_new <file> <YYYY-MM-DD HH:MM> [checkpoint line]: unmigrated / migrated fixture.
status_old() { printf -- '---\ntitle: s\n---\n# Status\nLast updated: %s by x\n\n## Goal\ng\n\n## Last checkpoint\n%s\n\n## Context refs\n' "$2" "${3:-}" > "$1"; }
status_new() { printf -- '---\ntype: Project Status\ngenerated: {by: "lore/1", at: "%s"}\ntitle: s\n---\n# Status\n\n## Goal\ng\n\n## Last checkpoint\n%s\n\n## Context refs\n' "$(rfc "$2")" "${3:-}" > "$1"; }

# --- 1. vault-check: STATUS_STALE, STATUS_CHECKPOINT_NEWER, INDEX_ROW_BEHIND, --fix ----------
export VAULT_CHECK_NOW="2026-10-26 12:00"
mkvault() {  # mkvault <dir> <status writer> <status date> <checkpoint line> <index row date>
  local v="$1"; mkdir -p "$v/projects/p/.squad"
  printf -- '---\nx-test: 1\n---\n# I\n\nName: p\nStatus: [p](/projects/p/status.md)\n\n## Projects\n\n| Project | Status | Last updated |\n|---------|--------|--------------|\n| [p](/projects/p/status.md) | active | %s |\n' "$5" > "$v/INDEX.md"
  "$2" "$v/projects/p/status.md" "$3" "$4"
  printf -- '---\ntitle: d\n---\n\n## [2026-10-20] First\nbody\n' > "$v/projects/p/decisions.md"
  printf 'x\n' > "$v/CLAUDE.md"
}
for kind in old new; do
  V="$TMPROOT/vc-$kind"
  mkvault "$V" "status_$kind" "2026-10-18 09:00" "[2026-10-19 09:00] later" "2026-10-01"
  out="$(bash "$VC" check --vault "$V" --project p 2>&1)"
  has "$kind: STATUS_STALE with the date" "STATUS_STALE=2026-10-18" "$out"
  has "$kind: STATUS_CHECKPOINT_NEWER" "STATUS_CHECKPOINT_NEWER=2026-10-19 09:00 > 2026-10-18 09:00" "$out"
  has "$kind: INDEX_ROW_BEHIND" "INDEX_ROW_BEHIND=2026-10-01 < 2026-10-18" "$out"
  lacks "$kind: finding text names no Last updated" "Last updated" "$(printf '%s' "$out" | bash "$VC" render)"
  fixed="$(bash "$VC" check --fix --vault "$V" --project p 2>&1)"
  has "$kind: --fix sets the row date" "| active | 2026-10-18 |" "$(cat "$V/INDEX.md")"
  check "$kind: --fix keeps the index frontmatter" "---
x-test: 1
---" "$(sed -n '1,3p' "$V/INDEX.md")"
  V="$TMPROOT/vcok-$kind"
  mkvault "$V" "status_$kind" "2026-10-26 09:00" "[2026-10-26 08:00] earlier" "2026-10-26"
  check "$kind: current status gives no findings" "" "$(bash "$VC" check --vault "$V" --project p 2>&1 | grep -E 'STATUS_|INDEX_')"
done
unset VAULT_CHECK_NOW

# --- 2. checkpoint staleness rule and INDEX sync -----------------------------------------
printf '#!/bin/sh\ncat > "%s"\nexit 1\n' "$TMPROOT/evidence" > "$TMPROOT/fakebin/claude"; chmod +x "$TMPROOT/fakebin/claude"
for kind in old new; do
  out="$("$MK" connected)"
  F_ROOT="$(printf '%s\n' "$out" | sed -n 's/^FIXTURE_ROOT=//p')"
  F_PROJECT="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"
  F_VAULT="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"
  FIXROOTS="$FIXROOTS $F_ROOT"
  STATUS="$F_VAULT/projects/fixture/status.md"
  git -C "$F_VAULT" init -q 2>/dev/null
  run_hook() { rm -f "$TMPROOT/evidence"; printf '{"cwd":"%s"}' "$F_PROJECT" | SECOND_BRAIN_PATH="$F_VAULT" PATH="$TMPROOT/fakebin:$PATH" bash "$SUT" >/dev/null 2>&1; sleep 1.5; }
  # Updated tomorrow: nothing moved since, so no model call.
  "status_$kind" "$STATUS" "$(future 1)"
  run_hook
  [ -f "$TMPROOT/evidence" ] && bad "$kind: nothing moved: no model call" || ok "$kind: nothing moved: no model call"
  # Updated two days ago: the fixture's commits are newer, so stale and rebuilt.
  "status_$kind" "$STATUS" "$(ago 2)"
  run_hook
  [ -f "$TMPROOT/evidence" ] && ok "$kind: commit after the update: model call" || bad "$kind: commit after the update: model call"
  has "$kind: evidence since the update date" "Git log since '$(ago 2 | cut -c1-10)" "$(cat "$TMPROOT/evidence" 2>/dev/null)"
done

# --- 3. INDEX sync takes the local date part of generated.at -----------------------------
out="$("$MK" connected)"
S_ROOT="$(printf '%s\n' "$out" | sed -n 's/^FIXTURE_ROOT=//p')"; S_PROJECT="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"
S_VAULT="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"; FIXROOTS="$FIXROOTS $S_ROOT"
git -C "$S_VAULT" init -q 2>/dev/null
status_new "$S_VAULT/projects/fixture/status.md" "$(future 1)" "[$(future 0)] cp"
printf -- '---\nx-test: 1\n---\n# I\n\nName: fixture\nStatus: [fixture](/projects/fixture/status.md)\n\n## Projects\n\n| Project | Status | Last updated |\n|---|---|---|\n| [fixture](/projects/fixture/status.md) | active | 2000-01-01 |\n' > "$S_VAULT/INDEX.md"
printf '{"cwd":"%s"}' "$S_PROJECT" | SECOND_BRAIN_PATH="$S_VAULT" PATH="$TMPROOT/fakebin:$PATH" bash "$SUT" >/dev/null 2>&1; sleep 1.5
has "INDEX sync: row takes the generated date" "| active | $(future 1 | cut -c1-10) |" "$(cat "$S_VAULT/INDEX.md")"
check "INDEX sync: frontmatter byte-identical" "---
x-test: 1
---" "$(sed -n '1,3p' "$S_VAULT/INDEX.md")"

# --- 4. P6: index_set_row and index_set_local_row keep the index frontmatter byte-identical ---
FMV="$TMPROOT/fmv"; mkdir -p "$FMV/projects/lp" "$FMV/projects/sp"; git -C "$FMV" init -q
printf 'projects/lp/\n' >> "$FMV/.git/info/exclude"; : > "$FMV/projects/lp/status.md"
printf '{"projects":{"/x":"lp"},"public":{"/x":"client-1"}}\n' > "$FMV/lore-config.local.json"
printf -- '---\ntitle: "I"\nx-test: 1\ntags: [a]\n---\n# I\n\n## Projects\n\n| Project | Status | Last updated |\n|---|---|---|\n| [[projects/sp/status\\|sp]] | active | 2000-01-01 |\n' > "$FMV/INDEX.md"
fm_of() { awk 'NR==1{print; next} {print} /^---$/{exit}' "$1" | cksum; }
FM0="$(fm_of "$FMV/INDEX.md")"
r="$( . "$VC"; index_set_row "$FMV/INDEX.md" sp active 2026-12-07 1 )"
check "index_set_row updated the row" "date" "$r"
check "index_set_row: frontmatter byte-identical" "$FM0" "$(fm_of "$FMV/INDEX.md")"
r="$( . "$VC"; index_set_row "$FMV/INDEX.md" newp active 2026-12-07 1 )"
check "index_set_row added a row" "added" "$r"
check "index_set_row add: frontmatter byte-identical" "$FM0" "$(fm_of "$FMV/INDEX.md")"
r="$( . "$VC"; index_set_local_row "$FMV/INDEX.md" lp 2026-12-07 "$FMV" )"
check "index_set_local_row added a row" "added" "$r"
check "index_set_local_row: frontmatter byte-identical" "$FM0" "$(fm_of "$FMV/INDEX.md")"
r="$( . "$VC"; index_set_local_row "$FMV/INDEX.md" lp 2026-12-08 "$FMV" )"
check "index_set_local_row updated the row" "date" "$r"
check "index_set_local_row update: frontmatter byte-identical" "$FM0" "$(fm_of "$FMV/INDEX.md")"

# --- 5. writers: no Last updated line, generated.at is read back --------------------------
WV="$TMPROOT/wv"; mkdir -p "$WV"; git -C "$WV" init -q
bash "$TMPROOT/lore/hooks/lore-status-seed.sh" --vault "$WV" --project p --goal g >/dev/null 2>&1
check "status-seed: no Last updated line" 0 "$(grep -c '^Last updated' "$WV/projects/p/status.md")"
has "status-seed: lore_generated_at prints generated.at" "T" "$(lore_generated_at "$WV/projects/p/status.md")"
check "status-seed: local date is today" "$(date +%Y-%m-%d)" "$(lore_generated_local "$WV/projects/p/status.md" | cut -c1-10)"

# --- 6. rebuild: a model that still writes the line leaves none, and the stamp moves ------
out="$("$MK" connected)"
R_ROOT="$(printf '%s\n' "$out" | sed -n 's/^FIXTURE_ROOT=//p')"; R_PROJECT="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"
R_VAULT="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"; FIXROOTS="$FIXROOTS $R_ROOT"
git -C "$R_VAULT" init -q 2>/dev/null
status_old "$R_VAULT/projects/fixture/status.md" "$(ago 9)"
cat > "$TMPROOT/fakebin/claude" <<'EOS'
#!/bin/sh
cat > /dev/null
printf -- '# Status\nLast updated: 2020-01-01 00:00 by claude-code\n\n## Goal\nrebuilt\n\n## Done\n\n## Next\n\n## Blocked\n\n## Last checkpoint\n\n## Context refs\n'
EOS
printf '{"cwd":"%s"}' "$R_PROJECT" | SECOND_BRAIN_PATH="$R_VAULT" PATH="$TMPROOT/fakebin:$PATH" bash "$SUT" >/dev/null 2>&1; sleep 1.5
RS="$R_VAULT/projects/fixture/status.md"
has "rebuild: model body used" "rebuilt" "$(cat "$RS")"
check "rebuild: no Last updated line" 0 "$(grep -c '^Last updated' "$RS")"
check "rebuild: generated local date is today" "$(date +%Y-%m-%d)" "$(lore_generated_local "$RS" | cut -c1-10)"

for r in $FIXROOTS; do rm -rf "$r"; done
echo "passed: $PASS failed: $FAIL"
[ "$FAIL" = 0 ]
