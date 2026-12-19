#!/usr/bin/env bash
# lore-notes.sh -- `lore notes` and `lore read` (#822): read the vault in layers, so a session
# opens only the text it needs. Both verbs are read-only. Contract: SCRIPT_CONTRACT.md. Bash 3.2.
#
# Usage: lore-notes.sh notes [<project>] [--all] [--propose] [--vault <dir>]
#        lore-notes.sh read <file>[#<anchor-or-heading>] [--rules] [--vault <dir>]
#
# notes <project>: one NOTE line per hot note under projects/<project>/ and no note text:
#   NOTE=<path>|<description>|<links out>|<links in>   then NOTES_TOTAL=<shown>|<cold hidden>
#   Links count distinct notes of the vault: out = notes this one links to, in = notes (cold ones
#   too) that link to it; a link to itself does not count. The tier filter is
#   lore_note_is_cold (lore-common.sh); --all lists the cold notes as well.
# notes (no project): one NOTE_PROJECT=<project>|<notes shown>|<cold hidden>|<description of
#   its status.md> line per project.
# notes --propose [<project>]: for each hot note that needs a description and has none,
#   NOTE_PROPOSE=<path>|<proposal> (the first sentence of its text, at most 20 words). Writes
#   nothing: the human or Lore adds the line to the frontmatter. `lore check` reports the gap.
#
# read <file>#<anchor>: prints the section from that heading up to the next heading of the same
#   or a higher level. <anchor> is a GitHub-style slug of the heading, an explicit id (an
#   `<a id="x">` line under the heading or a `{#x}` suffix) or the heading text. Unknown anchor:
#   exit 2, ANCHOR=<id>|<level>|<heading> lines on stdout list the ones that exist.
# read <file> --rules: prints only the active `[rule]` entries of a decisions file (heading
#   `## [date] [rule] ...`, no `Superseded by:` line; `Superseded in part by:` stays active).
# The printed text of `read` is the note text itself, not KEY=value lines (SCRIPT_CONTRACT.md).
# <file> is a path, or a path inside the vault.
# Exit: 0 done, 2 usage or unknown anchor, 10 no such file, 20 vault resolution failed.
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"
# shellcheck source=lore-links.sh
. "$HOOK_DIR/lore-links.sh"

NOTES_USAGE="usage: lore notes [<project>] [--all] [--propose] [--vault <dir>]"
READ_USAGE="usage: lore read <file>[#<anchor-or-heading>] [--rules] [--vault <dir>]"

resolve_vault() {
  if [ -z "$VAULT" ]; then lore_resolve || exit 20; VAULT="$VAULT_PATH"; fi
  [ -d "$VAULT" ] || lore_fail 20 "vault not found: $VAULT"
}

# --- notes ----------------------------------------------------------------------------

# edges <vault> <tmp>: write <tmp>/edges, one `<from>\t<to>` line per distinct link between two
# vault notes (vault-relative paths). Links are read from every note, cold ones included.
edges() {
  local vault="$1" t="$2" rel f raw d tgt res
  : > "$t/raw"
  while IFS= read -r rel; do
    f="$vault/$rel"
    grep -o -E '\[[^]]*\]\([^)]*\)|\[\[[^]]+\]\]' "$f" 2>/dev/null | while IFS= read -r raw; do
      lore_link_parse "$raw" | while IFS="$(printf '\t')" read -r tgt _ _; do
        tgt="${tgt%%#*}"; tgt="${tgt%%\?*}"
        [ -n "$tgt" ] && printf '%s\t%s\t%s\n' "$(dirname "$rel")" "$tgt" "$rel"
      done
    done >> "$t/raw"
  done < "$t/all"
  # Resolve each distinct (directory, target) pair once.
  : > "$t/res"
  cut -f1,2 "$t/raw" | LC_ALL=C sort -u | while IFS="$(printf '\t')" read -r d tgt; do
    res="$(lore_link_resolve "$vault" "$vault/$d/_" "$tgt" 2>/dev/null)" || continue
    res="${res#"$(cd "$vault" && pwd -P)"/}"
    printf '%s\t%s\t%s\n' "$d" "$tgt" "$res"
  done > "$t/res"
  awk -F'\t' 'NR == FNR { r[$1 "\t" $2] = $3; next }
    { k = $1 "\t" $2; if ((k in r) && r[k] != $3) print $3 "\t" r[k] }' "$t/res" "$t/raw" | LC_ALL=C sort -u > "$t/edges"
}

