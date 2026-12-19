#!/usr/bin/env bash
# Tests `lore notes` and `lore read` (#822) on a fixture vault: one line per note and no note
# text, the cold-tier filter and --all, section reads (boundaries, ids, unknown anchor), --rules,
# the description check and the proposals. Read-only verbs: the fixture is not a git repository.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-notes TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMP/vault"
mkdir -p "$V/projects/p/archive" "$V/projects/p/.squad/prd/archive" "$V/projects/q" "$V/digests" "$V/briefs" "$V/knowledge/archive" "$V/preferences"

cat > "$V/projects/p/status.md" <<'X'
---
type: Project Status
description: "Where p stands: the matcher is next."
---
# p
SECRETTEXT-STATUS. See [rules](/projects/p/decisions.md#d-one) and [notes](notes.md#alpha).
X
cat > "$V/projects/p/notes.md" <<'X'
Plain note about p. It has no frontmatter.

## Alpha
alpha text
```
## not a heading
```
### Sub
sub text
## Beta
beta text
X
cat > "$V/projects/p/decisions.md" <<'X'
---
type: Decision Log
description: Decisions of p.
---
# Decisions
## [2026-01-01] [rule] One
<a id="d-one"></a>
rule one text
## [2026-01-02] [rule] Two
Superseded by: [three](/x.md)
## [2026-01-03] a plain decision
plain text
## [2026-01-04] [rule] Four
Superseded in part by: something
rule four text
X
echo "cold archive text" > "$V/projects/p/archive/old.md"
echo "cold prd text" > "$V/projects/p/.squad/prd/archive/prd.md"
echo "arch" > "$V/projects/p/.squad/architecture.md"
echo "old decisions" > "$V/projects/p/decisions-archive.md"
mkdir -p "$V/projects/p/.squad/adr"; echo "adr text" > "$V/projects/p/.squad/adr/0001-x.md"
echo "digest" > "$V/digests/d.md"; echo "brief" > "$V/briefs/b.md"
echo "kn" > "$V/knowledge/archive/k.md"
printf -- '---\ndescription: >\n  A folded\n  description.\n---\nBody\n' > "$V/projects/q/status.md"
printf -- '---\ndescription: ""\n---\nEmpty description note.\n' > "$V/knowledge/empty.md"
printf '# Index\n' > "$V/index.md"
printf '# Prefs\nPrefer small steps. Always.\n' > "$V/preferences/development.md"

n() { bash "$LORE" notes --vault "$V" "$@" 2>&1; }
r() { bash "$LORE" read --vault "$V" "$@" 2>/dev/null; }

# 1. notes <project>: one line per note, no note text, links, descriptions
out="$(n p)"
has "notes lists status" "NOTE=projects/p/status.md|Where p stands: the matcher is next.|2|0" "$out"
has "notes counts links in and out" "NOTE=projects/p/notes.md||0|1" "$out"
has "notes counts the id link" "NOTE=projects/p/decisions.md|Decisions of p.|0|1" "$out"
hasnt "no note text" "SECRETTEXT" "$out"
hasnt "no note text (body)" "alpha text" "$out"
lines="$(printf '%s\n' "$out" | grep -c '^NOTE=')"
files="$(find "$V/projects/p" -name '*.md' | wc -l | tr -d ' ')"
check "one line per hot note" "4" "$lines"
[ "$lines" -le "$files" ] && ok "never more lines than notes" || bad "more lines than notes"
check "every line is a NOTE line or the total" "0" "$(printf '%s\n' "$out" | grep -vc '^NOTE=\|^NOTES_TOTAL=')"
check "no project line for a bad project" "2" "$(bash "$LORE" notes nope --vault "$V" >/dev/null 2>&1; echo $?)"

# 5. cold tier
hasnt "cold archive hidden" "archive/old.md" "$out"
hasnt "cold prd archive hidden" "prd/archive/prd.md" "$out"
hasnt "adr hidden" "adr/0001-x.md" "$out"
hasnt "decisions-archive hidden" "decisions-archive.md" "$out"
has "hot .squad note shown" "projects/p/.squad/architecture.md" "$out"
has "total counts hidden notes" "NOTES_TOTAL=4|4" "$out"
all="$(n p --all)"
has "--all shows archive" "projects/p/archive/old.md" "$all"
has "--all shows prd archive" "projects/p/.squad/prd/archive/prd.md" "$all"
has "--all shows adr" "projects/p/.squad/adr/0001-x.md" "$all"
has "--all shows decisions-archive" "projects/p/decisions-archive.md" "$all"
has "--all total" "NOTES_TOTAL=8|0" "$all"
. "$REPO_ROOT/lore/hooks/lore-common.sh"
for c in digests/x.md briefs/x.md projects/a/archive/x.md knowledge/archive/x.md projects/a/.squad/prd/archive/x.md projects/a/decisions-archive.md projects/a/.squad/adr/0001-x.md; do
  lore_note_is_cold "$c" && ok "cold: $c" || bad "cold: $c"
done
for c in projects/a/status.md projects/a/.squad/prd/x.md knowledge/x.md index.md projects/archived/x.md; do
  lore_note_is_cold "$c" && bad "hot: $c" || ok "hot: $c"
done
files="$(lore_note_files "$V")"
hasnt "shared function skips digests" "digests/d.md" "$files"
has "shared function --all keeps digests" "digests/d.md" "$(lore_note_files "$V" "" --all)"

# bare notes: one line per project
bare="$(n)"
has "bare lists a project with counts and its description" "NOTE_PROJECT=p|4|4|Where p stands: the matcher is next." "$bare"
has "bare lists the other project, folded description" "NOTE_PROJECT=q|1|0|A folded description." "$bare"
check "bare is one line per project" "2" "$(printf '%s\n' "$bare" | grep -c '^NOTE_PROJECT=')"
has "bare --all folds the cold ones in" "NOTE_PROJECT=p|8|0|" "$(n --all)"

# 4. section reads
sec="$(r "projects/p/notes.md#alpha")"
check "section runs to the next heading of the same level" "## Alpha
alpha text
\`\`\`
## not a heading
\`\`\`
### Sub
sub text" "$sec"
check "a deeper section stops at the next heading" "### Sub
sub text" "$(r "projects/p/notes.md#sub")"
check "the last section runs to the end" "## Beta
beta text" "$(r "projects/p/notes.md#beta")"
check "heading text works as an anchor" "## Beta
beta text" "$(r "projects/p/notes.md#Beta")"
check "an explicit id works" "## [2026-01-01] [rule] One
<a id=\"d-one\"></a>
rule one text" "$(r "projects/p/decisions.md#d-one")"
check "an absolute path works" "## Beta
beta text" "$(bash "$LORE" read "$V/projects/p/notes.md#beta" 2>/dev/null)"
bad_out="$(bash "$LORE" read --vault "$V" "projects/p/notes.md#nope" 2>"$TMP/err")"; rc=$?
check "unknown anchor exits 2" "2" "$rc"
has "unknown anchor lists the anchors" "ANCHOR=alpha|2|Alpha" "$bad_out"
has "unknown anchor lists the sub anchor" "ANCHOR=sub|3|Sub" "$bad_out"
hasnt "the fenced line is not an anchor" "not-a-heading" "$bad_out"
has "unknown anchor says why on stderr" "no anchor 'nope'" "$(cat "$TMP/err")"
check "no anchor prints the whole file" "$(cat "$V/projects/p/notes.md")" "$(r "projects/p/notes.md")"
bash "$LORE" read --vault "$V" "projects/none.md#x" >/dev/null 2>&1; check "missing file exits 10" "10" "$?"
bash "$LORE" read --vault "$V" "projects/p/decisions.md#d-one" --rules >/dev/null 2>&1; check "--rules with an anchor exits 2" "2" "$?"

# --rules
rules="$(r projects/p/decisions.md --rules)"
has "rules keep an active rule" "rule one text" "$rules"
has "rules keep a rule superseded in part" "rule four text" "$rules"
hasnt "rules drop a superseded rule" "[2026-01-02]" "$rules"
hasnt "rules drop a plain decision" "plain text" "$rules"

# descriptions: lore check and --propose
chk="$(bash "$REPO_ROOT/lore/hooks/vault-check.sh" check --vault "$V" --project p --vault-wide --descriptions 2>/dev/null | grep -a NOTE_DESCRIPTION_MISSING)"
# missing: notes.md, architecture.md, empty.md (empty), index.md, preferences/development.md
has "check counts the notes without a description" "NOTE_DESCRIPTION_MISSING=5 " "$chk"
quiet="$(bash "$REPO_ROOT/lore/hooks/vault-check.sh" check --vault "$V" --project p --vault-wide 2>/dev/null | grep -ac NOTE_DESCRIPTION_MISSING)"
check "the orientation's check stays quiet about descriptions" "0" "$quiet"
alone="$(bash "$REPO_ROOT/lore/hooks/vault-check.sh" check --vault "$V" --project p --descriptions 2>/dev/null)"
has "check --project --descriptions alone reports them" "NOTE_DESCRIPTION_MISSING=5 " "$alone"
hasnt "--descriptions alone does not run the rest of the vault check" "VAULT_" "$(printf '%s\n' "$alone" | grep -av 'VAULT_SCOPE')"
has "check --descriptions alone, no --project" "NOTE_DESCRIPTION_MISSING=" "$(cd "$V" && bash "$REPO_ROOT/lore/hooks/vault-check.sh" check --vault "$V" --descriptions 2>/dev/null)"
has "check --all reports them" "NOTE_DESCRIPTION_MISSING=" "$(bash "$REPO_ROOT/lore/hooks/vault-check.sh" check --vault "$V" --all 2>/dev/null)"
rc=0; bash "$REPO_ROOT/lore/hooks/vault-check.sh" check --vault "$V" --project p --vault-wide >/dev/null 2>&1 || rc=$?
check "check never fails on it" "0" "$rc"
pr="$(n --propose)"
has "propose: first sentence of the text" "NOTE_PROPOSE=projects/p/notes.md|Plain note about p." "$pr"
has "propose: empty description is missing" "NOTE_PROPOSE=knowledge/empty.md|Empty description note." "$pr"
has "propose: prefers" "NOTE_PROPOSE=preferences/development.md|Prefer small steps." "$pr"
hasnt "propose skips described notes" "projects/p/status.md" "$pr"
hasnt "propose skips cold notes" "archive" "$pr"
check "propose writes nothing" "0" "$(grep -c '^description: Plain' "$V/projects/p/notes.md")"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
