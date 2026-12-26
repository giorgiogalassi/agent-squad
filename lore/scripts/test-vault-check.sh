#!/usr/bin/env bash
# Tests lore/hooks/vault-check.sh and its SessionStart wiring (#333).
# Plain bash 3.2; every vault is a fixture, nothing touches ~/second-brain.
set -u
# The caller's session env must not steer the hooks under test (BSD sed has no \| so use -E).
for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
unset SECOND_BRAIN_PATH
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-vault-check
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
lacks() { case "$3" in *"$2"*) bad "$1 (unexpected [$2] in [$3])" ;; *) ok "$1" ;; esac; }

export SQUAD_INCIDENTS=off
export VAULT_CHECK_NOW="2026-10-26 12:00"
mkdir -p "$TMPROOT/hooks"
mkdir -p "$TMPROOT/hooks/" "$TMPROOT/hooks/../core/hooks"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/squad-incidents.sh "$TMPROOT/hooks/"; test_lore_stub "$TMPROOT/hooks"
mkdir -p "$TMPROOT/lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/squad-common.sh "$TMPROOT/hooks/../core/hooks/"
VC="$TMPROOT/lore/hooks/vault-check.sh"

# mkvault <dir>: clean vault with project "clean" (everything consistent).
mkwl() {
  local v="$1"
  mkdir -p "$v/projects/clean/.squad"
  printf '{"projects":{"/clean":"clean"}}\n' > "$v/lore-config.json"
  cat > "$v/INDEX.md" <<'IDX'
---
type: Index
---
# Index

## Active project

Name: clean
Status: [[projects/clean/status]]

## Projects

| Project | Status | Last updated |
|---------|--------|--------------|
| [[projects/clean/status\|clean]] | active | 2026-10-25 |

## Content

- x
IDX
  printf -- '---\ntype: Project Status\n---\n# Status\nLast updated: 2026-10-25 21:58 by claude-code\n\n## Goal\nx\n\n## Last checkpoint\n[2026-10-25 21:00] ok\n' > "$v/projects/clean/status.md"
  printf -- '---\ntitle: d\ntype: Decision Log\n---\n\n## [2026-10-20] First\nbody\n' > "$v/projects/clean/decisions.md"
  printf '[2026-10-25 10:00] [ralph] start — batch: [#1]\n[2026-10-25 10:30] [ralph] end — resolved: 1\n' > "$v/projects/clean/.squad/session.log"
  printf 'x\n' > "$v/CLAUDE.md"
}
# mkvault: the default fixture, INDEX.md in CommonMark links (no WIKILINK_LEFTOVER); mkwl keeps the wikilink form.
mkvault() { mkwl "$1"; sed -i.bak 's#\[\[projects/clean/status\\|clean\]\]#[clean](/projects/clean/status.md)#; s#\[\[projects/clean/status\]\]#[clean](/projects/clean/status.md)#' "$1/INDEX.md"; rm -f "$1/INDEX.md.bak"; }
mkcm() { mkvault "$1"; }

# ---- clean project: nothing at all
V1="$TMPROOT/v1"; mkcm "$V1"
out="$(bash "$VC" check --vault "$V1" --project clean)"
check "clean project: no findings" "" "$out"
check "clean project: render prints nothing" "" "$(printf '%s' "$out" | bash "$VC" render)"
check "clean project --vault-wide: no findings" "" "$(bash "$VC" check --vault "$V1" --project clean --vault-wide)"

# ---- drifted project
V2="$TMPROOT/v2"; mkvault "$V2"
P="$V2/projects/clean"
cat > "$P/decisions.md" <<'DEC'
---
title: d
---

- [2026-10-01] bullet one
- [2026-10-02] bullet two

## [2026-10-20] Old thing
Old body.

## [2026-10-24] New thing
New body.
Supersedes: [2026-10-20] Old thing
DEC
printf '# Status\nLast updated: 2026-10-10 09:00 by claude-code\n\n## Last checkpoint\n[2026-10-12 09:00] later\n' > "$P/status.md"
sed -i.bak 's/| active | 2026-10-25 |/| active | 2026-10-05 |/' "$V2/INDEX.md"; rm -f "$V2/INDEX.md.bak"
sed -i.bak 's/^Name: clean/Name: other/' "$V2/INDEX.md"; rm -f "$V2/INDEX.md.bak"
printf '[2026-10-21 11:55] [sidecar] start — branch: A\n[2026-10-21 12:00] [sidecar] start — branch: B\n[2026-10-26 11:00] [lore] start — live session today\n' > "$P/.squad/session.log"
out="$(bash "$VC" check --vault "$V2" --project clean)"
has "scope line first" "VAULT_SCOPE=clean" "$out"
has "bullets (decisions-lint)" "DECISIONS_BULLETS=2" "$out"
has "missing inverse (decisions-lint)" "DECISIONS_MISSING_INVERSE=" "$out"
has "status stale" "STATUS_STALE=2026-10-10" "$out"
has "checkpoint newer" "STATUS_CHECKPOINT_NEWER=2026-10-12 09:00 > 2026-10-10 09:00" "$out"
has "index row behind" "INDEX_ROW_BEHIND=2026-10-05 < 2026-10-10" "$out"
lacks "another active project is not reported (#333)" "INDEX_ACTIVE_OTHER" "$out"
has "session unclosed count and oldest" "SESSION_UNCLOSED=2 oldest 2026-10-21 sidecar" "$out"
# decisions lines come from decisions-lint.sh, not reimplemented
want="$(bash "$TMPROOT/lore/hooks/decisions-lint.sh" check "$P/decisions.md")"
dl="$(printf '%s\n' "$out" | grep '^DECISIONS_')"
check "decisions lines identical to decisions-lint.sh check" "$want" "$dl"
txt="$(printf '%s\n' "$out" | bash "$VC" render)"
has "render header" "### Vault health (clean)" "$txt"
has "render index line" "index.md: row says 2026-10-05, status.md says 2026-10-10" "$txt"
has "render session line" "session.log: 2 start(s) without end (oldest 2026-10-21 sidecar)" "$txt"
has "render fix hint" "run lore check --fix" "$txt"

# missing decisions.md / status.md / index row
V3="$TMPROOT/v3"; mkvault "$V3"; rm "$V3/projects/clean/decisions.md" "$V3/projects/clean/status.md"
out="$(bash "$VC" check --vault "$V3" --project clean)"
has "decisions missing" "DECISIONS_FILE=missing" "$out"
has "status missing" "STATUS_FILE=missing" "$out"
V3b="$TMPROOT/v3b"; mkvault "$V3b"; : > "$V3b/projects/clean/decisions.md"
has "decisions empty" "DECISIONS_FILE=empty" "$(bash "$VC" check --vault "$V3b" --project clean)"
V3c="$TMPROOT/v3c"; mkvault "$V3c"; sed -i.bak '/^| \[/d' "$V3c/INDEX.md"; rm -f "$V3c/INDEX.md.bak"
has "no INDEX row" "INDEX_NO_ROW=clean" "$(bash "$VC" check --vault "$V3c" --project clean)"

