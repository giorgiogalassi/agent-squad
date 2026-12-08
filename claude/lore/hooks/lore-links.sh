#!/usr/bin/env bash
# lore-links.sh - link helpers for Lore (sourced, never executed). Bash 3.2.
#   lore_link_parse   <text>                       TARGET<TAB>TEXT<TAB>FORM per link
#   lore_link_resolve <vault> <from-file> <target> absolute path inside the vault
#   lore_link_scan    <file>...                    FILE<TAB>LINE<TAB>RAW per wikilink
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

lore_link_scan() {
  local f fl=()
  for f in "$@"; do [ -f "$f" ] && fl[${#fl[@]}]="$f"; done
  [ "${#fl[@]}" -gt 0 ] || return 0
  awk '
    FNR == 1 { fence = ""; ch = "" }
    {
      line = $0
      if (match(line, /^ ? ? ?(```+|~~~+)/)) {
        s = substr(line, RSTART, RLENGTH); gsub(/^ +/, "", s); c = substr(s, 1, 1)
        if (fence == "") { fence = c; next }
        if (fence == c) { fence = ""; next }
      }
      if (fence != "") next
      gsub(/`[^`]*`/, "", line)
      while (match(line, /\[\[[^]]+\]\]/)) {
        printf "%s\t%d\t%s\n", FILENAME, FNR, substr(line, RSTART, RLENGTH)
        line = substr(line, RSTART + RLENGTH)
      }
    }' "${fl[@]}"
}
