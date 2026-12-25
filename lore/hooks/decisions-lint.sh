#!/usr/bin/env bash
# decisions-lint.sh -- one implementation of the decisions.md checks (#327),
# called by the SessionEnd hook (lore-checkpoint.sh), `lore decide`
# (lore-decide.sh) and, later, `lore check` / the SessionStart health block
# (#333). Contract: SCRIPT_CONTRACT.md (stdout is KEY=value lines only,
# one per finding; exit 0 on success even with findings, 2 usage, 20 I/O).
# Exception: check and fix emit findings only, no OUTCOME=/CHANGED= lines;
# callers (lore-checkpoint.sh, lore-decide.sh) consume the finding keys as-is
# and an empty stdout means clean.
#
# Usage:
#   decisions-lint.sh check  <decisions.md> [--new-only]
#   decisions-lint.sh fix    <decisions.md> [--new-only]
#   decisions-lint.sh audit  <decisions.md>        (partial-chain report, read-only)
#   decisions-lint.sh links  <decisions.md> [--apply]   (back-fill entry IDs and marker links, #718)
#   decisions-lint.sh ids    <file|->              (entry and anchor-line IDs, read-only)
#   decisions-lint.sh render                       (KEY=value on stdin -> text)
#
# check is read-only. fix adds the inverse marker to the entry named by a
# Supersedes: / Supersedes in part: line when that entry lacks it (one line
# directly under its heading); it never rewrites or deletes any other text.
# A Supersedes: target is also looked up in decisions-archive.md next to the
# file (lore decide moves fully superseded entries there), so archiving never
# produces DECISIONS_TARGET_NOT_FOUND.
# --new-only restricts the "cites without marker" report to entries absent
# from the file at git HEAD (every entry when the file is not tracked).
#
# Findings (KEY=value):
#   DECISIONS_FILE=missing|empty
#   DECISIONS_BULLETS=<n>                  "- [YYYY-MM-DD]" entries, invisible to the window
#   DECISIONS_MISSING_INVERSE=<entry> -> <target>   (check only)
#   DECISIONS_APPLIED_INVERSE=<entry> -> <target>   (fix only)
#   DECISIONS_TARGET_NOT_FOUND=<entry> names <date> <title>
#   DECISIONS_CITES_WITHOUT_MARKER=<entry> cites [<date>]
#   DECISIONS_MARKER_TARGET_NOT_FOUND=<file>:<line>   (check only) a Supersede[sd] (in part) marker
#                                          whose [date] title matches no heading here or in the archive
#                                          (date plus title prefix, backticks and [rule] ignored;
#                                          `retired: <reason>` markers name no entry and are skipped)
#   DECISIONS_ARCHIVE_UNLINKED=<file>      (check only) decisions-archive.md exists and <file>
#                                          (decisions.md or decisions-archive.md) lacks its link line
#   DECISIONS_LINK_UNRESOLVED=<file>:<line>  (check only) a linked marker whose target file has no
#                                          `<a id>` anchor with that ID
#   DECISIONS_LINK_ONE_WAY=<file>:<line>   (check only) a linked marker whose target entry has no
#                                          marker linking back
#   DECISIONS_PARTIAL_CHAIN=<file>:<line>  (audit only) active entry superseded in part twice or more
#                                          (directly or through a chain of partial supersessions)
#   DECISIONS_OVER_CAP=<n active>          over 60 active entries
#   DECISIONS_OVER_RULE_CAP=<n active>     over 15 active [rule] entries
# Partial supersession: "Supersedes in part:" counts as a marker, its inverse
# is "Superseded in part by:", and only a full "Superseded by:" deactivates.
set -u

die() { echo "$1" >&2; exit "${2:-2}"; }