# status over budget
V3d="$TMPROOT/v3d"; mkvault "$V3d"
{ cat "$V3d/projects/clean/status.md"; for i in $(seq 1 320); do printf 'w%d ' "$i"; done; echo; } > "$TMPROOT/s.md"; mv "$TMPROOT/s.md" "$V3d/projects/clean/status.md"
has "status over budget" "STATUS_OVER_BUDGET=" "$(bash "$VC" check --vault "$V3d" --project clean)"

# status budget config (#849): status.max_words and status.max_next_actions
base_words="$(wc -w < "$V3d/projects/clean/status.md" | tr -d ' ')"
padw() { # <vault> <total words wanted>: pad the clean status.md to that many words
  local f="$1/projects/clean/status.md" cur; cur="$(wc -w < "$f" | tr -d ' ')"
  { cat "$f"; for i in $(seq 1 $(( $2 - cur ))); do printf 'p%d ' "$i"; done; echo; } > "$TMPROOT/s.md"; mv "$TMPROOT/s.md" "$f"
}
V3e="$TMPROOT/v3e"; mkvault "$V3e"; padw "$V3e" 632
has_not() { case "$3" in *"$2"*) check "$1" "absent" "present: $3" ;; *) check "$1" "absent" "absent" ;; esac; }
has "no config: 632 words over the 300 default" "STATUS_OVER_BUDGET=632" "$(bash "$VC" check --vault "$V3e" --project clean)"
printf '{"status": {"max_words": 700}}\n' > "$V3e/lore-config.json"
has_not "max_words 700: 632 words not reported" "STATUS_OVER_BUDGET" "$(bash "$VC" check --vault "$V3e" --project clean)"
padw "$V3e" 800
has "max_words 700: 800 words reported" "STATUS_OVER_BUDGET=800" "$(bash "$VC" check --vault "$V3e" --project clean)"
printf '{"status": {"max_words": 700, "projects": {"clean": {"max_words": 900}}}}\n' > "$V3e/lore-config.json"
has_not "project override 900 beats vault 700" "STATUS_OVER_BUDGET" "$(bash "$VC" check --vault "$V3e" --project clean)"
printf '{"status": {"max_words": "lots"}}\n' > "$V3e/lore-config.json"
has "invalid max_words falls back to 300" "STATUS_OVER_BUDGET=800" "$(bash "$VC" check --vault "$V3e" --project clean)"
V3f="$TMPROOT/v3f"; mkvault "$V3f"
nextacts() { # <vault> <n>: give status.md a Next section of n ACTION lines (before Last checkpoint)
  local f="$1/projects/clean/status.md"
  { printf '# Status\nLast updated: 2026-10-25 21:58 by claude-code\n\n## Goal\nx\n\n## Next\n'
    for i in $(seq 1 "$2"); do printf 'ACTION: step %d\nCONTEXT: why %d\n' "$i" "$i"; done
    printf '\n## Last checkpoint\n[2026-10-25 21:00] ok\n'; } > "$f"
}
nextacts "$V3f" 6
has_not "no ACTION cap: 6 actions not reported" "STATUS_NEXT_OVER_CAP" "$(bash "$VC" check --vault "$V3f" --project clean)"
printf '{"status": {"max_next_actions": 5}}\n' > "$V3f/lore-config.json"
out="$(bash "$VC" check --vault "$V3f" --project clean)"
has "max_next_actions 5: 6 actions reported" "STATUS_NEXT_OVER_CAP=6" "$out"
has "over-cap render" "over status.max_next_actions" "$(printf '%s\n' "$out" | bash "$VC" render)"
nextacts "$V3f" 5
has_not "max_next_actions 5: 5 actions not reported" "STATUS_NEXT_OVER_CAP" "$(bash "$VC" check --vault "$V3f" --project clean)"

# context: repo -> JOURNAL pointer
out="$(bash "$VC" check --vault "$V1" --project clean --context repo)"
has "repo context without JOURNAL pointer" "JOURNAL_POINTER_MISSING=clean" "$out"
printf 'See JOURNAL.md for the log.\n' >> "$V1/projects/clean/decisions.md"
check "repo context with JOURNAL pointer" "" "$(bash "$VC" check --vault "$V1" --project clean --context repo)"

# ---- --all: projects with no INDEX row and stray root files
V4="$TMPROOT/v4"; mkvault "$V4"
for n in orphan-a orphan-b orphan-c; do mkdir -p "$V4/projects/$n"; printf '# Status\nLast updated: 2026-10-25 10:00 by claude-code\n' > "$V4/projects/$n/status.md"; done
printf 'loose\n' > "$V4/insights-fix-plan.md"; printf 'x\n' > "$V4/squad-incidents.tsv"; printf 'x\n' > "$V4/unknown-state.tsv"
export XDG_DATA_HOME="$TMPROOT/xdg"; mkdir -p "$XDG_DATA_HOME/lore/root-files.d"
printf 'squad-incidents.tsv\n' > "$XDG_DATA_HOME/lore/root-files.d/test-plugin"
out="$(bash "$VC" check --vault "$V4" --all)"
for n in orphan-a orphan-b orphan-c; do has "--all lists $n" "VAULT_PROJECT_NO_INDEX=$n" "$out"; done
git -C "$V4" init -q >/dev/null 2>&1; printf 'projects/orphan-b/\n' >> "$V4/.git/info/exclude"
outx="$(bash "$VC" check --vault "$V4" --all)"
lacks "--all skips a local-only project (#351)" "VAULT_PROJECT_NO_INDEX=orphan-b" "$outx"
for n in orphan-a orphan-c; do has "--all still lists shared $n" "VAULT_PROJECT_NO_INDEX=$n" "$outx"; done
rm -rf "$V4/.git"
has "--all lists stray root file" "VAULT_STRAY_ROOT=insights-fix-plan.md" "$out"
lacks "--all ignores a root file registered in root-files.d" "VAULT_STRAY_ROOT=squad-incidents.tsv" "$out"
has "--all still flags an unregistered stray .tsv" "VAULT_STRAY_ROOT=unknown-state.tsv" "$out"
lacks "--all ignores CLAUDE.md" "VAULT_STRAY_ROOT=CLAUDE.md" "$out"
out1="$(bash "$VC" check --vault "$V4" --project clean)"
lacks "no --all: no vault-wide pass" "VAULT_STRAY_ROOT" "$out1"

