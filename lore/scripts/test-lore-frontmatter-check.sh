#!/usr/bin/env bash
# Tests the frontmatter pass of vault-check.sh (#655): FRONTMATTER_INVALID, FRONTMATTER_UNCHECKED,
# OKF_TYPE_MISSING, OKF_KEY_UNPREFIXED over every *.md outside dot-prefixed directories, and the
# render lines. Plain bash 3.2; every vault is a fixture.
set -u
for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
unset SECOND_BRAIN_PATH
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-frontmatter-check
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
lacks() { case "$3" in *"$2"*) bad "$1 (unexpected [$2] in [$3])" ;; *) ok "$1" ;; esac; }

export SQUAD_INCIDENTS=off
mkdir -p "$TMPROOT/hooks" "$TMPROOT/core/hooks" "$TMPROOT/lore/hooks"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/squad-incidents.sh "$TMPROOT/hooks/"; test_lore_stub "$TMPROOT/hooks"
cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/squad-common.sh "$TMPROOT/core/hooks/"
VC="$TMPROOT/lore/hooks/vault-check.sh"

V="$TMPROOT/vault"
mkdir -p "$V/notes" "$V/projects/p/.squad/adr" "$V/.obsidian" "$V/.hidden/x" "$V/preferences"
# fm <file> <line>...: write a file whose frontmatter is the given lines.
fm() { local f="$V/$1"; shift; mkdir -p "$(dirname "$f")"; { echo '---'; printf '%s\n' "$@"; echo '---'; echo body; } > "$f"; }
run() { bash "$VC" check --vault "$V" --vault-wide --project nope 2>/dev/null | grep -E '^(FRONTMATTER|OKF)_' || true; }
reset() { rm -rf "$V/notes" "$V/projects" "$V/.obsidian" "$V/.hidden" "$V/preferences"; mkdir -p "$V/notes"; }
one() { # one <label> <expected finding or ""> <file> <frontmatter line>...
  local label="$1" exp="$2" f="$3"; shift 3
  reset; fm "$f" "$@"; check "$label" "$exp" "$(run)"
}

one "no-colon" "FRONTMATTER_INVALID=notes/a.md:2 no-colon" notes/a.md "title Foo"
one "duplicate-key, second occurrence line" "FRONTMATTER_INVALID=notes/a.md:4 duplicate-key title" notes/a.md "title: a" "x: 1" "title: a"
one "tab-indent" "FRONTMATTER_INVALID=notes/a.md:3 tab-indent" notes/a.md "tags:" "$(printf '\t- a')"
one "unclosed double quote, line of opening" "FRONTMATTER_INVALID=notes/a.md:3 unclosed-quote" notes/a.md "x: 1" 'title: "abc'
one "unclosed single quote" "FRONTMATTER_INVALID=notes/a.md:2 unclosed-quote" notes/a.md "title: 'abc"
one "colon-space in plain value" "FRONTMATTER_INVALID=notes/a.md:2 colon-space-in-plain-value" notes/a.md "title: a: b"
one "quoted colon-space is fine" "" notes/a.md 'title: "a: b"'
one "colon-space in plain flow-list item" "FRONTMATTER_INVALID=notes/a.md:2 colon-space-in-plain-value" notes/a.md "tags: [a, b: c]"
one "flow map pairs are fine" "" notes/a.md "verified: [{by: x, at: y}]"
one "flow map" "" notes/a.md "generated: {by: x, at: y}"
one "url colon without space is fine" "" notes/a.md "resource: http://x.y/z"
one "apostrophe in plain value" "" notes/a.md "title: don't stop"
one "escaped quotes" "" notes/a.md 'title: "say \"hi\": ok"'
one "doubled single quote" "" notes/a.md "title: 'it''s: fine'"
one "block list of flow maps" "" notes/a.md "verified:" '  - {by: "human:g", at: "2026-12-07T10:05:00+01:00"}'
one "block list of scalars" "" notes/a.md "tags:" "  - a" "  - b"
one "comment line" "" notes/a.md "# c" "title: a"
one "block scalar is unchecked only" "FRONTMATTER_UNCHECKED=notes/a.md:2 block-scalar" notes/a.md "description: |" "  line: with colon" "  more"
one "anchor" "FRONTMATTER_UNCHECKED=notes/a.md:2 anchor" notes/a.md "a: &x 1"
one "alias" "FRONTMATTER_UNCHECKED=notes/a.md:2 alias" notes/a.md "a: *x"
one "tag" "FRONTMATTER_UNCHECKED=notes/a.md:2 tag" notes/a.md "a: !!str 1"
one "nested map" "FRONTMATTER_UNCHECKED=notes/a.md:3 nested-map" notes/a.md "meta:" "  k: v"

reset; printf -- '---\ntitle: a\nbody\n' > "$V/notes/a.md"
check "no closing ---: unclosed-block at line 1" "FRONTMATTER_INVALID=notes/a.md:1 unclosed-block" "$(run)"

reset; printf '# Title\n\ntitle x: y\n' > "$V/notes/a.md"
check "no frontmatter, no finding" "" "$(run)"

reset
fm projects/p/.squad/adr/x.md "no colon here"; fm .obsidian/a.md "no colon"; fm .hidden/x/a.md "no colon"; fm projects/p/.squad/a.md "title: a: b"
check "dot-prefixed directories are skipped" "" "$(run)"

reset
fm projects/p/status.md "project: p"
out="$(run)"
has "owned file without type" "OKF_TYPE_MISSING=projects/p/status.md" "$out"
has "owned file with project: key" "OKF_KEY_UNPREFIXED=projects/p/status.md project" "$out"

reset
fm projects/p/status.md "type: Project Status" "title: s" "x-note: 1" 'generated: {by: "lore/1", at: "2026-12-07T10:05:00+01:00"}'
check "owned file with OKF and x- keys is clean" "" "$(run)"

reset
fm notes/a.md "project: p"
check "non-owned file may use any key" "" "$(run)"

reset
fm preferences/development.md "title: t"
has "preferences file is owned" "OKF_TYPE_MISSING=preferences/development.md" "$(run)"

reset
printf -- '---\ntype: Project Status\nbad line\n' > "$V/notes/x.md"
fm notes/y.md "a b"
fm notes/z.md "title: a"
check "findings are per file, in path order" "FRONTMATTER_INVALID=notes/x.md:1 unclosed-block
FRONTMATTER_INVALID=notes/y.md:2 no-colon" "$(run)"

# exit code stays 0 with findings; render turns each key into a line.
reset; fm notes/a.md "title Foo"
bash "$VC" check --vault "$V" --vault-wide --project nope >/dev/null 2>&1; check "exit 0 with findings" 0 "$?"
txt="$(printf 'VAULT_SCOPE=vault\nFRONTMATTER_INVALID=notes/a.md:2 no-colon\nFRONTMATTER_UNCHECKED=notes/a.md:3 anchor\nOKF_TYPE_MISSING=projects/p/status.md\nOKF_KEY_UNPREFIXED=projects/p/status.md project\n' | bash "$VC" render)"
has "render invalid" "notes/a.md:2: frontmatter is not a YAML mapping (no-colon)" "$txt"
has "render unchecked" "notes/a.md:3: frontmatter construct anchor is not checked" "$txt"
has "render type missing" "projects/p/status.md: Lore-owned file has frontmatter and no type" "$txt"
has "render unprefixed" "frontmatter key project is neither an OKF key nor x-*" "$txt"

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" = 0 ]
