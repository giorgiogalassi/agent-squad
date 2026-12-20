#!/usr/bin/env bash
# lore-view.sh -- `lore view`, `lore links`, `lore near`, `lore find` (#821): one index of the
# vault's CommonMark links, two consumers (an offline HTML page and one-line queries). Read-only
# on the vault: the index and the page go to a cache directory outside it, never to tracked
# files. Contract: SCRIPT_CONTRACT.md. Bash 3.2.
#
# Usage: lore-view.sh view  [--cold] [--no-open] [--out <file>] [--vault <dir>]
#        lore-view.sh links <file> [--cold] [--all] [--vault <dir>]
#        lore-view.sh near  <file> [--depth <n>] [--cold] [--all] [--vault <dir>]
#        lore-view.sh find  <text> [--cold] [--all] [--vault <dir>]
#
# The index (graph.tsv, tab-separated records) is built from the same functions as `lore check`
# and `lore notes`: links come from lore_link_table (lore-links.sh: code-aware extraction plus
# lore_link_resolve), the cold flag from lore_note_is_cold (lore-common.sh). Nothing here keeps
# its own link regex or cold-tier list.
#   V <version> <vault>
#   N <path> <cold 0|1> <group> <type> <title> <tags>
#   E <from> <to> <first line>          a link between two notes (distinct pairs, no self link)
#   B <from> <line> <target>            a link that does not resolve
# The queries read the index and rebuild it when a note (*.md) is newer than it or the number of
# notes changed. view always rebuilds.
# links: LINK_OUT=<path>|<title>, LINK_IN=<path>|<title>, LINK_BROKEN=<target>|<line>.
# near:  NEAR=<distance>|<path>|<title>.   find: FOUND=<path>|<title>|<type>.
# Cold notes are hidden unless --cold. Queries print at most 50 lines unless --all (the rest is
# counted on stderr).
# view: VIEW_PAGE=<file>, VIEW_NODES=<n>, VIEW_EDGES=<n>, VIEW_BROKEN=<n>, VIEW_OPENED=yes|no.
# Exit: 0 done, 2 usage, 10 unknown note, 20 vault resolution or python3 failed.
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"
# shellcheck source=lore-links.sh
. "$HOOK_DIR/lore-links.sh"

VIEW_USAGE="usage: lore view [--cold] [--no-open] [--out <file>] | lore links <file> | lore near <file> [--depth <n>] | lore find <text> [--cold] [--all] [--vault <dir>]"
LIMIT=50
VAULT=""; COLD=no; ALL=no; DEPTH=2; NOOPEN=no; OUT=""

resolve_vault() {
  if [ -z "$VAULT" ]; then lore_resolve || exit 20; VAULT="$VAULT_PATH"; fi
  [ -d "$VAULT" ] || lore_fail 20 "vault not found: $VAULT"
  VAULT="$(cd "$VAULT" && pwd -P)"
}

# The cache directory of one vault: outside the vault, so nothing tracked is written.
view_dir() {
  local base="${LORE_VIEW_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/lore/view}" h
  h="$(printf '%s' "$VAULT" | cksum | cut -d' ' -f1)"
  mkdir -p "$base/$h" 2>/dev/null || lore_fail 20 "cannot create $base/$h"
  printf '%s\n' "$base/$h"
}