# ---- --fix --all rebuilds the generated Next section once, not once per project (#814)
V9="$TMPROOT/v9"; mkvault "$V9"
for n in two three; do
  mkdir -p "$V9/projects/$n/.squad"; cp "$V9/projects/clean/status.md" "$V9/projects/$n/status.md"
  printf '\n## Next\nACTION: Do the %s thing\n' "$n" >> "$V9/projects/$n/status.md"
done
out="$(bash "$VC" check --fix --all --vault "$V9")"
check "fix --all: Next section reported once" 1 "$(printf '%s\n' "$out" | grep -c '^FIXED_INDEX_NEXT=')"
idx9="$(cat "$V9/INDEX.md")"
has "fix --all: section lists two" "Do the two thing" "$idx9"
has "fix --all: section lists three" "Do the three thing" "$idx9"
check "fix --all: heading once" 1 "$(printf '%s\n' "$idx9" | grep -c '^## Next across the vault')"

# ---- --fix: mechanical repairs, decision text byte-identical
cp "$P/decisions.md" "$TMPROOT/dec.before"
before_log="$(cat "$P/.squad/session.log")"
out="$(bash "$VC" check --fix --vault "$V2" --project clean)"
has "fix: INDEX row date" "FIXED_INDEX_ROW_DATE=clean" "$out"
has "fix: sessions closed" "FIXED_SESSION_CLOSED=2 clean" "$out"
has "fix: inverse applied" "DECISIONS_APPLIED_INVERSE=" "$out"
has "INDEX row date now status date" "| active | 2026-10-10 |" "$(cat "$V2/INDEX.md")"
lacks "fix leaves no row-behind finding" "INDEX_ROW_BEHIND" "$out"
lacks "fix leaves no unclosed finding" "SESSION_UNCLOSED" "$out"
lacks "fix leaves no missing inverse" "DECISIONS_MISSING_INVERSE" "$out"
log_after="$(cat "$P/.squad/session.log")"
has "closed without teardown line" "[sidecar] end — closed without teardown (start 2026-10-21 11:55)" "$log_after"
check "log is append-only" "$before_log" "$(printf '%s\n' "$log_after" | head -n 3)"
removed="$(diff "$TMPROOT/dec.before" "$P/decisions.md" | grep -c '^<')"
check "decisions: no original line removed or changed" "0" "$removed"
added="$(diff "$TMPROOT/dec.before" "$P/decisions.md" | grep '^>')"
check "decisions: only the inverse marker added" "> Superseded by: [2026-10-24] New thing" "$added"
sec_before="$(sed -n '/^## \[2026-10-24\]/,$p' "$TMPROOT/dec.before" | cksum)"
sec_after="$(sed -n '/^## \[2026-10-24\]/,$p' "$P/decisions.md" | cksum)"
check "decisions: superseding entry byte-identical" "$sec_before" "$sec_after"
bash "$VC" check --fix --vault "$V2" --project clean >/dev/null
check "fix is idempotent (log)" "$log_after" "$(cat "$P/.squad/session.log")"

# fix with nothing to repair keeps decisions.md byte-identical
V5="$TMPROOT/v5"; mkvault "$V5"; cp "$V5/projects/clean/decisions.md" "$TMPROOT/d5"
bash "$VC" check --fix --vault "$V5" --project clean >/dev/null
check "fix on clean decisions.md: byte-identical" "$(cksum < "$TMPROOT/d5")" "$(cksum < "$V5/projects/clean/decisions.md")"

# INDEX row added
V6="$TMPROOT/v6"; mkvault "$V6"; sed -i.bak '/^| \[/d' "$V6/INDEX.md"; rm -f "$V6/INDEX.md.bak"
out="$(bash "$VC" check --fix --vault "$V6" --project clean)"
has "fix: INDEX row added" "FIXED_INDEX_ROW_ADDED=clean" "$out"
check "added row sits at the end of the Projects table" '| [clean](/projects/clean/status.md) | active | 2026-10-25 |' "$(grep -B1 '^$' "$V6/INDEX.md" | grep '^| \[clean')"
has "Content section kept" "## Content" "$(cat "$V6/INDEX.md")"

# ---- INDEX in CommonMark form (#682): same findings as the wikilink form; one wikilink fixture per matcher
VW="$TMPROOT/vw"; mkwl "$VW"; VM="$TMPROOT/vm"; mkcm "$VM"
check "CommonMark twin: no INDEX findings" "" "$(bash "$VC" check --vault "$VM" --project clean | grep INDEX_)"
for tw in "$VW" "$VM"; do
  sed -i.bak 's/| 2026-10-25 |/| 2026-10-05 |/' "$tw/INDEX.md"; rm -f "$tw/INDEX.md.bak"
done
check "ROW_BEHIND identical in both forms" "$(bash "$VC" check --vault "$VW" --project clean | grep INDEX_)" "$(bash "$VC" check --vault "$VM" --project clean | grep INDEX_)"
has "ROW_BEHIND found in CommonMark form" "INDEX_ROW_BEHIND=2026-10-05" "$(bash "$VC" check --vault "$VM" --project clean)"
for tw in "$VW" "$VM"; do sed -i.bak '/^| \[/d' "$tw/INDEX.md"; rm -f "$tw/INDEX.md.bak"; done
check "NO_ROW identical in both forms" "$(bash "$VC" check --vault "$VW" --project clean | grep INDEX_)" "$(bash "$VC" check --vault "$VM" --project clean | grep INDEX_)"
has "NO_ROW reported" "INDEX_NO_ROW=clean" "$(bash "$VC" check --vault "$VM" --project clean)"
VN1="$TMPROOT/vn1"; VN2="$TMPROOT/vn2"; mkwl "$VN1"; mkcm "$VN2"
for tw in "$VN1" "$VN2"; do mkdir -p "$tw/projects/zed"; printf '# s\n' > "$tw/projects/zed/status.md"; done
check "NO_INDEX identical in both forms" "$(bash "$VC" check --vault "$VN1" --all | grep NO_INDEX)" "$(bash "$VC" check --vault "$VN2" --all | grep NO_INDEX)"
has "NO_INDEX reported for a project without a row" "VAULT_PROJECT_NO_INDEX=zed" "$(bash "$VC" check --vault "$VN2" --all)"
lacks "NO_INDEX quiet for a CommonMark row" "VAULT_PROJECT_NO_INDEX=clean" "$(bash "$VC" check --vault "$VN2" --all)"