render() {
  local k v
  while IFS='=' read -r k v; do
    v="${v//\\\\/\\}" # undo the awk esc() doubling of backslashes
    case "$k" in
      DECISIONS_FILE) echo "decisions.md: file is $v" ;;
      DECISIONS_BULLETS) echo "decisions.md: $v entries use '- [YYYY-MM-DD]' bullets, invisible to the decisions window; convert to '## [YYYY-MM-DD]' headings" ;;
      DECISIONS_MISSING_INVERSE) echo "decisions.md: $v lacks the inverse marker; lore decide --supersedes or the next SessionEnd adds it" ;;
      DECISIONS_TARGET_NOT_FOUND) echo "decisions.md: $v matches no entry" ;;
      DECISIONS_CITES_WITHOUT_MARKER) echo "decisions.md: entry $v without a Supersedes marker; run lore decide --supersedes or edit" ;;
      DECISIONS_MARKER_TARGET_NOT_FOUND) echo "$v: the Supersede marker names no heading in decisions.md or decisions-archive.md; fix the [date] title" ;;
      DECISIONS_ARCHIVE_UNLINKED) echo "$v: decisions-archive.md exists but the link line between it and decisions.md is missing; lore decide adds it at the next archiving" ;;
      DECISIONS_LINK_UNRESOLVED) echo "$v: the marker link points at an anchor that does not exist in its target file; fix the link or run lore migrate decision-links" ;;
      DECISIONS_LINK_ONE_WAY) echo "$v: the marker's target has no marker linking back; decisions-lint.sh fix adds it" ;;
      DECISIONS_PARTIAL_CHAIN) echo "$v: entry superseded in part more than once; consolidate with lore decide --in-part --restates --supersedes" ;;
      DECISIONS_OVER_CAP) echo "decisions.md: over cap ($v active, max 60); supersede or archive" ;;
      DECISIONS_OVER_RULE_CAP) echo "decisions.md: over rule cap ($v active [rule], max 15); supersede one" ;;
    esac
  done
}

