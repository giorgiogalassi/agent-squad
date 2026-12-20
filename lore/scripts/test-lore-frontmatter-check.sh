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
run() { bash "$VC" check --vault "$V" --vault-wide --project nope 2>/dev/null | grep -E '^FRONTMATTER_' || true; }
runok() { bash "$VC" check --vault "$V" --vault-wide --project nope 2>/dev/null | grep -E '^OKF_' || true; }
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
check "no frontmatter: no FRONTMATTER finding" "" "$(run)"
check "no frontmatter: OKF_FRONTMATTER_MISSING (#825)" "OKF_FRONTMATTER_MISSING=notes/a.md" "$(runok)"

reset
fm projects/p/.squad/adr/x.md "no colon here"; fm .obsidian/a.md "no colon"; fm .hidden/x/a.md "no colon"; fm projects/p/.squad/a.md "title: a: b"
check "dot-prefixed directories are skipped" "" "$(run)"

reset
fm projects/p/status.md "project: p"
out="$(runok)"
has "owned file without type" "OKF_TYPE_MISSING=projects/p/status.md" "$out"
has "owned file with project: key" "OKF_KEY_UNPREFIXED=projects/p/status.md project" "$out"

reset
fm projects/p/status.md "type: Project Status" "title: s" "x-note: 1" 'generated: {by: "lore/1", at: "2026-12-07T10:05:00+01:00"}'
check "owned file with OKF and x- keys is clean" "" "$(run)$(runok)"

reset
fm notes/a.md "project: p"
check "non-owned file: unprefixed key and missing type are reported (#825)" "OKF_KEY_UNPREFIXED=notes/a.md project
OKF_TYPE_MISSING=notes/a.md" "$(runok)"

reset
fm preferences/development.md "title: t"
has "preferences file is owned" "OKF_TYPE_MISSING=preferences/development.md" "$(runok)"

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
has "render type missing" "projects/p/status.md: frontmatter has no type" "$txt"
has "render unprefixed" "frontmatter key project is neither an OKF key nor x-*" "$txt"

# ---- #825: OKF rules on every note, ignore list, --fix, vault-root default
reset
fm notes/a.md "date: 2026-12-19" "title: A"
fm notes/deck.slidev.md "theme: seriph"
mkdir -p "$V/digests" "$V/sub"
printf 'x\n' > "$V/CLAUDE.md"; printf 'x\n' > "$V/sub/AGENTS.md"; printf 'x\n' > "$V/digests/d.md"
printf '# Plain\n' > "$V/notes/plain.md"
check "non-Lore note: date and missing type reported; ignored files and digests are not" "OKF_KEY_UNPREFIXED=notes/a.md date
OKF_TYPE_MISSING=notes/a.md
OKF_FRONTMATTER_MISSING=notes/plain.md" "$(runok)"
printf '{"okf_ignore":["notes/plain.md","legacy/**"]}\n' > "$V/lore-config.json"
fm legacy/deep/x.md "foo: 1"
check "okf_ignore globs from lore-config.json" "OKF_KEY_UNPREFIXED=notes/a.md date
OKF_TYPE_MISSING=notes/a.md" "$(runok)"
rm -f "$V/lore-config.json"
txt="$(printf 'OKF_FRONTMATTER_MISSING=notes/a.md\nFIXED_OKF_KEY=notes/a.md date\nFIXED_OKF_FRONTMATTER=notes/b.md\n' | bash "$VC" render)"
has "render frontmatter missing" "notes/a.md: note has no frontmatter" "$txt"
has "render fixed key" "fixed: frontmatter key date of notes/a.md renamed x-date" "$txt"
has "render fixed frontmatter" "fixed: frontmatter with a title from the H1 added to notes/b.md" "$txt"

# --fix on a git vault: renames, adds a title, leaves a missing type, skips gitignored files, commits only those
G="$TMPROOT/gv"; mkdir -p "$G/notes" "$G/clients" "$G/.claude/worktrees"
git -C "$G" init -q -b main; git -C "$G" config user.name t; git -C "$G" config user.email t@t
printf 'clients/\n' > "$G/.gitignore"
printf -- '---\ndate: 2026-12-19\ntitle: A\n---\nbody\n' > "$G/notes/a.md"
printf -- '---\ndate: 2026-12-19\nx-date: 1\n---\nbody\n' > "$G/notes/clash.md"
printf 'intro\n\n# My "Title": here\n\ntext\n' > "$G/notes/h1.md"
printf 'no heading\n' > "$G/notes/noh1.md"
printf -- '---\ndate: 2026-12-19\n---\nbody\n' > "$G/clients/c.md"
printf 'untouched\n' > "$G/other.txt"
git -C "$G" add -A; git -C "$G" commit -qm init
printf 'dirty\n' > "$G/other.txt"
out="$(cd /tmp && bash "$VC" check --fix --vault "$G" --vault-wide --project nope 2>"$TMPROOT/fixerr")"
has "fix: x- rename reported" "FIXED_OKF_KEY=notes/a.md date" "$out"
has "fix: title added reported" "FIXED_OKF_FRONTMATTER=notes/h1.md" "$out"
check "fix: renamed key in file" "x-date: 2026-12-19" "$(sed -n 2p "$G/notes/a.md")"
check "fix: title from the H1, quoted" '---
title: "My \"Title\": here"
---' "$(head -3 "$G/notes/h1.md")"
check "fix: x- clash left alone" "date: 2026-12-19" "$(sed -n 2p "$G/notes/clash.md")"
has "fix: clash still reported" "OKF_KEY_UNPREFIXED=notes/clash.md date" "$out"
check "fix: note without H1 untouched" "no heading" "$(cat "$G/notes/noh1.md")"
has "fix: missing type stays a report" "OKF_TYPE_MISSING=notes/a.md" "$out"
check "fix: gitignored file not rewritten" "date: 2026-12-19" "$(sed -n 2p "$G/clients/c.md")"
has "fix: gitignored file still reported" "OKF_KEY_UNPREFIXED=clients/c.md date" "$out"
check "fix: unrelated dirty file not committed" " M other.txt" "$(git -C "$G" status --porcelain | grep -v worktrees)"
check "fix: commit holds only the fixed notes" "notes/a.md
notes/h1.md" "$(git -C "$G" show --name-only --format= $(git -C "$G" log -1 --format=%H --grep 'check --fix') | sort)"