# fix updates a row in place in either form and appends nothing; label becomes CommonMark
VI="$TMPROOT/vi"; mkwl "$VI"; sed -i.bak 's/| 2026-10-25 |/| 2026-10-05 |/' "$VI/INDEX.md"; rm -f "$VI/INDEX.md.bak"
bash "$VC" check --fix --vault "$VI" --project clean >/dev/null
check "wikilink row rewritten in place" "| [clean](/projects/clean/status.md) | active | 2026-10-25 |" "$(grep '^| \[' "$VI/INDEX.md")"
VI2="$TMPROOT/vi2"; mkcm "$VI2"; sed -i.bak 's/| active | 2026-10-25 |/| paused | 2026-10-05 |/' "$VI2/INDEX.md"; rm -f "$VI2/INDEX.md.bak"
bash "$VC" check --fix --vault "$VI2" --project clean >/dev/null
check "CommonMark row keeps paused, date moves, none appended" "| [clean](/projects/clean/status.md) | paused | 2026-10-25 |" "$(grep '^| \[' "$VI2/INDEX.md")"
check "fix rewrites a wikilink Status: line" "Status: [clean](/projects/clean/status.md)" "$(grep '^Status:' "$VI/INDEX.md")"
VA="$TMPROOT/va"; mkwl "$VA"; printf 'Status: [[projects/q/status]]\n' > "$TMPROOT/sl"
r="$( . "$VC"; index_set_active "$VA/INDEX.md" q 2026-10-26 )"
check "index_set_active writes CommonMark" "Status: [q](/projects/q/status.md)" "$(grep '^Status:' "$VA/INDEX.md")"
r="$( . "$VC"; index_set_row "$VA/INDEX.md" q active 2026-10-26 )"
check "new project row is CommonMark" "| [q](/projects/q/status.md) | active | 2026-10-26 |" "$(grep '^| \[q' "$VA/INDEX.md")"

# self-heal: a wikilink row and a CommonMark row for one project -> one CommonMark row
VH="$TMPROOT/vh"; mkwl "$VH"
sed -i.bak 's#^| \[\[projects/clean/status.*#| [[projects/clean/status\\|clean]] | done | 2026-10-25 |\n| [clean](/projects/clean/status.md) | active | 2026-10-01 |#' "$VH/INDEX.md"; rm -f "$VH/INDEX.md.bak"
out="$(bash "$VC" check --vault "$VH" --project clean)"
check "check mode leaves a duplicate pair alone" "2" "$(grep -c '^| \[' "$VH/INDEX.md")"
out="$(bash "$VC" check --fix --vault "$VH" --project clean)"
has "heal reported" "INDEX_ROW_HEALED=clean" "$out"
check "one row left, from the newer row, CommonMark" "| [clean](/projects/clean/status.md) | done | 2026-10-25 |" "$(grep '^| \[' "$VH/INDEX.md")"
lacks "second run does not heal again" "INDEX_ROW_HEALED" "$(bash "$VC" check --fix --vault "$VH" --project clean)"
VH2="$TMPROOT/vh2"; mkwl "$VH2"
sed -i.bak 's#^| \[\[projects/clean/status.*#| [[projects/clean/status\\|clean]] | paused | 2026-10-25 |\n| [clean](/projects/clean/status.md) | active | 2026-10-25 |#' "$VH2/INDEX.md"; rm -f "$VH2/INDEX.md.bak"
bash "$VC" check --fix --vault "$VH2" --project clean >/dev/null
check "tie: the CommonMark row wins" "| [clean](/projects/clean/status.md) | active | 2026-10-25 |" "$(grep '^| \[' "$VH2/INDEX.md")"

# ---- --fix commits only what it wrote
gitvault() { git -C "$1" init -q >/dev/null 2>&1; git -C "$1" config user.email t@t; git -C "$1" config user.name t
  git -C "$1" add -A >/dev/null 2>&1; git -C "$1" commit -q -m init >/dev/null 2>&1; }
VG="$TMPROOT/vg"; mkvault "$VG"
mkdir -p "$VG/projects/other"; printf 'o\n' > "$VG/projects/other/notes.md"
printf '[2026-10-21 11:55] [sidecar] start — A\n' >> "$VG/projects/clean/.squad/session.log"
gitvault "$VG"
printf 'u\n' > "$VG/unrelated.txt"; git -C "$VG" add unrelated.txt
printf 'dirty\n' >> "$VG/projects/other/notes.md"
bash "$VC" check --fix --vault "$VG" --project clean >/dev/null
files="$(git -C "$VG" show --name-only --format= HEAD)"
check "fix commit holds only the written file" "projects/clean/.squad/session.log" "$files"
check "unrelated staged file stays staged" "A  unrelated.txt" "$(git -C "$VG" status --porcelain unrelated.txt)"
check "unrelated dirty file stays dirty" " M projects/other/notes.md" "$(git -C "$VG" status --porcelain projects/other/notes.md)"
head1="$(git -C "$VG" rev-parse HEAD)"
bash "$VC" check --fix --vault "$VG" --project clean >/dev/null
check "fix with nothing to repair creates no commit" "$head1" "$(git -C "$VG" rev-parse HEAD)"

# ---- same-tag orphan plus a live session today
VS="$TMPROOT/vs"; mkvault "$VS"; LOG="$VS/projects/clean/.squad/session.log"
printf '[2026-10-21 11:55] [sidecar] start — old\n[2026-10-26 09:00] [sidecar] start — live\n' > "$LOG"
out="$(bash "$VC" check --fix --vault "$VS" --project clean)"
has "same-tag fix closes the orphan" "FIXED_SESSION_CLOSED=1 clean" "$out"
snap="$(cat "$LOG")"
out="$(bash "$VC" check --fix --vault "$VS" --project clean)"
lacks "second fix reports nothing closed" "FIXED_SESSION_CLOSED" "$out"
check "second fix leaves the log unchanged" "$snap" "$(cat "$LOG")"
check "old orphan closed exactly once" "1" "$(grep -c 'closed without teardown (start 2026-10-21 11:55)' "$LOG")"
check "live start still open" "2026-10-26 09:00	sidecar" "$(. "$VC"; session_orphans "$LOG")"
printf '[2026-10-26 11:00] [sidecar] end — done\n' >> "$LOG"
check "real end pairs with the live start" "" "$(. "$VC"; session_orphans "$LOG")"
# the unfiltered view: live start closed by its own end, orphan stays closed
check "no orphan resurfaces" "" "$(. "$VC"; session_orphans "$LOG" 9999-99-99)"

# ---- missing decisions.md renders readably
VM="$TMPROOT/vm"; mkvault "$VM"; rm -f "$VM/projects/clean/decisions.md"
txt="$(bash "$VC" check --vault "$VM" --project clean | bash "$VC" render)"
has "missing decisions.md renders" "decisions.md: file is missing" "$txt"