# AWKLIB: awk helpers shared by lint, audit, linkcheck and links (one owner for the matching rules).
AWKLIB='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
# strip_scope: drop the last balanced "(...)" group at the end of a target title when it
# follows a space; matching is by prefix, so a title with its own parentheses survives.
function strip_scope(t,   i, depth, c) {
  if (substr(t, length(t), 1) != ")") return t
  depth = 0
  for (i = length(t); i >= 1; i--) {
    c = substr(t, i, 1)
    if (c == ")") depth++
    else if (c == "(") { depth--; if (depth == 0) break }
  }
  if (i > 1 && depth == 0 && substr(t, i - 1, 1) == " ") return trim(substr(t, 1, i - 1))
  return t
}
function nrm(t) { gsub(/`/, "", t); sub(/^\[rule\] */, "", t); return t }
# lk_match: heading (ed, et) has date d and a title starting with t (backticks and [rule] ignored).
function lk_match(d, t, ed, et,   nt) { nt = nrm(t); return ed == d && (nt == "" || index(nrm(et), nt) == 1) }
# unlink: "[[d] title](/p/f.md#id) (scope)" -> "[d] title (scope)"; any other text as it is.
function unlink(b) {
  if (b ~ /^\[\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\] / && match(b, /\]\(\/[^) ]*\.md#[^) ]*\)/))
    return substr(b, 2, RSTART - 2) substr(b, RSTART + RLENGTH)
  return b
}
# slug: first 6 words of a title, lowercased, [a-z0-9-] only; [rule] and backticks dropped.
function slug(t,   n, w, i, s, out, c) {
  t = tolower(nrm(t)); n = split(t, w, /[ \t]+/); out = ""; c = 0
  for (i = 1; i <= n && c < 6; i++) {
    s = w[i]; gsub(/[^a-z0-9-]/, "", s)
    if (s == "") continue
    out = out (c ? "-" : "") s; c++
  }
  return out == "" ? "entry" : out
}
'

# keys <file>: "date title" per entry heading ([rule] tag and trailing space dropped).
keys() {
  grep -E '^## \[[0-9]{4}-[0-9]{2}-[0-9]{2}\]' "$1" 2>/dev/null \
    | sed -E 's/^## \[([0-9-]+)\] *(\[rule\] *)?/\1 /; s/[[:space:]]+$//'
}

# new_keys <file>: "|key|key|" of entries not present at git HEAD, or ALL.
new_keys() {
  local f="$1" dir rel old oldf cur
  dir="$(cd "$(dirname "$f")" && pwd)"
  rel="$(git -C "$dir" ls-files --full-name -- "$(basename "$f")" 2>/dev/null)"
  if [ -z "$rel" ] || ! old="$(git -C "$dir" show "HEAD:$rel" 2>/dev/null)"; then echo ALL; return; fi
  oldf="$(mktemp)"; keys <(printf '%s\n' "$old") > "$oldf"
  cur="$(keys "$f" | while IFS= read -r k; do
    grep -qxF -- "$k" "$oldf" || printf '|%s' "$k"
  done)"
  rm -f "$oldf"
  printf '%s|\n' "$cur"
}

lint() { # lint <check|fix> <file> <newkeys>
  local mode="$1" f="$2" newk="$3" out=""
  [ "$mode" = fix ] && out="$f.lint.$$"
  awk -v mode="$mode" -v out="$out" -v newk="$newk" -v archk="$ARCHK" -v base="$(basename "$f")" -v proj="$PROJ" "$AWKLIB"'
  function esc(s) { gsub(/\\/, "\\\\", s); return s }
  function archived(d, t,   n, a, m, p, ad, at) {
    n = split(archk, a, "|")
    for (m = 1; m <= n; m++) {
      if (a[m] == "") continue
      ad = substr(a[m], 1, 10); at = substr(a[m], 12)
      if (ad != d) continue
      if (t == "" || at == t || index(at, t) == 1) return 1
    }
    return 0
  }
  # resolves(d, t): a heading of this file or its archive has date d and a title starting with t.
  function resolves(d, t,   j, n, a, m) {
    for (j = 1; j <= n_e; j++) if (lk_match(d, t, date[j], title[j])) return 1
    n = split(archk, a, "|")
    for (m = 1; m <= n; m++) {
      if (a[m] == "") continue
      if (lk_match(d, t, substr(a[m], 1, 10), substr(a[m], 12))) return 1
    }
    return 0
  }
  # mkline: a marker line naming entry i, as a link when it has an ID.
  function mkline(pre, i,   txt) {
    txt = "[" date[i] "] " title[i]
    if (eid[i] == "") return pre txt
    return pre "[" txt "](/projects/" proj "/" base "#" eid[i] ")"
  }
  function label(i) { return "[" date[i] "] " title[i] }
  function prepare(   i, k, j, c, n, seen, cs, d, ln, tgt) {
    for (i = 1; i <= n_e; i++) dset[date[i]] = 1
    for (i = 1; i <= n_e; i++) {
      for (k = 1; k <= nsup[i]; k++) {
        tgt = 0
        for (j = 1; j <= n_e; j++) {
          if (j == i || date[j] != sd[i, k]) continue
          if (lk_match(sd[i, k], st[i, k], date[j], title[j])) { tgt = j; break }
        }
        if (!tgt && archived(sd[i, k], st[i, k])) continue
        if (!tgt) { print "DECISIONS_TARGET_NOT_FOUND=" esc(label(i)) " names " sd[i, k] " " esc(st[i, k]); continue }
        if (index(sbd[tgt], " " date[i] " ")) continue
        sbd[tgt] = sbd[tgt] " " date[i] " "
        ins[tgt] = ins[tgt] mkline(part[i, k] ? "Superseded in part by: " : "Superseded by: ", i) "\n"
        print (mode == "fix" ? "DECISIONS_APPLIED_INVERSE=" : "DECISIONS_MISSING_INVERSE=") esc(label(i)) " -> " esc(label(tgt))
      }
    }
    for (k = 1; k <= nby; k++) {
      i = bent[k]
      if (!blink[k] || bd[k] == "") continue
      tgt = 0
      for (j = 1; j <= n_e; j++) if (j != i && lk_match(bd[k], bt[k], date[j], title[j])) { tgt = j; break }
      if (!tgt || index(sset[tgt], " " date[i] " ") || index(rset[tgt], " " date[i] " ")) continue
      rset[tgt] = rset[tgt] " " date[i] " "
      ins[tgt] = ins[tgt] mkline(bpart[k] ? "Supersedes in part: " : "Supersedes: ", i) "\n"
      print (mode == "fix" ? "DECISIONS_APPLIED_INVERSE=" : "DECISIONS_MISSING_INVERSE=") esc(label(tgt)) " -> " esc(label(i))
    }
    for (i = 1; i <= n_e; i++) {
      if (nsup[i] > 0) continue
      if (newk != "ALL" && !index(newk, "|" date[i] " " title[i] "|")) continue
      split("", seen)
      n = split(cites[i], cs, " ")
      for (c = 1; c <= n; c++) {
        d = cs[c]
        if (d < date[i] && (d in dset) && !(d in seen)) {
          seen[d] = 1
          print "DECISIONS_CITES_WITHOUT_MARKER=" esc(label(i)) " cites [" d "]"
        }
      }
    }
    if (mode == "check") {
      for (i = 1; i <= n_e; i++)
        for (k = 1; k <= nsup[i]; k++)
          if (sd[i, k] != "" && !resolves(sd[i, k], st[i, k])) mk[sl[i, k]] = 1
      for (k = 1; k <= nby; k++)
        if (bt[k] !~ /^retired:/ && !resolves(bd[k], bt[k])) mk[bl[k]] = 1
      for (ln = 1; ln <= NR1; ln++) if (ln in mk) print "DECISIONS_MARKER_TARGET_NOT_FOUND=" base ":" ln
    }
    for (i = 1; i <= n_e; i++) if (!full[i]) { act++; if (rule[i]) actr++ }
    if (act > 60) print "DECISIONS_OVER_CAP=" act
    if (actr > 15) print "DECISIONS_OVER_RULE_CAP=" actr
    if (bullets > 0) print "DECISIONS_BULLETS=" bullets
  }
  FNR == 1 { pass++; if (pass == 2) { NR1 = NR - 1; prepare() } }
  pass == 1 {
    if ($0 ~ /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/) {
      n_e++; cur = n_e
      date[n_e] = substr($0, 5, 10)
      r = trim(substr($0, 16))
      if (r ~ /^\[rule\]/) { rule[n_e] = 1; r = trim(substr(r, 7)) }
      title[n_e] = r
      next
    }
    if ($0 ~ /^#+ /) { cur = 0; next }
    if (cur == 0) { if ($0 ~ /^- \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/) bullets++; next }
    if ($0 ~ /^<a id="[^"]*"><\/a>$/) { eid[cur] = substr($0, 8, length($0) - 13); next }
    if ($0 ~ /^Supersedes( in part)?: /) {
      isp = ($0 ~ /^Supersedes in part:/)
      body = $0; sub(/^Supersedes( in part)?: */, "", body); body = unlink(body)
      if (!match(body, /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/)) {
        k = ++nsup[cur]; part[cur, k] = isp; sd[cur, k] = ""; st[cur, k] = trim(body); sl[cur, k] = FNR
        next
      }
      # Several targets: " and [YYYY-MM-DD] " separates them; each may end in a
      # " (<scope note>)" that is ignored for matching.
      while (body != "") {
        k = ++nsup[cur]; part[cur, k] = isp; sl[cur, k] = FNR
        sd[cur, k] = substr(body, 2, 10); sset[cur] = sset[cur] " " sd[cur, k] " "
        rest = substr(body, 13)
        if (match(rest, / and \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\] /)) {
          seg = substr(rest, 1, RSTART - 1); body = substr(rest, RSTART + 5)
        } else { seg = rest; body = "" }
        st[cur, k] = strip_scope(trim(seg))
      }
      next
    }
    if ($0 ~ /^Superseded (in part )?by: /) {
      if ($0 ~ /^Superseded by:/) full[cur] = 1
      if (match($0, /\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/)) sbd[cur] = sbd[cur] " " substr($0, RSTART + 1, 10) " "
      body = $0; sub(/^Superseded (in part )?by: */, "", body)
      k = ++nby; bl[k] = FNR; bent[k] = cur; blink[k] = (body != unlink(body)); bpart[k] = ($0 ~ /^Superseded in part/)
      body = unlink(body)
      if (match(body, /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/)) { bd[k] = substr(body, 2, 10); bt[k] = trim(substr(body, 13)) }
      else { bd[k] = ""; bt[k] = body }
      next
    }
    line = $0
    while (match(line, /\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/)) {
      cites[cur] = cites[cur] " " substr(line, RSTART + 1, 10)
      line = substr(line, RSTART + RLENGTH)
    }
    next
  }
  pass == 2 && out != "" {
    isa = ($0 ~ /^<a id="[^"]*"><\/a>$/)
    if (pend != "") {
      if (isa) print > out
      printf "%s", pend > out
      if (!isa) print > out
      pend = ""
      if (isa) next
    } else print > out
    # Count every heading, including one that consumed a pending insert.
    if ($0 ~ /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/) { hn++; pend = ins[hn] }
  }
  END { if (pass == 2 && out != "" && pend != "") printf "%s", pend > out }
  ' "$f" "$f"
  if [ -n "$out" ]; then
    if cmp -s "$f" "$out"; then rm -f "$out"; else mv "$out" "$f" || { rm -f "$out"; die "decisions-lint: write failed" 20; }; fi
  fi
}

SUB="${1:-}"; shift 2>/dev/null || true
case "$SUB" in
  render) render; exit 0 ;;
  # ids <file|->: the anchor of each entry heading (without a -<n> suffix) and each anchor line.
  ids) awk "$AWKLIB"'
      /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/ { r = trim(substr($0, 16)); sub(/^\[rule\] */, "", r); print "d-" substr($0, 5, 10) "-" slug(r); next }
      /^<a id="[^"]*"><\/a>$/ { print substr($0, 8, length($0) - 13) }' "${1:--}"; exit $? ;;
  check|fix|audit|links) ;;
  *) die "usage: decisions-lint.sh check|fix <decisions.md> [--new-only] | audit <decisions.md> | links <decisions.md> [--apply] | ids <file|-> | render" ;;
esac
FILE="${1:-}"; shift 2>/dev/null || true
[ -n "$FILE" ] || die "decisions-lint: file required"
NEWONLY=0; APPLY=0
for a in "$@"; do
  case "$a" in
    --new-only) NEWONLY=1 ;;
    --apply) [ "$SUB" = links ] || die "decisions-lint: unknown argument $a"; APPLY=1 ;;
    *) die "decisions-lint: unknown argument $a" ;;
  esac
done
PROJ="$(basename "$(cd "$(dirname "$FILE")" 2>/dev/null && pwd)")"

if [ ! -f "$FILE" ]; then echo "DECISIONS_FILE=missing"; exit 0; fi
if ! grep -q '[^[:space:]]' "$FILE"; then echo "DECISIONS_FILE=empty"; exit 0; fi

NEWK=ALL
[ "$NEWONLY" = 1 ] && NEWK="$(new_keys "$FILE")"
ARCHK=""
ARCHF="$(dirname "$FILE")/decisions-archive.md"
[ -f "$ARCHF" ] && ARCHK="$(keys "$ARCHF" | tr '\n' '|')"

# audit <file>: active entries superseded in part twice or more, directly or down a chain
# of partial supersessions (A <- B <- C counts two for A). Prints <file>:<heading line>.
audit() {
  awk -v base="$(basename "$1")" "$AWKLIB"'
    function walk(i,   k, j, c) {
      c = 0
      for (k = 1; k <= nby[i]; k++) {
        j = tgt[i, k]
        if (j && !(j in seen)) { seen[j] = 1; c += 1 + walk(j) }
      }
      return c
    }
    function find(d, t,   j) {
      for (j = 1; j <= n_e; j++) if (lk_match(d, t, date[j], ntitle[j])) return j
      return 0
    }
    /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/ {
      n_e++; cur = n_e; line[cur] = FNR; date[cur] = substr($0, 5, 10)
      r = substr($0, 16); sub(/^[ \t]+/, "", r); sub(/^\[rule\] */, "", r); sub(/[ \t\r]+$/, "", r)
      gsub(/`/, "", r); ntitle[cur] = r; next
    }
    /^#+ / { cur = 0; next }
    cur > 0 && /^Superseded by: / { full[cur] = 1; next }
    cur > 0 && /^Superseded in part by: / {
      b = $0; sub(/^Superseded in part by: */, "", b); b = unlink(b)
      if (b !~ /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/) next
      k = ++nby[cur]; bd[cur, k] = substr(b, 2, 10); bt[cur, k] = trim(substr(b, 13))
    }
    END {
      for (i = 1; i <= n_e; i++) for (k = 1; k <= nby[i]; k++) tgt[i, k] = find(bd[i, k], bt[i, k])
      for (i = 1; i <= n_e; i++) {
        if (full[i] || nby[i] == 0) continue
        split("", seen); seen[i] = 1
        if (walk(i) >= 2) print "DECISIONS_PARTIAL_CHAIN=" base ":" line[i]
      }
    }' "$1"
}

