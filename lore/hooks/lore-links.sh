#!/usr/bin/env bash
# lore-links.sh - link helpers for Lore (sourced, never executed). Bash 3.2.
#   lore_link_parse   <text>                       TARGET<TAB>TEXT<TAB>FORM per link
#   lore_link_resolve <vault> <from-file> <target> absolute path inside the vault
#   lore_link_scan    <file>...                    FILE<TAB>LINE<TAB>RAW per wikilink
#   lore_link_extract <file>...                    FILE<TAB>LINE<TAB>TARGET per CommonMark note link (#821)
# Reused by orient, checkpoint, vault-check and the wikilink converter (#681).

# Matches [[p]], [[p|t]], [[p\|t]] (group 1) or [t](target) / [t](<target>) (groups 2, 3).
_LORE_LINK_RE='\[\[([^]]+)\]\]|\[([^]]*)\]\((<[^>]*>|[^)[:space:]]*)[^)]*\)'
_LORE_SCHEME_RE='^[A-Za-z][A-Za-z0-9+.-]*:'

lore_link_parse() {
  local rest="$1" m t x tab=$'\t'
  while [[ "$rest" =~ $_LORE_LINK_RE ]]; do
    m="${BASH_REMATCH[0]}"
    if [ -n "${BASH_REMATCH[1]}" ]; then
      t="${BASH_REMATCH[1]}"; x=""
      case "$t" in
        *'\|'*) x="${t#*\\|}"; t="${t%%\\|*}" ;;
        *'|'*)  x="${t#*|}";   t="${t%%|*}" ;;
      esac
      _lore_link_emit "$t" "$x" wiki
    else
      t="${BASH_REMATCH[3]}"
      case "$t" in '<'*'>') t="${t#<}"; t="${t%>}" ;; esac
      _lore_link_emit "$t" "${BASH_REMATCH[2]}" md
    fi
    rest="${rest#*"$m"}"
  done
  return 0
}

_lore_link_emit() {  # target text form: skip empty, anchors and URL schemes
  local t="$1"
  [ -n "$t" ] || return 0
  case "$t" in '#'*) return 0 ;; esac
  [[ "$t" =~ $_LORE_SCHEME_RE ]] && return 0
  printf '%s\t%s\t%s\n' "$t" "$2" "$3"
}