# ---- orientation wiring (mapped project via lore-config.json)
V7="$TMPROOT/v7"; mkvault "$V7"
mkdir -p "$TMPROOT/proj7"; git -C "$TMPROOT/proj7" init -q >/dev/null 2>&1
PROJ7="$(cd "$TMPROOT/proj7" && pwd -P)"
printf '{"projects":{"%s":"clean"}}\n' "$PROJ7" > "$V7/lore-config.json"
printf '[2026-10-21 11:55] [sidecar] start — branch: A\n' > "$V7/projects/clean/.squad/session.log"
printf '# Status\nLast updated: 2026-10-10 09:00 by claude-code\n' > "$V7/projects/clean/status.md"
sed -i.bak 's/| active | 2026-10-25 |/| active | 2026-10-05 |/' "$V7/INDEX.md"; rm -f "$V7/INDEX.md.bak"
printf -- '- [2026-10-01] bullet\n' > "$V7/projects/clean/decisions.md"
printf 'DECISIONS_BULLETS=1\n' > "$V7/projects/clean/.decisions-lint"
o="$(cd "$PROJ7" && SECOND_BRAIN_PATH="$V7" bash "$TMPROOT/lore/hooks/lore-orient.sh" </dev/null 2>/dev/null)"
if command -v jq >/dev/null 2>&1; then ctx="$(printf '%s' "$o" | jq -r '.hookSpecificOutput.additionalContext')"; else ctx="$o"; fi
has "orientation prints the health block" "### Vault health (clean)" "$ctx"
has "orientation INDEX line" "index.md: row says 2026-10-05, status.md says 2026-10-10" "$ctx"
has "orientation session line" "session.log: 1 start(s) without end" "$ctx"
check "decisions bullets line printed once (saved findings folded in)" "1" "$(printf '%s\n' "$ctx" | grep -c "entries use '- \[YYYY-MM-DD\]' bullets")"
# clean project: no block
V8="$TMPROOT/v8"; mkcm "$V8"
printf '{"projects":{"%s":"clean"}}\n' "$PROJ7" > "$V8/lore-config.json"
o="$(cd "$PROJ7" && SECOND_BRAIN_PATH="$V8" bash "$TMPROOT/lore/hooks/lore-orient.sh" </dev/null 2>/dev/null)"
lacks "clean project: orientation has no Vault health block" "Vault health" "$o"

# ---- budget: 400 files, guard against a 10x slowdown (see bounds below)
V9="$TMPROOT/v9"; mkvault "$V9"
mkdir -p "$V9/projects/clean/notes"
i=0; while [ $i -lt 400 ]; do printf 'n\n' > "$V9/projects/clean/notes/f$i.md"; i=$((i+1)); done
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do mkdir -p "$V9/projects/p$n"; printf '# S\nLast updated: 2026-10-25 10:00\n' > "$V9/projects/p$n/status.md"; done
# Guard against an order-of-magnitude slowdown, not normal variance: best of 3 runs.
# Each assertion has its own bound, kept under 10x its typical CI time (check ~54 ms,
# orientation ~133 ms) and above the worst CI flake seen (372 ms, orientation), so a
# real 10x slowdown of either still fails. The same bounds apply locally and in CI: a
# laptop running several agents or builds at once measured 286 ms (orientation) and
# 482 ms (check) against the old 200 ms local budget with no code change (#516).
# TEST_BUDGET_DELAY_S (test-only) injects a sleep into each timed run.
CHECK_BUDGET_MS=400; ORIENT_BUDGET_MS=1000
HAVE_CLOCK=1; command -v python3 >/dev/null 2>&1 || HAVE_CLOCK=0
now_ms() { python3 -c 'import time;print(int(time.time()*1000))'; }
# best_ms <cmd...>: prints the fastest of 3 wall-clock runs in ms; a run whose
# command exits non-zero prints "fail" so a fast failure cannot pass the budget
best_ms() {
  local best="" k s e d rc
  for k in 1 2 3; do
    s=$(now_ms); sleep "${TEST_BUDGET_DELAY_S:-0}"; "$@" >/dev/null 2>&1; rc=$?; e=$(now_ms)
    if [ "$rc" -ne 0 ]; then echo fail; return; fi
    d=$((e - s)); if [ -z "$best" ] || [ "$d" -lt "$best" ]; then best=$d; fi
  done
  echo "$best"
}
# In CI (CI=true) the shared runner adds variance (418 ms and 473 ms seen on macOS
# against a 400 ms budget, #716). There each budget is widened by 3x a baseline timed
# in the same job: a no-op vault check on an empty fixture, best of 3, no injected
# delay. Locally the budget stays as is.
BASELINE_MS=0
if [ "$HAVE_CLOCK" -eq 1 ] && [ "${CI:-}" = true ]; then
  VB="$TMPROOT/vbase"; mkvault "$VB"
  BASELINE_MS=$(TEST_BUDGET_DELAY_S=0 best_ms bash "$VC" check --vault "$VB" --project clean)
  case "$BASELINE_MS" in ''|fail|*[!0-9]*) BASELINE_MS=0;; esac
  echo "# CI baseline (no-op vault check, empty fixture): ${BASELINE_MS} ms"
fi
effective_budget() { echo $(($1 + 3 * BASELINE_MS)); }
budget() { # budget <label> <budget_ms> <cmd...>
  local label="$1" base="$2"; shift 2
  if [ "$HAVE_CLOCK" -eq 0 ]; then echo "skip - $label timing (python3 not found)"; return; fi
  local BUDGET_MS; BUDGET_MS=$(effective_budget "$base")
  local ms; ms=$(best_ms "$@")
  if [ "$ms" = fail ]; then bad "$label command exited non-zero"; return; fi
  echo "# $label: measured ${ms} ms, budget ${BUDGET_MS} ms (base ${base} ms + 3 x baseline ${BASELINE_MS} ms)"
  if [ "$ms" -lt "$BUDGET_MS" ]; then ok "$label under ${BUDGET_MS} ms (best of 3: ${ms} ms)"; else bad "$label took ${ms} ms (best of 3, budget ${BUDGET_MS} ms)"; fi
}
budget "400-file vault check" "$CHECK_BUDGET_MS" bash "$VC" check --vault "$V9" --project clean --vault-wide

# full orient path (check + render + decisions-lint subprocesses)
mkdir -p "$TMPROOT/proj9"; git -C "$TMPROOT/proj9" init -q >/dev/null 2>&1
PROJ9="$(cd "$TMPROOT/proj9" && pwd -P)"
printf '{"projects":{"%s":"clean"}}\n' "$PROJ9" > "$V9/lore-config.json"
printf '[2026-10-21 11:55] [sidecar] start — A\n' > "$V9/projects/clean/.squad/session.log"
orient9() { (cd "$PROJ9" && SECOND_BRAIN_PATH="$V9" bash "$TMPROOT/lore/hooks/lore-orient.sh" </dev/null); }
budget "400-file full orientation" "$ORIENT_BUDGET_MS" orient9

