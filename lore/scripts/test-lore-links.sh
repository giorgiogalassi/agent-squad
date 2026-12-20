#!/usr/bin/env bash
# Tests lore/hooks/lore-links.sh (parse, resolve, scan) and the Context refs
# reader of lore-orient.sh with CommonMark links (#681). Plain bash 3.2; needs jq.
set -u
for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
unset SECOND_BRAIN_PATH
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
JQ="$(command -v jq)" || { echo "jq required"; exit 1; }
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-links
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
TAB=$'\t'
. "$REPO_ROOT/lore/hooks/lore-links.sh"

# --- lore_link_parse ---
check "parse: wikilink" "p${TAB}${TAB}wiki" "$(lore_link_parse '[[p]]')"
check "parse: wikilink with text" "p${TAB}t${TAB}wiki" "$(lore_link_parse '[[p|t]]')"
check "parse: table-escaped pipe" "p${TAB}t${TAB}wiki" "$(lore_link_parse '| [[p\|t]] |')"
check "parse: absolute md" "/p.md${TAB}t${TAB}md" "$(lore_link_parse '[t](/p.md)')"
check "parse: relative md" "rel.md${TAB}t${TAB}md" "$(lore_link_parse '[t](rel.md)')"
check "parse: angle target with space" "p with space.md${TAB}t${TAB}md" "$(lore_link_parse '[t](<p with space.md>)')"
check "parse: URL schemes skipped" "" "$(lore_link_parse '[a](https://x.io) [b](mailto:a@b.c)')"
check "parse: two links" "2" "$(lore_link_parse 'x [[a]] y [b](c.md)' | wc -l | tr -d ' ')"
check "parse: no links is quiet" "" "$(lore_link_parse 'plain text')"

# --- lore_link_scan ---
printf 'x [[a]] `[[b]]`\n```\n[[c]]\n```\n[[d|e]]\n~~~\n[[f]]\n~~~\n' > "$TMPROOT/s.md"
check "scan: skips fences and inline code" "$TMPROOT/s.md${TAB}1${TAB}[[a]]
$TMPROOT/s.md${TAB}5${TAB}[[d|e]]" "$(lore_link_scan "$TMPROOT/s.md" "$TMPROOT/missing.md")"

# --- lore_link_resolve ---
V="$TMPROOT/vault"; mkdir -p "$V/projects/fix" "$V/notes" "$TMPROOT/out"
echo a > "$V/notes/a.md"; echo b > "$V/projects/fix/b.md"; echo h > "$V/projects/fix/m.html"
echo secret > "$TMPROOT/out/secret.md"; ln -s "$TMPROOT/out/secret.md" "$V/notes/link.md"
echo x > "$TMPROOT/outside.md"
VP="$(cd "$V" && pwd -P)"; ST="$V/projects/fix/status.md"; : > "$ST"
check "resolve: vault root" "$VP/notes/a.md" "$(lore_link_resolve "$V" "$ST" /notes/a.md)"
check "resolve: no extension tries .md" "$VP/notes/a.md" "$(lore_link_resolve "$V" "$ST" /notes/a)"
check "resolve: relative" "$VP/projects/fix/b.md" "$(lore_link_resolve "$V" "$ST" b.md)"
check "resolve: non-md target" "$VP/projects/fix/m.html" "$(lore_link_resolve "$V" "$ST" m.html)"
check "resolve: .. staying inside" "$VP/notes/a.md" "$(lore_link_resolve "$V" "$ST" ../../notes/a.md)"
for t in /etc/hosts ../../../outside.md ../../../../etc/hosts /missing.md /../outside.md /notes/link.md; do
  out="$(lore_link_resolve "$V" "$ST" "$t")"; rc=$?
  [ "$rc" -eq 1 ] && [ -z "$out" ] && ok "resolve: rejects $t" || bad "resolve: $t rc=$rc out=$out"
done

# --- batching (#841): no single exec gets the whole note list ---
BV="$TMPROOT/bvault"; mkdir -p "$BV/n"
for i in 1 2 3 4 5; do printf '```\n[x](skip.md)\n```\n[a](/n/t.md) [[w%s]]\n' "$i" > "$BV/n/f$i.md"; done
echo t > "$BV/n/t.md"; (cd "$BV" && ls n/f*.md) > "$TMPROOT/blist"
full="$(lore_link_table "$BV" "$TMPROOT/blist")"
split="$(LORE_LINK_BATCH=2 lore_link_table "$BV" "$TMPROOT/blist")"
check "table: 5 rows, fences reset per file" "5" "$(printf '%s\n' "$full" | wc -l | tr -d ' ')"
check "table: identical when batched in 2s" "$full" "$split"
check "scan: identical when batched" "$(lore_link_scan "$BV"/n/f*.md)" "$(LORE_LINK_BATCH=1 lore_link_scan "$BV"/n/f*.md)"
# An invalid LORE_LINK_BATCH (0, non-numeric, empty) falls back to the default.
for bad in 0 abc ""; do
  check "table: LORE_LINK_BATCH='$bad' = default" "$full" "$(LORE_LINK_BATCH="$bad" lore_link_table "$BV" "$TMPROOT/blist")"
  check "scan: LORE_LINK_BATCH='$bad' = default" "$(lore_link_scan "$BV"/n/f*.md)" "$(LORE_LINK_BATCH="$bad" lore_link_scan "$BV"/n/f*.md)"