# --fix fails closed (#825): an untracked note, a note with uncommitted edits and every note of a
# vault with no git stay as findings, are not rewritten and are not committed
U="$TMPROOT/uv"; mkdir -p "$U/notes"
git -C "$U" init -q -b main; git -C "$U" config user.name t; git -C "$U" config user.email t@t
printf -- '---\ndate: 2026-12-19\ntitle: T\n---\nbody\n' > "$U/notes/tracked.md"
printf -- '---\ndate: 2026-12-19\ntitle: D\n---\nbody\n' > "$U/notes/dirty.md"
printf -- '---\ndate: 2026-12-19\ntitle: S\n---\nbody\n' > "$U/notes/staged.md"
git -C "$U" add -A; git -C "$U" commit -qm init
printf -- '---\ndate: 2026-12-19\ntitle: D\n---\nbody edited by the user\n' > "$U/notes/dirty.md"
printf -- '---\ndate: 2026-12-19\ntitle: S\n---\nstaged edit\n' > "$U/notes/staged.md"; git -C "$U" add notes/staged.md
printf -- '---\ndate: 2026-12-19\ntitle: U\n---\nbody\n' > "$U/notes/untracked.md"
out="$(cd /tmp && bash "$VC" check --fix --vault "$U" --vault-wide --project nope 2>/dev/null)"
has "fail closed: tracked clean note is fixed" "FIXED_OKF_KEY=notes/tracked.md date" "$out"
check "fail closed: untracked note not rewritten" "date: 2026-12-19" "$(sed -n 2p "$U/notes/untracked.md")"
check "fail closed: dirty tracked note not rewritten" "date: 2026-12-19" "$(sed -n 2p "$U/notes/dirty.md")"
check "fail closed: staged note not rewritten" "date: 2026-12-19" "$(sed -n 2p "$U/notes/staged.md")"
has "fail closed: untracked note still reported" "OKF_KEY_UNPREFIXED=notes/untracked.md date" "$out"
has "fail closed: dirty note still reported" "OKF_KEY_UNPREFIXED=notes/dirty.md date" "$out"
check "fail closed: commit holds only the clean tracked note" "notes/tracked.md" "$(git -C "$U" show --name-only --format= $(git -C "$U" log -1 --format=%H --grep 'check --fix'))"
check "fail closed: user's edits stay uncommitted" "notes/dirty.md" "$(git -C "$U" diff --name-only)"
N="$TMPROOT/nogit"; mkdir -p "$N/notes"
printf -- '---\ndate: 2026-12-19\ntitle: N\n---\nbody\n' > "$N/notes/n.md"
out="$(cd /tmp && bash "$VC" check --fix --vault "$N" --vault-wide --project nope 2>/dev/null)"
check "fail closed: non-git vault note not rewritten" "date: 2026-12-19" "$(sed -n 2p "$N/notes/n.md")"
has "fail closed: non-git vault note still reported" "OKF_KEY_UNPREFIXED=notes/n.md date" "$out"
# the guard itself: a check-ignore that errors (exit 128) is not "not ignored"
rc="$(bash -c '. "$1"; git() { case "$*" in *check-ignore*) return 128 ;; esac; command git "$@"; }; fix_note_writable "$2" notes/dirty.md >/dev/null 2>&1; echo $?' _ "$VC" "$U")"
check "guard: check-ignore error is refused" 1 "$rc"
rc="$(bash -c '. "$1"; fix_note_writable "$2" notes/tracked.md >/dev/null 2>&1; echo $?' _ "$VC" "$U")"
check "guard: clean tracked unignored note is allowed" 0 "$rc"

# a vault-root run is vault-wide by default; --project stays scoped
cp -R "$G" "$TMPROOT/gv2"; git -C "$TMPROOT/gv2" checkout -q -- . 2>/dev/null
mkdir -p "$TMPROOT/gv2/projects/zed"; printf '# s\n' > "$TMPROOT/gv2/projects/zed/status.md"
out="$(cd "$TMPROOT/gv2" && bash "$VC" check --vault "$TMPROOT/gv2" 2>&1)"
has "vault root: plain check is vault-wide" "VAULT_SCOPE=vault" "$out"
has "vault root: reports a note finding" "OKF_" "$out"
out="$(cd "$TMPROOT/gv2" && bash "$VC" check --vault "$TMPROOT/gv2" --project zed 2>&1)"
case "$out" in *OKF_*) bad "vault root: --project stays scoped (got OKF findings)" ;; *) ok "vault root: --project stays scoped" ;; esac
out="$(cd /tmp && bash "$VC" check --vault "$TMPROOT/gv2" 2>&1)"; rc=$?
check "outside the vault root without a project: still a usage error" 2 "$rc"

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" = 0 ]