# The assertion must still fail on a real slowdown: a command taking 2x the effective
# check budget has to exceed it (#716).
if [ "$HAVE_CLOCK" -eq 1 ]; then
  EB=$(effective_budget "$CHECK_BUDGET_MS")
  slow_ms=$(best_ms sleep "$(python3 -c "print($EB * 2 / 1000)")")
  if [ "$slow_ms" != fail ] && [ "$slow_ms" -ge "$EB" ]; then ok "timing assertion fails on a 2x slowdown (${slow_ms} ms vs budget ${EB} ms)"; else bad "timing assertion did not fail on a 2x slowdown (${slow_ms} ms vs budget ${EB} ms)"; fi
fi

# ---- unmapped project folders (#355)
V5="$TMPROOT/v5"; mkvault "$V5"
for n in mapped-main mapped-local ghost; do mkdir -p "$V5/projects/$n"; printf '# Status\n' > "$V5/projects/$n/status.md"; done
printf '{"projects":{"/a":"clean","/b":"mapped-main"}}\n' > "$V5/lore-config.json"
printf '{"projects":{"/c":"mapped-local"}}\n' > "$V5/lore-config.local.json"
out="$(bash "$VC" check --vault "$V5" --all)"
has "--all reports a folder mapped nowhere" "VAULT_PROJECT_UNMAPPED=ghost" "$out"
lacks "--all: tracked mapping counts" "VAULT_PROJECT_UNMAPPED=mapped-main" "$out"
lacks "--all: local mapping counts" "VAULT_PROJECT_UNMAPPED=mapped-local" "$out"
lacks "--all: lore-config.local.json is not a stray root file" "VAULT_STRAY_ROOT=lore-config.local.json" "$out"
has "render explains unmapped" "ghost" "$(printf '%s\n' "VAULT_SCOPE=vault" "VAULT_PROJECT_UNMAPPED=ghost" | bash "$VC" render)"

# Invalid config JSON must not flag every folder as unmapped; the file is reported instead.
V6="$TMPROOT/v6"; mkvault "$V6"
for n in alpha beta; do mkdir -p "$V6/projects/$n"; printf '# Status\n' > "$V6/projects/$n/status.md"; done
printf '{"projects":{"/a":"alpha","/b":"beta"}}\n' > "$V6/lore-config.json"
printf '{ not json\n' > "$V6/lore-config.local.json"
out="$(bash "$VC" check --vault "$V6" --all)"
lacks "invalid local config: no false unmapped (alpha)" "VAULT_PROJECT_UNMAPPED=alpha" "$out"
lacks "invalid local config: no false unmapped (beta)" "VAULT_PROJECT_UNMAPPED=beta" "$out"
has "invalid local config is reported" "VAULT_CONFIG_INVALID=lore-config.local.json" "$out"
has "render explains invalid config" "lore-config.local.json" "$(printf '%s\n' "VAULT_SCOPE=vault" "VAULT_CONFIG_INVALID=lore-config.local.json" | bash "$VC" render)"
printf '{"projects":{}}\n' > "$V6/lore-config.local.json"; printf '{ bad\n' > "$V6/lore-config.json"
out="$(bash "$VC" check --vault "$V6" --all)"
has "invalid tracked config is reported" "VAULT_CONFIG_INVALID=lore-config.json" "$out"
lacks "invalid tracked config: no false unmapped" "VAULT_PROJECT_UNMAPPED=alpha" "$out"

# #685: WIKILINK_LEFTOVER warns on wikilinks outside code; exit code unchanged.
V12="$TMPROOT/v12"; mkvault "$V12"
bash "$VC" check --vault "$V12" --project clean --vault-wide >/dev/null 2>&1; rc0=$?
mkdir -p "$V12/notes" "$V12/.obsidian" "$V12/.claude/worktrees/w"
printf 'a\nb\nsee [[p]] here\n' > "$V12/notes/n.md"
printf 'x\n```\n[[p]]\n```\nand `[[q]]` inline\n' > "$V12/notes/code.md"
printf 'x\n~~~\n[[p]]\n~~~\nafter\n' > "$V12/notes/tilde.md"
printf '[[o]]\n' > "$V12/.obsidian/o.md"; printf '[[w]]\n' > "$V12/.claude/worktrees/w/w.md"
out="$(bash "$VC" check --vault "$V12" --project clean --vault-wide)"; rc1=$?
has "wikilink: one finding with file:line" "WIKILINK_LEFTOVER=notes/n.md:3" "$out"
check "wikilink: exactly one finding" "1" "$(printf '%s\n' "$out" | grep -c '^WIKILINK_LEFTOVER=')"
lacks "wikilink: code fence and inline code give none" "WIKILINK_LEFTOVER=notes/code.md" "$out"
lacks "wikilink: ~~~ fence gives none" "WIKILINK_LEFTOVER=notes/tilde.md" "$out"
lacks "wikilink: .obsidian not scanned" ".obsidian/o.md" "$out"
lacks "wikilink: worktrees not scanned" ".claude/worktrees/w/w.md" "$out"
check "wikilink: exit code unchanged" "$rc0" "$rc1"
has "wikilink: rendered" "notes/n.md:3: wikilink outside code" "$(printf '%s\n' "VAULT_SCOPE=vault" "WIKILINK_LEFTOVER=notes/n.md:3" | bash "$VC" render)"

# --fix commit answered "nothing to commit" (COMMIT=none, exit 10) in a PR-mode vault with a session
# worktree (#705): not a failure, exit 0; any other exit 10 still fails. vault-check emits no OUTCOME.
. "$REPO_ROOT/scripts/lib/lore-commit-stub.sh"
make_commit_stub "$TMPROOT/lore/hooks" || exit 1
mkfixvault() {  # mkfixvault <dir>: git vault with a stale INDEX row date that --fix repairs
  mkvault "$1"
  printf '# Status\nLast updated: 2026-10-10 09:00 by claude-code\n' > "$1/projects/clean/status.md"
  sed -i.bak 's/| active | 2026-10-25 |/| active | 2026-10-05 |/' "$1/INDEX.md"; rm -f "$1/INDEX.md.bak"
  git -C "$1" init -q && git -C "$1" add -A && git -C "$1" -c user.email=t@t -c user.name=t commit -qm init
}
VN="$TMPROOT/vfn"; mkfixvault "$VN"
out="$(STUB_COMMIT=none bash "$VC" check --fix --vault "$VN" --project clean 2>/dev/null)"; rc=$?
check "fix: nothing to commit exits 0" 0 "$rc"
has "fix: nothing to commit still reports the repair" "FIXED_INDEX_ROW_DATE=clean" "$out"
VN="$TMPROOT/vfo"; mkfixvault "$VN"
STUB_COMMIT=other bash "$VC" check --fix --vault "$VN" --project clean >/dev/null 2>&1; rc=$?
check "fix: other exit 10 still fails with 10" 10 "$rc"