done
# Real ARG_MAX: total path bytes at least 1.5x what one exec accepts. Long paths (two 200-byte
# directories, under PATH_MAX) keep the file count, and the runtime, low on macOS and Linux.
LD="$TMPROOT/big/$(printf 'd%.0s' $(seq 1 200))/$(printf 'e%.0s' $(seq 1 200))"; mkdir -p "$LD"
am="$(getconf ARG_MAX)"; plen=$(( ${#LD} + 12 ))
cnt=$(( am * 3 / 2 / plen + 1 ))
i=0; : > "$TMPROOT/biglist"
while [ "$i" -lt "$cnt" ]; do echo "[a](/n.md)" > "$LD/f$i.md"; echo "${LD#$TMPROOT/big/}/f$i.md" >> "$TMPROOT/biglist"; i=$((i+1)); done
check "table: complete past ARG_MAX" "$cnt" "$(lore_link_table "$TMPROOT/big" "$TMPROOT/biglist" | wc -l | tr -d ' ')"

# --- orient Context refs ---
mkdir -p "$TMPROOT/hooks" "$TMPROOT/lore/hooks" "$TMPROOT/core/hooks"
cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"; rm -f "$TMPROOT/lore/hooks/vault-check.sh"
OV="$TMPROOT/ovault"; OP="$TMPROOT/oproj"
mkdir -p "$OV/projects/fixture" "$OV/notes" "$OP"; git -C "$OP" init -q 2>/dev/null; git -C "$OV" init -q
echo "AAA-CONTENT" > "$OV/notes/a.md"; echo "BBB-CONTENT" > "$OV/projects/fixture/b.md"
echo "CCC-CONTENT" > "$OV/notes/c.md"; echo "DDD-CONTENT" > "$OV/notes/d"
echo "MODKIT-CONTENT" > "$OV/projects/fixture/modular-kit.html"
echo "OUTSIDE-CONTENT" > "$TMPROOT/outside.md"
printf '{"projects":{"%s":"fixture"}}\n' "$OP" > "$OV/lore-config.json"
orient() {
  printf -- '---\ntitle: s\n---\n# Status\n\n## Context refs\n%s\n' "$1" > "$OV/projects/fixture/status.md"
  ( cd "$OP" && SECOND_BRAIN_PATH="$OV" bash "$TMPROOT/lore/hooks/lore-orient.sh" 2>/dev/null </dev/null \
    | "$JQ" -r '.hookSpecificOutput.additionalContext' )
}
c="$(orient '- [A](/notes/a.md)
- [B](b.md)
- [[notes/c|C]]
- notes/d')"
for w in AAA BBB CCC DDD; do case "$c" in *"$w-CONTENT"*) ok "orient: $w loaded" ;; *) bad "orient: $w missing: $c" ;; esac; done
case "$c" in *"not found"*) bad "orient: four forms print no not-found: $c" ;; *) ok "orient: four forms, no not-found" ;; esac
case "$c" in *"#### /notes/a.md"*"#### b.md"*) ok "orient: heading uses the link target" ;; *) bad "orient: heading: $c" ;; esac

c="$(orient '- Roadmap map: [modular-kit.html](modular-kit.html) (moved)')"
case "$c" in *MODKIT-CONTENT*) ok "orient: modular-kit.html loaded" ;; *) bad "orient: modular-kit missing: $c" ;; esac
case "$c" in *"Context ref not found: Roadmap"*) bad "orient: Roadmap warning still printed" ;; *) ok "orient: no Roadmap warning" ;; esac

c="$(orient '- [x](/etc/hosts)
- [y](../../outside.md)
- [z](/missing.md)
- ../../outside
- /etc/hosts')"
case "$c" in *OUTSIDE-CONTENT*|*localhost*) bad "orient: read outside the vault" ;; *) ok "orient: nothing outside the vault read" ;; esac
check "orient: five rejected refs warn" "5" "$(printf '%s\n' "$c" | grep -c 'Context ref not found')"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