if [ "$SUB" = audit ]; then audit "$FILE"; exit 0; fi

# linkcheck <file>...: a linked marker needs an anchor in its target file (UNRESOLVED) and a marker
# in the target entry linking back (ONE_WAY).
linkcheck() {
  awk "$AWKLIB"'
    FNR == 1 { base = FILENAME; sub(/.*\//, "", base); cur = 0 }
    /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/ { cur = ++e; next }
    /^#+ / { cur = 0; next }
    cur == 0 { next }
    /^<a id="[^"]*"><\/a>$/ { id = substr($0, 8, length($0) - 13); eid[cur] = id; owner[base SUBSEP id] = cur; next }
    /^Supersede(s( in part)?|d( in part)? by): / && match($0, /\]\(\/[^) ]*\.md#[^) ]*\)/) {
      u = substr($0, RSTART + 2, RLENGTH - 3); h = index(u, "#")
      m++; mf[m] = base; ml[m] = FNR; me[m] = cur
      tb = substr(u, 1, h - 1); sub(/.*\//, "", tb); mb[m] = tb; mi[m] = substr(u, h + 1)
    }
    END {
      for (k = 1; k <= m; k++) {
        if (!((mb[k] SUBSEP mi[k]) in owner)) { print "DECISIONS_LINK_UNRESOLVED=" mf[k] ":" ml[k]; continue }
        t = owner[mb[k] SUBSEP mi[k]]; back = 0
        for (j = 1; j <= m; j++) if (me[j] == t && eid[me[k]] != "" && mi[j] == eid[me[k]]) back = 1
        if (!back) print "DECISIONS_LINK_ONE_WAY=" mf[k] ":" ml[k]
      }
    }' "$@"
}

# links <file> [--apply]: give every entry of the file and its archive an ID and turn each
# resolvable marker into a link (one target per line). Prints CONVERTED=, IDS= and one
# UNRESOLVED=/AMBIGUOUS=<file>:<line> per marker line left alone; without --apply nothing is written.
links() {
  local fl=("$FILE") i=0 o
  [ -f "$ARCHF" ] && [ "$ARCHF" != "$FILE" ] && fl=("$ARCHF" "$FILE")
  awk -v apply="$APPLY" -v nf="${#fl[@]}" -v sfx=".lnk.$$" -v proj="$PROJ" "$AWKLIB"'
    function bname(f) { sub(/.*\//, "", f); return f }
    function backref(j, s,   k) {
      for (k = 1; k <= nref[j]; k++) if (lk_match(rd[j, k], rt[j, k], ed[s], et[s])) return 1
      return 0
    }
    # superseded_by_cand: entry j has a "Superseded by" marker naming another entry that matches (d, t).
    function superseded_by_cand(j, d, t,   k, o) {
      for (k = 1; k <= nref[j]; k++) {
        if (!rk[j, k]) continue
        for (o = 1; o <= n_e; o++) if (o != j && lk_match(d, t, ed[o], et[o]) && lk_match(rd[j, k], rt[j, k], ed[o], et[o])) return 1
      }
      return 0
    }
    # pick(d, t, s): the one entry (not s) the marker text names: exact title, else the one that
    # links back, else the head of a chain of same-title entries; sets nm to the match count.
    function pick(d, t, s,   j, c, one, x, xo, y) {
      c = 0; x = 0; xo = 0
      for (j = 1; j <= n_e; j++) if (j != s && lk_match(d, t, ed[j], et[j])) { c++; one = j; if (nrm(et[j]) == nrm(t)) { x++; xo = j } }
      nm = c
      if (c <= 1) return one
      if (x == 1) { nm = 1; return xo }
      y = 0
      for (j = 1; j <= n_e; j++) if (j != s && lk_match(d, t, ed[j], et[j]) && backref(j, s)) { y++; one = j }
      if (y == 1) { nm = 1; return one }
      y = 0
      for (j = 1; j <= n_e; j++) if (j != s && lk_match(d, t, ed[j], et[j]) && !superseded_by_cand(j, d, t)) { y++; one = j }
      if (y == 1) { nm = 1; return one }
      return 0
    }
    function link(pre, j, txt, scope) { return pre "[" txt "](/projects/" proj "/" bname(ef[j]) "#" eid[j] ")" scope }
    FNR == 1 { fi++; cur = 0 }
    fi <= nf {
      if ($0 ~ /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/) {
        r = trim(substr($0, 16)); sub(/^\[rule\] */, "", r)
        cur = ++n_e; ef[cur] = FILENAME; ed[cur] = substr($0, 5, 10); et[cur] = trim(r); next
      }
      if ($0 ~ /^#+ /) { cur = 0; next }
      if (cur == 0) next
      if ($0 ~ /^<a id="[^"]*"><\/a>$/) { eid[cur] = substr($0, 8, length($0) - 13); used[eid[cur]] = 1; next }
      if ($0 ~ /^Supersede(s( in part)?|d( in part)? by): /) {
        b = $0; sub(/^[^:]*: */, "", b); b = unlink(b)
        while (match(b, /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\] /)) {
          d = substr(b, 2, 10); rest = substr(b, 13)
          if (match(rest, / and \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\] /)) { seg = substr(rest, 1, RSTART - 1); b = substr(rest, RSTART + 5) }
          else { seg = rest; b = "" }
          k = ++nref[cur]; rk[cur, k] = ($0 ~ /^Superseded/); rd[cur, k] = d; rt[cur, k] = strip_scope(trim(seg))
        }
      }
      next
    }
    fi > nf && !assigned {
      assigned = 1; hn = 0
      for (j = 1; j <= n_e; j++) if (eid[j] == "") {
        base = "d-" ed[j] "-" slug(et[j]); c = base; s = 1
        while (c in used) c = base "-" ++s
        used[c] = 1; eid[j] = c; fresh[j] = 1; nid++
      }
    }
    fi > nf {
      if (fi != lastfi) { lastfi = fi; cur = 0; out = apply ? FILENAME sfx : "" }
      line = $0
      if ($0 ~ /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/) {
        cur = ++hn
        if (out != "") { print > out; if (fresh[cur]) print "<a id=\"" eid[cur] "\"></a>" > out }
        next
      }
      if ($0 ~ /^#+ /) cur = 0
      if (cur > 0 && $0 ~ /^Supersede(s( in part)?|d( in part)? by): /) {
        pre = $0; sub(/: .*/, ": ", pre); b = $0; sub(/^[^:]*: */, "", b)
        if (b !~ /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\] / && b ~ /^\[\[/ ) { if (out != "") print > out; next }
        if (b ~ /^retired:/) { if (out != "") print > out; next }
        nl = ""; bad = ""; nt = 0
        while (match(b, /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\] /)) {
          d = substr(b, 2, 10); rest = substr(b, 13)
          if (match(rest, / and \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\] /)) { seg = substr(rest, 1, RSTART - 1); b = substr(rest, RSTART + 5) }
          else { seg = rest; b = "" }
          seg = trim(seg); nt++
          if (seg ~ /^retired:/) { bad = "RETIRED"; break }
          t0 = strip_scope(seg); scope = substr(seg, length(t0) + 1)
          # A title that itself ends in parentheses matches whole; else the scope note is dropped.
          j = pick(d, seg, cur)
          if (nm == 0) j = pick(d, t0, cur); else { t0 = seg; scope = "" }
          if (nm == 0) { bad = "UNRESOLVED"; break }
          if (nm > 1) { bad = "AMBIGUOUS"; break }
          nl = nl link(pre, j, "[" d "] " t0, scope) "\n"
        }
        if (nt == 0) bad = "UNRESOLVED"
        if (bad == "RETIRED") { if (out != "") print > out; next }
        if (bad != "") { rep[++nrep] = bad "=" bname(FILENAME) ":" FNR; if (out != "") print > out; next }
        conv++
        if (out != "") printf "%s", nl > out
        next
      }
      if (out != "") print > out
    }
    END {
      print "CONVERTED=" conv + 0; print "IDS=" nid + 0
      for (k = 1; k <= nrep; k++) print rep[k]
    }' "${fl[@]}" "${fl[@]}"
  if [ "$APPLY" = 1 ]; then
    for o in "${fl[@]}"; do
      if cmp -s "$o" "$o.lnk.$$"; then rm -f "$o.lnk.$$"; else mv "$o.lnk.$$" "$o" || die "decisions-lint: write failed" 20; fi
    done
  fi
}

if [ "$SUB" = links ]; then links; exit 0; fi

lint "$SUB" "$FILE" "$NEWK"
if [ "$SUB" = check ]; then
  if [ -f "$ARCHF" ] && [ "$ARCHF" != "$FILE" ]; then linkcheck "$FILE" "$ARCHF"; else linkcheck "$FILE"; fi
fi

# Archive and decisions.md must link to each other (lore decide writes both lines).
if [ "$SUB" = check ] && [ -f "$ARCHF" ]; then
  # The link target carries the project name the writer used; accept any
  # /projects/<name>/ so the check never depends on the directory name.
  grep -qE -- '^Superseded entries: \[decisions-archive\]\(/projects/[^/)]+/decisions-archive\.md\)$' "$FILE" || echo "DECISIONS_ARCHIVE_UNLINKED=$(basename "$FILE")"
  grep -qE -- '^Current rules: \[decisions\]\(/projects/[^/)]+/decisions\.md\)$' "$ARCHF" || echo "DECISIONS_ARCHIVE_UNLINKED=$(basename "$ARCHF")"
fi
exit 0
