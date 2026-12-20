#!/usr/bin/env bash
# Tests #821 on a fixture vault: the code-aware link extractor, `lore check --links`
# (BROKEN_LINK) agreeing with the index, backlinks, `lore links|near|find` (one line per result,
# the 50-line cap, --all, --cold, rebuild on a newer note), the offline page and the cold flag
# coming from lore_note_is_cold. The vault is never written: the cache goes to a temp dir.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-view TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
export LORE_VIEW_DIR="$TMP/cache"
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMP/vault"
mkdir -p "$V/projects/p/archive" "$V/projects/p/.squad/adr" "$V/projects/q" "$V/digests" "$V/knowledge"

cat > "$V/projects/p/status.md" <<'X'
---
title: P status
tags: [alpha, beta]
---
# p
Links: [dec](/projects/p/decisions.md#d1), [notes](notes.md), [q](../q/status.md), [gone](/projects/p/gone.md),
[web](https://example.com/x.md), [anchor](#top), [old](archive/old.md), [dup](notes.md).
Code: `[inline](/projects/p/inline-gone.md)` is an example.
```
[fenced](/projects/p/fenced-gone.md)
```
~~~
[tilde](/projects/p/tilde-gone.md)
~~~
X
printf '# Decisions\nBack to [status](/projects/p/status.md) and [self](decisions.md).\n' > "$V/projects/p/decisions.md"
printf 'Plain notes without frontmatter.\n[dig](/digests/d.md)\n' > "$V/projects/p/notes.md"
printf '# Q status\n[p](/projects/p/status.md)\n' > "$V/projects/q/status.md"
printf '# Old\n[status](/projects/p/status.md)\n' > "$V/projects/p/archive/old.md"
printf '# ADR\n[status](/projects/p/status.md)\n' > "$V/projects/p/.squad/adr/0001.md"
printf '# Digest\n[status](/projects/p/status.md)\n' > "$V/digests/d.md"
printf '# Index\n[p](/projects/p/status.md)\n' > "$V/index.md"
printf '# Zebra word\n' > "$V/knowledge/z.md"
# hostile fixtures: a script-scheme link and a file name with a quote and an angle bracket
printf '# Evil\n[js](javascript:alert(1)) [data](data:text/html,x) [ok](https://example.com/a) [mail](mailto:a@b.c)\n[hostile](/knowledge/a"b<i>.md)\n' > "$V/knowledge/evil.md"
printf '# Hostile name\n' > "$V/knowledge/a\"b<i>.md"

vw() { bash "$LORE" "$@" --vault "$V" 2>&1; }

# 1. one extractor: links in code are neither edges nor broken links
. "$REPO_ROOT/lore/hooks/lore-links.sh"
ext="$(lore_link_extract "$V/projects/p/status.md" | cut -f3 | tr '\n' ' ')"
hasnt "extract: inline code" "inline-gone" "$ext"
hasnt "extract: fenced code" "fenced-gone" "$ext"
hasnt "extract: tilde fence" "tilde-gone" "$ext"
hasnt "extract: URL scheme" "example.com" "$ext"
hasnt "extract: anchor only" "top" "$ext"
has "extract: fragment stripped" "/projects/p/decisions.md " "$ext"

# 2. lore check --links and the index agree
chk="$(vw check --links)"
check "check: one broken link" "1" "$(printf '%s\n' "$chk" | grep -c '^BROKEN_LINK=')"
has "check: names file, line and target" "BROKEN_LINK=projects/p/status.md:6 /projects/p/gone.md" "$chk"
hasnt "check: nothing for code links" "gone.md" "$(printf '%s\n' "$chk" | grep -v 'projects/p/gone.md')"
check "check without --links has no BROKEN_LINK" "0" "$(vw check --descriptions | grep -c BROKEN_LINK)"
bash "$LORE" check --links --vault "$V" >/dev/null 2>&1; check "check --links exit code stays 0" "0" "$?"
vw view --no-open >/dev/null
G="$(ls "$LORE_VIEW_DIR"/*/graph.tsv)"
check "index: same broken link, red" "1" "$(awk -F'\t' '$1=="B"' "$G" | wc -l | tr -d ' ')"
has "index: same broken target" "projects/p/status.md	6	/projects/p/gone.md" "$(awk -F'\t' '$1=="B"' "$G")"
# every resolved link of the check side is an edge: status links to decisions, notes, q, archive/old
for t in projects/p/decisions.md projects/p/notes.md projects/q/status.md projects/p/archive/old.md; do
  check "edge status -> $t" "1" "$(awk -F'\t' -v t="$t" '$1=="E" && $2=="projects/p/status.md" && $3==t' "$G" | wc -l | tr -d ' ')"
done
check "distinct edges (dup link counted once)" "1" "$(awk -F'\t' '$1=="E" && $2=="projects/p/status.md" && $3=="projects/p/notes.md"' "$G" | wc -l | tr -d ' ')"
check "no self edge" "0" "$(awk -F'\t' '$1=="E" && $2==$3' "$G" | wc -l | tr -d ' ')"

# 3. backlinks list every note that links to the note (cold ones with --cold)
bl="$(vw links projects/p/status.md)"
has "backlink: decisions" "LINK_IN=projects/p/decisions.md|" "$bl"
has "backlink: q" "LINK_IN=projects/q/status.md|Q status" "$bl"
has "backlink: index" "LINK_IN=index.md|Index" "$bl"
hasnt "backlink: archive hidden" "LINK_IN=projects/p/archive/old.md" "$bl"
hasnt "backlink: digest hidden" "LINK_IN=digests/d.md" "$bl"
has "out link" "LINK_OUT=projects/p/decisions.md|" "$bl"
has "broken link on the note" "LINK_BROKEN=/projects/p/gone.md|6" "$bl"
blc="$(vw links projects/p/status.md --cold)"
has "backlink --cold: archive" "LINK_IN=projects/p/archive/old.md|Old" "$blc"
has "backlink --cold: adr" "LINK_IN=projects/p/.squad/adr/0001.md|ADR" "$blc"
has "backlink --cold: digest" "LINK_IN=digests/d.md|Digest" "$blc"
has "absolute path argument" "LINK_IN=index.md" "$(vw links "$V/projects/p/status.md")"
check "unknown note exits 10" "10" "$(bash "$LORE" links nope.md --vault "$V" >/dev/null 2>&1; echo $?)"

# 4. near and find
nr="$(vw near projects/q/status.md)"
has "near depth 1" "NEAR=1|projects/p/status.md|P status" "$nr"
has "near depth 2" "NEAR=2|projects/p/decisions.md|" "$nr"
nr1="$(vw near projects/q/status.md --depth 1)"
hasnt "near --depth 1 stops" "decisions.md" "$nr1"
hasnt "near hides cold" "archive/old.md" "$nr"
has "near --cold shows cold" "archive/old.md" "$(vw near projects/q/status.md --cold)"
check "find by title" "FOUND=knowledge/z.md|Zebra word|knowledge" "$(vw find zebra)"
has "find by tag" "FOUND=projects/p/status.md|P status|status" "$(vw find BETA)"
has "find by path" "FOUND=projects/q/status.md" "$(vw find projects/q)"
hasnt "find hides cold" "digests/d.md" "$(vw find digest)"
has "find --cold shows cold" "FOUND=digests/d.md" "$(vw find digest --cold)"
check "find: no match prints nothing" "" "$(vw find nomatchatall)"

# 5. one line per result, capped at 50 unless --all; rebuilt when a note is newer
mkdir -p "$V/many"
i=0; while [ "$i" -lt 60 ]; do printf '# Many %s\n' "$i" > "$V/many/m$i.md"; i=$((i+1)); done
check "find: capped at 50 lines" "50" "$(bash "$LORE" find many --vault "$V" 2>/dev/null | wc -l | tr -d ' ')"
has "find: the cap is reported" "10 more results" "$(bash "$LORE" find many --vault "$V" 2>&1 >/dev/null)"
check "find --all: every result" "60" "$(vw find many --all | wc -l | tr -d ' ')"
printf '# Late note\n[x](/projects/p/status.md)\n' > "$V/projects/late.md"
has "rebuilt when a note is newer" "LINK_IN=projects/late.md|Late note" "$(vw links projects/p/status.md)"
rm "$V/projects/late.md"
hasnt "rebuilt when a note is gone" "projects/late.md" "$(vw links projects/p/status.md)"
printf '# Zebra word\n[x](/knowledge/z.md)\n' > "$V/projects/q/zlink.md"; sleep 1; touch "$V/projects/q/zlink.md"
has "touched note rebuilds" "LINK_IN=projects/q/zlink.md" "$(vw links knowledge/z.md)"

# 5b. freshness: same-second edit, same-count replacement, and no rebuild when nothing changed
G="$(ls -d "$LORE_VIEW_DIR"/*/ | head -1)graph.tsv"
vw links knowledge/z.md >/dev/null
printf 'X\tsentinel\n' >> "$G"; vw links knowledge/z.md >/dev/null
has "no change: index not rebuilt (sentinel survives)" "X	sentinel" "$(cat "$G")"
printf '# Same\n' > "$V/projects/q/same.md"; vw links knowledge/z.md >/dev/null
printf '# Same\n[x](/knowledge/z.md)\n' > "$V/projects/q/same.md"
touch -r "$G" "$V/projects/q/same.md"
has "same-second edit rebuilds" "LINK_IN=projects/q/same.md" "$(vw links knowledge/z.md)"
vw links knowledge/z.md >/dev/null
mv "$V/projects/q/same.md" "$V/projects/q/renamed.md"
out="$(vw links knowledge/z.md)"
has "same-count rename rebuilds" "LINK_IN=projects/q/renamed.md" "$out"
hasnt "same-count rename drops the old path" "projects/q/same.md" "$out"
rm "$V/projects/q/renamed.md"

# 6. the page: offline, cold flag from the bash function, nothing written in the vault
before="$(cd "$V" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 cksum | cksum)"
out="$(vw view --no-open --out "$TMP/page.html")"
has "view prints the page" "VIEW_PAGE=$TMP/page.html" "$out"
has "view counts broken links" "VIEW_BROKEN=1" "$out"
page="$(cat "$TMP/page.html")"
check "page: no external script or stylesheet" "0" "$(grep -c -E '<(script|link)[^>]+(src|href)="?https?:' "$TMP/page.html")"
check "page: no import or fetch" "0" "$(grep -c -E '@import|fetch\(|XMLHttpRequest' "$TMP/page.html")"
has "page: embeds the index" '"id": "projects/p/status.md"' "$page"
has "page: cold flag set by the shared function" '"id": "digests/d.md", "cold": true' "$page"
has "page: hot note is not cold" '"id": "projects/p/status.md", "cold": false' "$page"
has "page: cold untyped note gets the cold label" '"id": "projects/p/archive/old.md", "cold": true, "group": "p", "type": "cold"' "$page"
# the template's own functions run in node against the real embedded index (no DOM needed)
if command -v node >/dev/null 2>&1; then
  cat > "$TMP/inert.js" <<'JS'
const fs = require('fs'), vm = require('vm');
const html = fs.readFileSync(process.argv[2], 'utf8');
const D = JSON.parse(/const D = (\{[\s\S]*?\});\n/.exec(html)?.[1] || html.match(/const D = (.*);/)[1].replace(/<\\\//g, '</'));
const src = html.slice(html.indexOf('const esc ='), html.indexOf('function select('));
const byId = {}, bad = {}; D.nodes.forEach(n => { byId[n.id] = n; bad[n.id] = []; });
D.broken.forEach(([a, r]) => bad[a].push(r));
const ctx = vm.createContext({ byId, bad });
vm.runInContext(src + ';this.md = md; this.esc = esc; this.encPath = encPath;', ctx);
const evil = D.nodes.find(n => n.id.endsWith('evil.md')).id;
const out = ctx.md(evil, D.texts[evil]);
console.log('JS_LIVE=' + /<a [^>]*href="javascript:/i.test(out));
console.log('DATA_LIVE=' + /<a [^>]*href="data:/i.test(out));
console.log('HTTPS_LIVE=' + /<a href="https:\/\/example.com\/a"/.test(out));
console.log('MAIL_LIVE=' + /<a href="mailto:/.test(out));
console.log('LABEL_KEPT=' + out.includes('>js') + out.includes('js ') );
const hostile = D.nodes.find(n => n.id.includes('<i>')).id;
const e = ctx.esc(hostile);
console.log('ESC_INERT=' + (!/["<>]/.test(e)));
console.log('PATH_INERT=' + (!/["<>]/.test(ctx.encPath(hostile))));
console.log('MD_INERT=' + (!/<i>/.test(out)));
JS
  nr="$(node "$TMP/inert.js" "$TMP/page.html" 2>&1)"
  has "page: javascript: link is not an anchor" "JS_LIVE=false" "$nr"
  has "page: data: link is not an anchor" "DATA_LIVE=false" "$nr"
  has "page: https link stays live" "HTTPS_LIVE=true" "$nr"
  has "page: mailto link stays live" "MAIL_LIVE=true" "$nr"
  has "page: hostile id escaped" "ESC_INERT=true" "$nr"
  has "page: hostile id url-encoded" "PATH_INERT=true" "$nr"
  has "page: hostile link target inert" "MD_INERT=true" "$nr"
elif [ -n "${CI:-}" ]; then
  bad "node is required in CI for the page inertness and anchor assertions"
else
  echo "SKIP: node not found, 7 page inertness/anchor assertions not run"
fi
after="$(cd "$V" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 cksum | cksum)"
check "the vault is never written" "$before" "$after"
case "$LORE_VIEW_DIR" in "$V"*) bad "cache inside the vault" ;; *) ok "cache outside the vault" ;; esac
hasnt "no own cold list in the viewer code" "archive" "$(cat "$REPO_ROOT/lore/hooks/lore-view-page.py")"

# 7. lore notes link counts use the same table
nn="$(vw notes p)"
has "notes: status links out (dec, notes, q, old, but not code links)" "NOTE=projects/p/status.md||4|" "$nn"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