# propose_text <file>: the first sentence of the note's text, at most 20 words; the title when
# the note has no text.
propose_text() {
  awk '
    NR == 1 && /^---[ \t\r]*$/ { fm = 1; next }
    fm { if ($0 ~ /^(---|\.\.\.)[ \t\r]*$/) fm = 0; else if ($0 ~ /^title[ \t]*:/ && title == "") { title = $0; sub(/^title[ \t]*:[ \t]*/, "", title); gsub(/^["\047]|["\047\r]$/, "", title) } ; next }
    /^```/ { fence = !fence; next }
    fence { next }
    /^#/ { if (head == "") { head = $0; sub(/^#+[ \t]*/, "", head) } ; next }
    /^[ \t\r]*$/ || /^(---|\|)/ || /^[ \t]*</ { next }
    text == "" { s = $0; sub(/^[ \t>*-]+/, "", s); gsub(/\r/, "", s); gsub(/[*_`]/, "", s); text = s }
    END {
      s = (text != "") ? text : ((title != "") ? title : head)
      if (match(s, /[.!?]( |$)/)) s = substr(s, 1, RSTART)
      n = split(s, w, /[ \t]+/); out = ""
      for (i = 1; i <= n && i <= 20; i++) out = out (i > 1 ? " " : "") w[i]
      gsub(/\|/, "/", out); print out
    }' "$1"
}

cmd_notes() {
  local project="" all=no propose=no t rel d desc out inn tot hidden name cn xargs_args
  VAULT=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --vault) [ $# -ge 2 ] || lore_fail 2 "$NOTES_USAGE"; VAULT="$2"; shift 2 ;;
      --all) all=yes; shift ;;
      --propose) propose=yes; shift ;;
      -*) lore_fail 2 "$NOTES_USAGE" ;;
      *) [ -z "$project" ] || lore_fail 2 "$NOTES_USAGE"; project="$1"; shift ;;
    esac
  done
  case "$project" in */*|..) lore_fail 2 "project is a name, not a path: $project" ;; esac
  resolve_vault
  [ -z "$project" ] || [ -d "$VAULT/projects/$project" ] || lore_fail 2 "no such project: $project"
  t="$(mktemp -d "${TMPDIR:-/tmp}/lore-notes.XXXXXX")" || lore_fail 20 "cannot create a temp dir"
  # shellcheck disable=SC2064
  trap "rm -rf '$t'" EXIT

  if [ "$propose" = yes ]; then
    if [ -n "$project" ]; then lore_note_files "$VAULT" "projects/$project" > "$t/list"
    else lore_note_files "$VAULT" > "$t/list"; fi
    while IFS= read -r rel; do
      lore_note_needs_description "$rel" && printf '%s/%s\n' "$VAULT" "$rel"
    done < "$t/list" > "$t/need"
    [ -s "$t/need" ] || return 0
    xargs_args=()
    while IFS= read -r rel; do xargs_args[${#xargs_args[@]}]="$rel"; done < "$t/need"
    lore_note_descriptions "${xargs_args[@]}" > "$t/desc"
    while IFS= read -r rel; do
      d="$(awk -F'\t' -v f="$rel" '$1 == f { print $2 }' "$t/desc")"
      [ -z "$d" ] || continue
      lore_emit NOTE_PROPOSE "${rel#"$VAULT"/}|$(propose_text "$rel")"
    done < "$t/need"
    return 0
  fi

  if [ -z "$project" ]; then
    for name in "$VAULT"/projects/*/; do
      [ -d "$name" ] || continue
      name="${name%/}"; name="${name##*/}"
      tot=0; hidden=0
      while IFS= read -r rel; do
        if lore_note_is_cold "$rel"; then hidden=$((hidden+1)); [ "$all" = yes ] && tot=$((tot+1))
        else tot=$((tot+1)); fi
      done <<EOT