# One awk pass over the notes: FILE<TAB>title<TAB>tags. Title: frontmatter `title`, else the
# first `# ` heading outside code, else the file name. Tags: inline list or block list.
TITLES_AWK='
function clean(v) {
  sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v)
  if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2)
  gsub(/\t/, " ", v); return v
}
function flush(   t, b) {
  if (fn == "") return
  t = title; if (t == "") t = head
  if (t == "") { t = fn; sub(/^.*\//, "", t); sub(/\.md$/, "", t) }
  printf "%s\t%s\t%s\n", fn, t, tags
}
FNR == 1 { flush(); fn = FILENAME; title = ""; head = ""; tags = ""; fm = 0; fence = 0; intags = 0
           if ($0 ~ /^---[ \t\r]*$/) { fm = 1; next } }
{
  line = $0; sub(/\r$/, "", line)
  if (fm) {
    if (line ~ /^(---|\.\.\.)[ \t]*$/) { fm = 0; next }
    if (intags && line ~ /^[ \t]+-[ \t]/) { v = line; sub(/^[ \t]+-[ \t]+/, "", v); v = clean(v); tags = (tags == "" ? v : tags "," v); next }
    intags = 0
    if (line ~ /^title[ \t]*:/ && title == "") { v = line; sub(/^title[ \t]*:/, "", v); title = clean(v) }
    else if (line ~ /^tags[ \t]*:/) {
      v = line; sub(/^tags[ \t]*:/, "", v); v = clean(v)
      if (v == "") intags = 1
      else { gsub(/^\[|\]$/, "", v); gsub(/[ \t]*,[ \t]*/, ",", v); tags = clean(v) }
    }
    next
  }
  if (line ~ /^[ \t]*(```|~~~)/) { fence = !fence; next }
  if (!fence && head == "" && line ~ /^# /) { head = line; sub(/^#[ \t]+/, "", head); head = clean(head) }
}
END { flush() }'

# build_index <vault> <index-file>
build_index() {
  local vault="$1" idx="$2" t rel cold group type base fl=()
  t="$(mktemp -d "${TMPDIR:-/tmp}/lore-view.XXXXXX")" || lore_fail 20 "cannot create a temp dir"
  lore_note_files "$vault" "" --all > "$t/list"
  while IFS= read -r rel; do
    cold=0; lore_note_is_cold "$rel" && cold=1
    base="${rel##*/}"
    case "$rel" in
      projects/*/*) group="${rel#projects/}"; group="${group%%/*}"
        case "$base" in status.md) type=status ;; decisions.md) type=decisions ;; notes.md) type=notes ;; golden.md) type=golden ;; *) type=project-file ;; esac ;;
      */*) group="${rel%%/*}"
        case "$group" in digests) type=digest ;; briefs) type=brief ;; preferences) type=preference ;; knowledge) type=knowledge ;; routines) type=routine ;; *) type=note ;; esac ;;
      *) group="(root)"; type=note ;;
    esac
    # display label only: cold is decided by lore_note_is_cold; untyped cold notes share one label
    if [ "$cold" = 1 ]; then case "$type" in note|project-file) type=cold ;; esac; fi
    printf '%s\t%s\t%s\t%s\n' "$rel" "$cold" "$group" "$type"
  done < "$t/list" > "$t/kinds"
  : > "$t/titles"
  while IFS= read -r rel; do printf '%s\0' "$vault/$rel"; done < "$t/list" | xargs -0 awk "$TITLES_AWK" > "$t/titles"
  lore_link_table "$vault" "$t/list" > "$t/table"
  {
    printf 'V\t1\t%s\n' "$vault"
    awk -F'\t' -v p="$vault/" '
      FILENAME == ARGV[1] { kind[$1] = $2 "\t" $3 "\t" $4; ord[++n] = $1; next }
      FILENAME == ARGV[2] { f = substr($1, length(p) + 1); title[f] = $2; tags[f] = $3; next }
      { if ($4 == "") { b[++nb] = "B\t" $1 "\t" $2 "\t" $3 }
        else if ($4 in kind && $4 != $1 && !(($1 SUBSEP $4) in seen)) { seen[$1, $4] = 1; e[++ne] = "E\t" $1 "\t" $4 "\t" $2 } }
      END {
        for (i = 1; i <= n; i++) { f = ord[i]; printf "N\t%s\t%s\t%s\t%s\n", f, kind[f], title[f], tags[f] }
        for (i = 1; i <= ne; i++) print e[i]
        for (i = 1; i <= nb; i++) print b[i]
      }' "$t/kinds" "$t/titles" "$t/table"
  } > "$t/graph" && mv "$t/graph" "$idx"
  rm -rf "$t"
}

# vault_signature: one line that changes when a note is added, removed, renamed or edited. It is
# the cksum of the sorted "cksum size path" lines, so a same-second edit or a same-count
# replacement is seen, which a mtime or count comparison misses.
vault_signature() {
  local list="$1"
  (cd "$VAULT" && tr '\n' '\0' < "$list" | xargs -0 cksum 2>/dev/null) | LC_ALL=C sort | cksum
}

# ensure_index: sets IDX to a fresh index file; rebuilt only when the signature differs.
ensure_index() {
  local d force="${1:-}" t sig
  d="$(view_dir)"; IDX="$d/graph.tsv"
  t="$(mktemp "${TMPDIR:-/tmp}/lore-view-list.XXXXXX")" || lore_fail 20 "cannot create a temp file"
  # The temp file is removed explicitly below (and on each failure path); no trap stays registered.
  lore_note_files "$VAULT" "" --all > "$t" || { rm -f "$t"; lore_fail 20 "cannot list the vault notes"; }
  sig="$(vault_signature "$t")" || { rm -f "$t"; lore_fail 20 "cannot compute the vault signature"; }
  rm -f "$t"
  if [ "$force" != force ] && [ -f "$IDX" ] && [ -f "$d/graph.sig" ] && [ "$(cat "$d/graph.sig")" = "$sig" ]; then
    return 0
  fi
  build_index "$VAULT" "$IDX" && printf '%s\n' "$sig" > "$d/graph.sig"
}

# note_arg <file>: sets NOTE to the vault-relative path of an indexed note, or exits 10.
note_arg() {
  local f="$1"
  f="${f#"$VAULT"/}"; f="${f#./}"; f="${f#/}"
  if [ ! -f "$VAULT/$f" ] && [ -f "$1" ]; then f="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"; f="${f#"$VAULT"/}"; fi
  awk -F'\t' -v f="$f" '$1 == "N" && $2 == f { found = 1 } END { exit !found }' "$IDX" || lore_fail 10 "not a note of the vault: $1"
  NOTE="$f"
}

# emit_capped <file of lines>: prints at most LIMIT lines unless --all; the rest is counted on stderr.
emit_capped() {
  local n
  n="$(wc -l < "$1" | tr -d ' ')"
  if [ "$ALL" = yes ] || [ "$n" -le "$LIMIT" ]; then cat "$1"
  else head -n "$LIMIT" "$1"; echo "$((n - LIMIT)) more results; use --all" >&2; fi
}

parse_opts() {  # sets ARG1 and the globals
  ARG1=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --vault) [ $# -ge 2 ] || lore_fail 2 "$VIEW_USAGE"; VAULT="$2"; shift 2 ;;
      --cold) COLD=yes; shift ;;
      --all) ALL=yes; shift ;;
      --no-open) NOOPEN=yes; shift ;;
      --out) [ $# -ge 2 ] || lore_fail 2 "$VIEW_USAGE"; OUT="$2"; shift 2 ;;
      --depth) [ $# -ge 2 ] || lore_fail 2 "$VIEW_USAGE"; DEPTH="$2"; shift 2 ;;
      -*) lore_fail 2 "$VIEW_USAGE" ;;
      *) [ -z "$ARG1" ] || lore_fail 2 "$VIEW_USAGE"; ARG1="$1"; shift ;;
    esac
  done
  case "$DEPTH" in ''|*[!0-9]*) lore_fail 2 "--depth is a number" ;; esac
}

cmd_links() {
  local t
  parse_opts "$@"; [ -n "$ARG1" ] || lore_fail 2 "$VIEW_USAGE"
  resolve_vault; ensure_index; note_arg "$ARG1"
  t="$(mktemp "${TMPDIR:-/tmp}/lore-view.XXXXXX")" || lore_fail 20 "cannot create a temp file"
  awk -F'\t' -v f="$NOTE" -v cold="$COLD" '
    $1 == "N" { c[$2] = $3; ti[$2] = $6; next }
    $1 == "E" && $2 == f && (cold == "yes" || c[$3] != 1) { print "LINK_OUT=" $3 "|" ti[$3] }
    $1 == "E" && $3 == f && (cold == "yes" || c[$2] != 1) { print "LINK_IN=" $2 "|" ti[$2] }
    $1 == "B" && $2 == f { print "LINK_BROKEN=" $4 "|" $3 }' "$IDX" | LC_ALL=C sort > "$t"
  emit_capped "$t"; rm -f "$t"
}

cmd_near() {
  local t
  parse_opts "$@"; [ -n "$ARG1" ] || lore_fail 2 "$VIEW_USAGE"
  resolve_vault; ensure_index; note_arg "$ARG1"
  t="$(mktemp "${TMPDIR:-/tmp}/lore-view.XXXXXX")" || lore_fail 20 "cannot create a temp file"
  awk -F'\t' -v f="$NOTE" -v depth="$DEPTH" -v cold="$COLD" '
    $1 == "N" { c[$2] = $3; ti[$2] = $6; next }
    $1 == "E" { adj[$2] = adj[$2] "\t" $3; adj[$3] = adj[$3] "\t" $2 }
    END {
      dist[f] = 0; q[1] = f; h = 1; tl = 1
      while (h <= tl) {
        x = q[h++]; if (dist[x] >= depth) continue
        n = split(adj[x], a, "\t")
        for (i = 2; i <= n; i++) { y = a[i]
          if (y in dist) continue
          if (cold != "yes" && c[y] == 1) continue
          dist[y] = dist[x] + 1; q[++tl] = y }
      }
      for (y in dist) if (y != f) print "NEAR=" dist[y] "|" y "|" ti[y]
    }' "$IDX" | LC_ALL=C sort > "$t"
  emit_capped "$t"; rm -f "$t"
}

cmd_find() {
  local t
  parse_opts "$@"; [ -n "$ARG1" ] || lore_fail 2 "$VIEW_USAGE"
  resolve_vault; ensure_index
  t="$(mktemp "${TMPDIR:-/tmp}/lore-view.XXXXXX")" || lore_fail 20 "cannot create a temp file"
  awk -F'\t' -v q="$ARG1" -v cold="$COLD" '
    BEGIN { q = tolower(q) }
    $1 == "N" && (cold == "yes" || $3 != 1) {
      r = 9
      if (index(tolower($6), q)) r = 1
      else if (index(tolower($7), q)) r = 2
      else if (index(tolower($2), q)) r = 3
      if (r < 9) print r "\t" $2 "\t" "FOUND=" $2 "|" $6 "|" $5
    }' "$IDX" | LC_ALL=C sort -t "$(printf '\t')" -k1,1n -k2,2 | cut -f3 > "$t"
  emit_capped "$t"; rm -f "$t"
}

cmd_view() {
  local d page opened=no opener nn ne nb
  parse_opts "$@"
  resolve_vault; ensure_index force
  d="$(view_dir)"; page="${OUT:-$d/vault-view.html}"
  command -v python3 >/dev/null 2>&1 || lore_fail 20 "python3 is needed to write the page"
  python3 -I "$HOOK_DIR/lore-view-page.py" "$IDX" "$HOOK_DIR/lore-view-template.html" "$page" "$COLD" >/dev/null \
    || lore_fail 20 "cannot write the page: $page"
  nn="$(awk -F'\t' '$1 == "N" { n++ } END { print n + 0 }' "$IDX")"
  ne="$(awk -F'\t' '$1 == "E" { n++ } END { print n + 0 }' "$IDX")"
  nb="$(awk -F'\t' '$1 == "B" { n++ } END { print n + 0 }' "$IDX")"
  if [ "$NOOPEN" != yes ]; then
    for opener in open xdg-open; do
      if command -v "$opener" >/dev/null 2>&1; then "$opener" "$page" >/dev/null 2>&1 && opened=yes; break; fi
    done
  fi
  lore_emit VIEW_PAGE "$page"
  lore_emit VIEW_NODES "$nn"
  lore_emit VIEW_EDGES "$ne"
  lore_emit VIEW_BROKEN "$nb"
  lore_emit VIEW_OPENED "$opened"
}

VERB="${1:-}"; [ $# -gt 0 ] && shift
case "$VERB" in
  view)  cmd_view "$@" ;;
  links) cmd_links "$@" ;;
  near)  cmd_near "$@" ;;
  find)  cmd_find "$@" ;;
  *) lore_fail 2 "usage: lore-view.sh <view|links|near|find> ..." ;;
esac