# FIXED_* only after the commit succeeded (#806): a refused commit prints none of them.
VN="$TMPROOT/vfp"; mkfixvault "$VN"
out="$(STUB_COMMIT=other bash "$VC" check --fix --vault "$VN" --project clean 2>"$TMPROOT/vfp.err")"; rc=$?
check "fix: refused commit exits non-zero" 10 "$rc"
lacks "fix: refused commit prints no FIXED_ line" "FIXED_" "$out"
# The stdout buffer must not swallow the error: the reason is on stderr, stdout stays empty.
has "fix: refused commit reason is on stderr" "vault commit not made" "$(cat "$TMPROOT/vfp.err")"
check "fix: refused commit leaves stdout empty" "" "$out"

# --fix in a PR-mode vault with open session worktrees (#806), real `lore commit`: each fix is
# written and committed in the worktree of its own scope; unrelated untracked files stay put.
RV="$REPO_ROOT/lore/hooks"
FXT="$TMPROOT/pr806"; mkdir -p "$FXT/home" "$FXT/bin"
git init -q --bare "$FXT/origin.git"
PV="$FXT/vault"
case "$PV" in "$TMPROOT"/*) ok "806 fixture vault is under the temp dir" ;; *) bad "806 fixture vault outside temp dir"; echo "$PASS passed, $FAIL failed"; exit 1 ;; esac
mkdir -p "$PV"; git -C "$PV" init -q -b main; git -C "$PV" config user.name t; git -C "$PV" config user.email t@t
printf '{"vault_main":"pr","projects":{}}\n' > "$PV/lore-config.json"
for _p in alpha beta; do
  mkdir -p "$PV/projects/$_p/.squad"
  printf '# Status\nLast updated: 2026-10-25 09:00 by claude-code\n\n## Last checkpoint\n[2026-10-25 09:00] ok\n' > "$PV/projects/$_p/status.md"
  printf -- '---\ntitle: d\ntype: Decision Log\n---\n\n## [2026-10-20] First\nbody\n' > "$PV/projects/$_p/decisions.md"
  printf '[2026-10-24 10:00] [ralph] start — batch: [#1]\n' > "$PV/projects/$_p/.squad/session.log"
done
printf '# Index\n\n## Projects\n\n| Project | Status | Last updated |\n|---------|--------|--------------|\n| [alpha](/projects/alpha/status.md) | active | 2026-10-01 |\n| [beta](/projects/beta/status.md) | active | 2026-10-25 |\n' > "$PV/index.md"
git -C "$PV" add -A; git -C "$PV" commit -qm init; git -C "$PV" remote add origin "$FXT/origin.git"; git -C "$PV" push -q origin main
printf '#!/bin/sh\nexit 1\n' > "$FXT/bin/gh"; chmod +x "$FXT/bin/gh"
# open session worktrees of both projects, as a real session leaves them
for _p in alpha beta; do
  echo n > "$PV/projects/$_p/note.md"
  HOME="$FXT/home" PATH="$FXT/bin:$PATH" bash "$RV/lore" commit --vault "$PV" --project "$_p" --paths "projects/$_p/note.md" >/dev/null 2>&1
done
mkdir -p "$PV/projects/beta/.untracked"; echo keep > "$PV/projects/beta/.untracked/n"
PRE_MAIN="$(git -C "$PV" rev-parse main)"
out="$(HOME="$FXT/home" PATH="$FXT/bin:$PATH" bash "$RV/vault-check.sh" check --fix --all --vault "$PV" 2>"$FXT/err")"; rc=$?
check "806: --fix --all exits 0" 0 "$rc"
has "806: index date reported" "FIXED_INDEX_ROW_DATE=alpha" "$out"
has "806: session close reported (alpha)" "FIXED_SESSION_CLOSED=1 alpha" "$out"
has "806: session close reported (beta)" "FIXED_SESSION_CLOSED=1 beta" "$out"
WA="$(ls -d "$PV"/.claude/worktrees/lore-alpha-*)"; WB="$(ls -d "$PV"/.claude/worktrees/lore-beta-*)"; WV="$(ls -d "$PV"/.claude/worktrees/lore-_vault-*)"
check "806: alpha worktree clean (fix committed)" "" "$(git -C "$WA" status --porcelain)"
check "806: beta worktree clean (fix committed)" "" "$(git -C "$WB" status --porcelain)"
check "806: vault-level worktree clean (fix committed)" "" "$(git -C "$WV" status --porcelain)"
check "806: alpha commit holds only alpha's session.log" "projects/alpha/.squad/session.log" "$(git -C "$WA" show --name-only --format= HEAD)"
check "806: beta commit holds only beta's session.log" "projects/beta/.squad/session.log" "$(git -C "$WB" show --name-only --format= HEAD)"
check "806: index.md committed on the vault-level branch" "index.md" "$(git -C "$WV" show --name-only --format= HEAD)"
check "806: no other worktree holds index.md changes" "" "$(git -C "$WA" diff --name-only HEAD~1 HEAD -- index.md; git -C "$WB" diff --name-only HEAD~1 HEAD -- index.md)"
check "806: the main checkout's branch is untouched" "$PRE_MAIN" "$(git -C "$PV" rev-parse main)"
check "806: unrelated untracked dir stays in the checkout" "keep" "$(cat "$PV/projects/beta/.untracked/n" 2>/dev/null)"
check "806: unrelated untracked dir not moved into a worktree" "" "$(ls "$WA/projects/beta/.untracked" "$WB/projects/beta/.untracked" "$WV/projects/beta/.untracked" 2>/dev/null)"
out2="$(HOME="$FXT/home" PATH="$FXT/bin:$PATH" bash "$RV/vault-check.sh" check --fix --all --vault "$PV" 2>/dev/null)"
lacks "806: second --fix has nothing to fix" "FIXED_" "$out2"

# Partial commit (#810): three scopes (_vault, alpha, beta in that order), some refused.
mkpartial() {  # mkpartial <dir>: PR-mode vault like the #806 one, with open session worktrees
  local d="$1" v="$1/vault" p
  mkdir -p "$d/home"; git init -q --bare "$d/origin.git"
  case "$v" in "$TMPROOT"/*) ;; *) echo "810 fixture outside temp dir" >&2; exit 1 ;; esac
  mkdir -p "$v"; git -C "$v" init -q -b main; git -C "$v" config user.name t; git -C "$v" config user.email t@t
  cp "$PV/lore-config.json" "$v/"
  git -C "$PV" archive "$PRE_MAIN" projects index.md | tar -x -C "$v"
  git -C "$v" add -A; git -C "$v" commit -qm init; git -C "$v" remote add origin "$d/origin.git"; git -C "$v" push -q origin main
  for p in alpha beta; do
    echo n > "$v/projects/$p/note.md"
    HOME="$d/home" PATH="$FXT/bin:$PATH" LORE_NO_POST_PUSH=1 bash "$RV/lore" commit --vault "$v" --project "$p" --paths "projects/$p/note.md" >/dev/null 2>&1
  done
}
partialfix() {  # partialfix <dir> <failed scopes>: sets out, rc, err, WA, WB
  mkpartial "$1"
  out="$(HOME="$1/home" PATH="$FXT/bin:$PATH" LORE_NO_POST_PUSH=1 STUB_FAIL_SCOPES="$2" bash "$VC" check --fix --all --vault "$1/vault" 2>"$1/err")"; rc=$?
  err="$(cat "$1/err")"
  WA="$(ls -d "$1"/vault/.claude/worktrees/lore-alpha-*)"; WB="$(ls -d "$1"/vault/.claude/worktrees/lore-beta-*)"
}
partialfix "$TMPROOT/p810a" alpha
check "810: partial failure exits with the commit's code" 10 "$rc"
has "810: committed project's fix is reported" "FIXED_SESSION_CLOSED=1 beta" "$out"
has "810: committed vault-level fix is reported" "FIXED_INDEX_ROW_DATE=alpha" "$out"
lacks "810: failed scope's fix is not reported" "FIXED_SESSION_CLOSED=1 alpha" "$out"
check "810: one COMMIT line per commit made, later scope included" "COMMIT=_vault COMMIT=beta" "$(printf '%s\n' "$out" | grep '^COMMIT=' | tr '\n' ' ' | sed 's/ $//')"
check "810: only fix results and COMMIT lines" "" "$(printf '%s\n' "$out" | grep -vE '^(FIXED_[A-Z_]+|COMMIT)=')"
has "810: stderr names the failed scope and where the fix is" "commit failed for scope alpha; its fixes are uncommitted in $(cd "$WA" && pwd -P)" "$(printf '%s' "$err" | sed "s|$WA|$(cd "$WA" && pwd -P)|")"
has "810: failed scope's fix is left uncommitted" "session.log" "$(git -C "$WA" status --porcelain)"
check "810: later scope is committed" "" "$(git -C "$WB" status --porcelain)"
has "810: render shows the commits" "committed: beta" "$(printf '%s\n' "$out" | bash "$VC" render)"
partialfix "$TMPROOT/p810b" _vault
check "810: first scope refused exits non-zero" 10 "$rc"
lacks "810: refused vault-level scope: no INDEX result" "FIXED_INDEX" "$out"
has "810: alpha committed after the first refused" "COMMIT=alpha" "$out"
has "810: beta committed after the first refused" "COMMIT=beta" "$out"
has "810: stderr names the vault-level scope" "commit failed for scope _vault" "$err"
# A project name with a space: the printed line is `<key>=<name> <file>`, the scope is the whole name.
mkspace() {  # mkspace <dir>: git vault whose project "My App" has a duplicated generated key
  local p="$1/projects/My App"
  mkdir -p "$p"; printf '{"projects":{}}\n' > "$1/lore-config.json"
  printf -- '---\ntitle: s\ntype: Status\ngenerated: a\ngenerated: b\n---\n# Status\n' > "$p/status.md"
  git -C "$1" init -q && git -C "$1" add -A && git -C "$1" -c user.email=t@t -c user.name=t commit -qm init
}
VS="$TMPROOT/p810s"; mkspace "$VS"
has "810: spaced name: the fix line as printed" "FIXED_FRONTMATTER_GENERATED=My App status.md" "$(bash "$VC" check --fix --vault "$VS" --project "My App" 2>/dev/null)"
VS="$TMPROOT/p810t"; mkspace "$VS"
out="$(STUB_FAIL_SCOPES="My App" bash "$VC" check --fix --vault "$VS" --project "My App" 2>"$TMPROOT/p810t.err")"; rc=$?
check "810: spaced name: commit is refused" 10 "$rc"
has "810: spaced name: stderr names the scope" "commit failed for scope My App" "$(cat "$TMPROOT/p810t.err")"
lacks "810: spaced name: failed scope's fix is not reported" "FIXED_FRONTMATTER_GENERATED" "$out"
# every kind of fix result is attributed to its scope
printf '%s\n' "VAULT_SCOPE=alpha" "DECISIONS_APPLIED_INVERSE=a" "FIXED_FRONTMATTER_GENERATED=alpha status.md" "STATUS_FILE=missing" \
  "VAULT_SCOPE=beta" "DECISIONS_APPLIED_INVERSE=b" "INDEX_ROW_HEALED=alpha" "VAULT_SCOPE=vault" "FIXED_OKF_FRONTMATTER=projects/alpha/n.md" \
  "FIXED_OKF_KEY=projects/beta/n.md k" "FIXED_OKF_KEY=notes/n.md k" > "$TMPROOT/p810.buf"
check "810: fix results are filtered by scope" "DECISIONS_APPLIED_INVERSE=b
INDEX_ROW_HEALED=alpha
FIXED_OKF_KEY=projects/beta/n.md k
FIXED_OKF_KEY=notes/n.md k" "$(. "$VC"; SQUAD_VAULT_LEVEL=_vault; partial_report "$TMPROOT/p810.buf" alpha)"

# duplicate-key in frontmatter: --fix repairs only `generated` (#824); any other key the render says it does not repair (#806).
txt="$(printf '%s\n' "VAULT_SCOPE=vault" "FRONTMATTER_INVALID=projects/clean/decisions.md:4 duplicate-key title" | bash "$VC" render)"
has "806: duplicate-key render says --fix does not repair it" "does not repair it" "$txt"
has "806: hint names what --fix covers" "a duplicated generated key" "$txt"
txt="$(printf '%s\n' "VAULT_SCOPE=vault" "FRONTMATTER_INVALID=projects/clean/decisions.md:4 duplicate-key generated" | bash "$VC" render)"
has "824: duplicate generated render points at --fix" "keeps the latest generated" "$txt"
# ---- `lore check` CLI forwards to vault-check.sh's check subcommand (#804); fixture vault only
LORE_CLI="$TMPROOT/lore/hooks/lore"
out="$(SECOND_BRAIN_PATH="$V2" bash "$LORE_CLI" check --all --vault "$V2" 2>&1)"
has "lore check --all prints findings" "STATUS_STALE=2026-10-10" "$out"
lacks "lore check --all does not print usage" "usage:" "$out"
out="$(SECOND_BRAIN_PATH="$V2" bash "$LORE_CLI" check --vault "$V2" --project clean 2>&1)"
has "lore check (no --all) reaches check" "VAULT_SCOPE=clean" "$out"
out="$(SECOND_BRAIN_PATH="$V2" bash "$LORE_CLI" check check --vault "$V2" --project clean 2>&1)"
has "lore check check still works" "VAULT_SCOPE=clean" "$out"
check "lore check render passes through" "" "$(printf '' | SECOND_BRAIN_PATH="$V2" bash "$LORE_CLI" check render 2>&1)"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