$(lore_note_files "$VAULT" "projects/$name" --all)
EOT
      [ "$all" = yes ] && hidden=0
      desc=""
      [ -f "$VAULT/projects/$name/status.md" ] && desc="$(lore_note_descriptions "$VAULT/projects/$name/status.md" | cut -f2)"
      lore_emit NOTE_PROJECT "$name|$tot|$hidden|$(printf '%s' "$desc" | tr '|' '/')"
    done
    return 0
  fi

  # One project: the notes, their descriptions and their link counts.
  lore_note_files "$VAULT" "" --all > "$t/all"
  if [ "$all" = yes ]; then lore_note_files "$VAULT" "projects/$project" --all > "$t/list"
  else lore_note_files "$VAULT" "projects/$project" > "$t/list"; fi
  hidden=0
  if [ "$all" != yes ]; then
    hidden=$(( $(lore_note_files "$VAULT" "projects/$project" --all | wc -l) - $(wc -l < "$t/list") ))
  fi
  edges "$VAULT" "$t"
  # Descriptions of the listed notes.
  xargs_args=()
  while IFS= read -r rel; do xargs_args[${#xargs_args[@]}]="$VAULT/$rel"; done < "$t/list"
  : > "$t/desc"
  [ "${#xargs_args[@]}" -gt 0 ] && lore_note_descriptions "${xargs_args[@]}" > "$t/desc"
  cn=0
  while IFS= read -r rel; do
    desc="$(awk -F'\t' -v f="$VAULT/$rel" '$1 == f { print $2; exit }' "$t/desc" | tr '|' '/')"
    out="$(awk -F'\t' -v f="$rel" '$1 == f { n++ } END { print n + 0 }' "$t/edges")"
    inn="$(awk -F'\t' -v f="$rel" '$2 == f { n++ } END { print n + 0 }' "$t/edges")"
    lore_emit NOTE "$rel|$desc|$out|$inn"
    cn=$((cn+1))
  done < "$t/list"
  lore_emit NOTES_TOTAL "$cn|$hidden"
}

# --- read -----------------------------------------------------------------------------

# One awk program, run over the file twice. Pass 1 collects the headings (outside fenced code)
# with their slug, explicit id and end line; pass 2 prints the lines of the chosen heading.
# -v want=<anchor>  -v mode=list|section
READ_AWK='
function slug(t,   s) {
  s = tolower(t); gsub(/`/, "", s); gsub(/[^a-z0-9 _-]/, "", s); gsub(/ /, "-", s); return s
}
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
NR == FNR {
  line = $0; sub(/\r$/, "", line)
  if (line ~ /^[ \t]*(```|~~~)/) { fence = !fence; if (nh > 0 && pend == FNR - 1) pend = 0; next }
  if (!fence && line ~ /^#+[ \t]+/ && match(line, /^#+/) && RLENGTH <= 6) {
    lvl = RLENGTH; txt = substr(line, RLENGTH + 1); txt = trim(txt)
    sub(/[ \t]+#+$/, "", txt)
    eid = ""
    if (match(txt, /[ \t]*\{#[^}]+\}$/)) { eid = substr(txt, RSTART, RLENGTH); sub(/^[ \t]*\{#/, "", eid); sub(/\}$/, "", eid); txt = substr(txt, 1, RSTART - 1) }
    nh++; HL[nh] = FNR; HV[nh] = lvl; HT[nh] = txt; HI[nh] = eid
    s = slug(txt); c = seen[s]++
    HS[nh] = (c == 0) ? s : s "-" c
    pend = FNR
    next
  }
  if (pend && FNR == pend + 1 && match(line, /^<a[ \t]+(id|name)="[^"]+"/)) {
    a = substr(line, RSTART, RLENGTH); sub(/^<a[ \t]+(id|name)="/, "", a); sub(/"$/, "", a)
    HI[nh] = (HI[nh] == "") ? a : HI[nh]
  }
  pend = 0
  next
}
FNR == 1 {
  total = NR - 1
  for (i = 1; i <= nh; i++) {
    HE[i] = total
    for (j = i + 1; j <= nh; j++) if (HV[j] <= HV[i]) { HE[i] = HL[j] - 1; break }
  }
  pick = 0
  if (mode == "section") {
    for (i = 1; i <= nh && !pick; i++) if (HI[i] != "" && HI[i] == want) pick = i
    for (i = 1; i <= nh && !pick; i++) if (HS[i] == want) pick = i
    for (i = 1; i <= nh && !pick; i++) if (tolower(HT[i]) == tolower(want)) pick = i
    if (!pick) {
      for (i = 1; i <= nh; i++) {
        printf "ANCHOR=%s|%d|%s\n", HS[i], HV[i], HT[i]
        if (HI[i] != "") printf "ANCHOR=%s|%d|%s\n", HI[i], HV[i], HT[i]
      }
      exit 3
    }
  } else {
    for (i = 1; i <= nh; i++) {
      printf "ANCHOR=%s|%d|%s\n", HS[i], HV[i], HT[i]
      if (HI[i] != "") printf "ANCHOR=%s|%d|%s\n", HI[i], HV[i], HT[i]
    }
    exit 0
  }
}
mode == "section" && FNR >= HL[pick] && FNR <= HE[pick] { print }
'

# rules <file>: the active [rule] entries of a decisions file.
READ_RULES_AWK='
function flush() { if (cur != "" && isrule && !sup) { if (out) print ""; printf "%s", cur; out = 1 } cur = ""; isrule = 0; sup = 0 }
{
  line = $0; sub(/\r$/, "", line)
  if (line ~ /^[ \t]*(```|~~~)/) fence = !fence
  if (!fence && line ~ /^## /) { flush(); cur = line "\n"; isrule = (line ~ /^## \[[0-9-]+\] \[rule\]/); next }
  if (cur == "") next
  if (!fence && line ~ /^Superseded by:/) sup = 1
  cur = cur line "\n"
}
END { flush() }
'

cmd_read() {
  local arg="" rules=no file anchor="" found="" rc t
  VAULT=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --vault) [ $# -ge 2 ] || lore_fail 2 "$READ_USAGE"; VAULT="$2"; shift 2 ;;
      --rules) rules=yes; shift ;;
      -*) lore_fail 2 "$READ_USAGE" ;;
      *) [ -z "$arg" ] || lore_fail 2 "$READ_USAGE"; arg="$1"; shift ;;
    esac
  done
  [ -n "$arg" ] || lore_fail 2 "$READ_USAGE"
  file="${arg%%#*}"
  case "$arg" in *'#'*) anchor="${arg#*#}" ;; esac
  [ -n "$file" ] || lore_fail 2 "$READ_USAGE"
  case "$arg" in *'#') lore_fail 2 "empty anchor after #" ;; esac
  [ "$rules" = no ] || [ -z "$anchor" ] || lore_fail 2 "--rules takes a file, not an anchor"
  if [ -f "$file" ]; then found="$file"
  else
    resolve_vault
    [ -f "$VAULT/$file" ] && found="$VAULT/$file"
  fi
  [ -n "$found" ] || lore_fail 10 "no such file: $file"

  if [ "$rules" = yes ]; then
    awk "$READ_RULES_AWK" "$found"
    return 0
  fi
  if [ -z "$anchor" ]; then cat "$found"; return 0; fi
  rc=0
  awk -v mode=section -v want="$anchor" "$READ_AWK" "$found" "$found" || rc=$?
  if [ "$rc" = 3 ]; then
    lore_fail 2 "no anchor '$anchor' in $file; the anchors that exist are on stdout (ANCHOR=<id>|<level>|<heading>)"
  fi
  return "$rc"
}

VERB="${1:-}"; [ $# -gt 0 ] && shift
case "$VERB" in
  notes) cmd_notes "$@" ;;
  read)  cmd_read "$@" ;;
  *) lore_fail 2 "usage: lore-notes.sh <notes|read> ..." ;;
esac