lore_link_resolve() {
  local vault="$1" from="$2" target="$3" vp base rel seg path cand out="" d n
  [ -n "$target" ] || return 1
  vp="$(cd "$vault" 2>/dev/null && pwd -P)" || return 1
  case "$target" in
    /*) base="$vp"; rel="$target" ;;
    *)  base="$(cd "$(dirname "$from")" 2>/dev/null && pwd -P)" || return 1
        case "$base" in "$vp"|"$vp"/*) ;; *) return 1 ;; esac
        rel="$target" ;;
  esac
  # Lexical normalisation of base/rel; a ".." that climbs above the vault fails.
  path="${base#"$vp"}/$rel"
  local IFS=/
  for seg in $path; do
    case "$seg" in
      ''|.) ;;
      ..) [ -n "$out" ] || return 1; out="${out%/*}" ;;
      *) out="$out/$seg" ;;
    esac
  done
  cand="$vp$out"
  [ -n "$out" ] || return 1
  if [ ! -f "$cand" ]; then
    case "${out##*/}" in *.*) return 1 ;; esac
    cand="$cand.md"; [ -f "$cand" ] || return 1
  fi
  # Physical containment: a symlinked dir or file must not leave the vault.
  d="$(cd "$(dirname "$cand")" 2>/dev/null && pwd -P)" || return 1
  case "$d" in "$vp"|"$vp"/*) ;; *) return 1 ;; esac
  n=0
  while [ -L "$cand" ] && [ "$n" -lt 10 ]; do
    cand="$(readlink "$cand")"
    case "$cand" in /*) ;; *) cand="$d/$cand" ;; esac
    d="$(cd "$(dirname "$cand")" 2>/dev/null && pwd -P)" || return 1
    cand="$d/$(basename "$cand")"
    case "$d" in "$vp"|"$vp"/*) ;; *) return 1 ;; esac
    n=$((n+1))
  done
  [ -f "$cand" ] || return 1
  printf '%s\n' "$cand"
}

# The code-aware prefix shared by every scan: sets `line` to the text outside fenced code blocks
# and inline code spans, and skips the lines inside a fence. One definition (#821).
_LORE_AWK_PROSE='
    FNR == 1 { fence = "" }
    {
      line = $0
      if (match(line, /^ ? ? ?(```+|~~~+)/)) {
        s = substr(line, RSTART, RLENGTH); gsub(/^ +/, "", s); c = substr(s, 1, 1)
        if (fence == "") { fence = c; next }
        if (fence == c) { fence = ""; next }
      }
      if (fence != "") next
      gsub(/`[^`]*`/, "", line)
    }'

# _lore_awk_files <program> <file>...: runs awk over the files through xargs -0, so a vault of
# thousands of notes never reaches ARG_MAX in one exec (#841). Batches of LORE_LINK_BATCH files
# (default 200); xargs also splits by size. Every file is a fresh awk input, so FNR and the
# fence reset in _LORE_AWK_PROSE hold per file whatever the batching.
_lore_awk_files() {
  local prog="$1"; shift
  local batch="${LORE_LINK_BATCH:-200}"
  case "$batch" in ''|*[!0-9]*|0*) batch=200 ;; esac   # anything but a positive integer: default
  printf '%s\0' "$@" | xargs -0 -n "$batch" awk "$prog"
}

lore_link_scan() {
  local f fl=()
  for f in "$@"; do [ -f "$f" ] && fl[${#fl[@]}]="$f"; done
  [ "${#fl[@]}" -gt 0 ] || return 0
  _lore_awk_files "$_LORE_AWK_PROSE"'
    {
      while (match(line, /\[\[[^]]+\]\]/)) {
        printf "%s\t%d\t%s\n", FILENAME, FNR, substr(line, RSTART, RLENGTH)
        line = substr(line, RSTART + RLENGTH)
      }
    }' "${fl[@]}"
}

# lore_link_extract <file>...: FILE<TAB>LINE<TAB>TARGET per CommonMark link to a note, outside
# fenced code blocks and inline code spans (a link in code is an example, not a link). TARGET is
# the link target without fragment or query, as written (root-relative or relative); only targets
# ending in .md are listed. Anchors and URL schemes are skipped, as in lore_link_parse. The one
# extractor for `lore check` (BROKEN_LINK), `lore notes` and the `lore view` index (#821).
lore_link_extract() {
  local f fl=()
  for f in "$@"; do [ -f "$f" ] && fl[${#fl[@]}]="$f"; done
  [ "${#fl[@]}" -gt 0 ] || return 0
  _lore_awk_files "$_LORE_AWK_PROSE"'
    {
      while (match(line, /\[[^]]*\]\((<[^>]*>|[^) \t]*)[^)]*\)/)) {
        m = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
        t = m; sub(/^\[[^]]*\]\(/, "", t)
        if (substr(t, 1, 1) == "<") { sub(/^</, "", t); sub(/>.*$/, "", t) }
        else sub(/[ \t)].*$/, "", t)
        if (t == "" || substr(t, 1, 1) == "#" || t ~ /^[A-Za-z][A-Za-z0-9+.-]*:/) continue
        sub(/#.*$/, "", t); sub(/\?.*$/, "", t)
        if (t ~ /\.md$/) printf "%s\t%d\t%s\n", FILENAME, FNR, t
      }
    }' "${fl[@]}"
}

# lore_link_table <vault> <list>: FROM<TAB>LINE<TAB>TARGET<TAB>RESOLVED per CommonMark note link
# (lore_link_extract) of the notes named in <list> (a file of vault-relative paths, one per line).
# FROM and RESOLVED are vault-relative; RESOLVED is empty for a broken link (lore_link_resolve
# fails). Each distinct (directory, target) pair is resolved once. The one table behind
# `lore check` (BROKEN_LINK), `lore notes` (link counts) and the `lore view` index (#821).
lore_link_table() {
  local vault="$1" list="$2" vp t rel d tgt res fl=() tab=$'\t'
  vp="$(cd "$vault" 2>/dev/null && pwd -P)" || return 1
  t="$(mktemp -d "${TMPDIR:-/tmp}/lore-links.XXXXXX")" || return 1
  while IFS= read -r rel; do fl[${#fl[@]}]="$vault/$rel"; done < "$list"
  [ "${#fl[@]}" -gt 0 ] || { rm -rf "$t"; return 0; }
  lore_link_extract "${fl[@]}" | awk -F'\t' -v p="$vault/" 'BEGIN { OFS = "\t" }
    { f = substr($1, length(p) + 1); d = f; if (!sub(/\/[^\/]*$/, "", d)) d = "."; print f, $2, $3, d }' > "$t/raw"
  cut -f3,4 "$t/raw" | LC_ALL=C sort -u | while IFS="$tab" read -r tgt d; do
    res="$(lore_link_resolve "$vault" "$vault/$d/_" "$tgt" 2>/dev/null)" || res=""
    printf '%s\t%s\t%s\n' "$d" "$tgt" "${res#"$vp"/}"
  done > "$t/res"
  awk -F'\t' 'BEGIN { OFS = "\t" } NR == FNR { r[$1 "\t" $2] = $3; next }
    { print $1, $2, $3, r[$4 "\t" $3] }' "$t/res" "$t/raw"
  rm -rf "$t"
}
