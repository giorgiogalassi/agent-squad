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
      DECISIONS_PARTIAL_CHAIN) echo "$v: entry superseded in part more than once; consolidate with lore decide --in-part --restates --supersedes" ;;
      DECISIONS_OVER_CAP) echo "decisions.md: over cap ($v active, max 60); supersede or archive" ;;
      DECISIONS_OVER_RULE_CAP) echo "decisions.md: over rule cap ($v active [rule], max 15); supersede one" ;;
    esac
  done
}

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
  awk -v mode="$mode" -v out="$out" -v newk="$newk" -v archk="$ARCHK" -v base="$(basename "$f")" '
  function esc(s) { gsub(/\\/, "\\\\", s); return s }
  function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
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
  # strip_scope: drop the last balanced "(...)" group at the end of a target
  # title when it follows a space; the title itself keeps its own parentheses
  # because matching is by prefix.
  function strip_scope(t,   n, i, depth, c) {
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
  # resolves(d, t): a heading of this file or its archive has date d and a title starting with t.
  function resolves(d, t,   j, nt, n, a, m, ad, at) {
    nt = nrm(t)
    for (j = 1; j <= n_e; j++)
      if (date[j] == d && (nt == "" || index(nrm(title[j]), nt) == 1)) return 1
    n = split(archk, a, "|")
    for (m = 1; m <= n; m++) {
      if (a[m] == "") continue
      ad = substr(a[m], 1, 10); at = nrm(substr(a[m], 12))
      if (ad == d && (nt == "" || index(at, nt) == 1)) return 1
    }
    return 0
  }
  function label(i) { return "[" date[i] "] " title[i] }
  function prepare(   i, k, j, c, n, seen, cs, d, ln, tgt) {
    for (i = 1; i <= n_e; i++) dset[date[i]] = 1
    for (i = 1; i <= n_e; i++) {
      for (k = 1; k <= nsup[i]; k++) {
        tgt = 0
        for (j = 1; j <= n_e; j++) {
          if (j == i || date[j] != sd[i, k]) continue
          if (st[i, k] == "" || title[j] == st[i, k] || index(title[j], st[i, k]) == 1) { tgt = j; break }
        }
        if (!tgt && archived(sd[i, k], st[i, k])) continue
        if (!tgt) { print "DECISIONS_TARGET_NOT_FOUND=" esc(label(i)) " names " sd[i, k] " " esc(st[i, k]); continue }
        if (index(sbd[tgt], " " date[i] " ")) continue
        sbd[tgt] = sbd[tgt] " " date[i] " "
        ln = (part[i, k] ? "Superseded in part by: [" : "Superseded by: [") date[i] "] " title[i]
        ins[tgt] = ins[tgt] ln "\n"
        print (mode == "fix" ? "DECISIONS_APPLIED_INVERSE=" : "DECISIONS_MISSING_INVERSE=") esc(label(i)) " -> " esc(label(tgt))
      }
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
    if ($0 ~ /^Supersedes( in part)?: /) {
      isp = ($0 ~ /^Supersedes in part:/)
      body = $0; sub(/^Supersedes( in part)?: */, "", body)
      if (!match(body, /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/)) {
        k = ++nsup[cur]; part[cur, k] = isp; sd[cur, k] = ""; st[cur, k] = trim(body); sl[cur, k] = FNR
        next
      }
      # Several targets: " and [YYYY-MM-DD] " separates them; each may end in a
      # " (<scope note>)" that is ignored for matching.
      while (body != "") {
        k = ++nsup[cur]; part[cur, k] = isp; sl[cur, k] = FNR
        sd[cur, k] = substr(body, 2, 10)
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
      k = ++nby; bl[k] = FNR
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
    print > out
    if ($0 ~ /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/) {
      hn++
      if (ins[hn] != "") printf "%s", ins[hn] > out
    }
  }
  ' "$f" "$f"
  if [ -n "$out" ]; then
    if cmp -s "$f" "$out"; then rm -f "$out"; else mv "$out" "$f" || { rm -f "$out"; die "decisions-lint: write failed" 20; }; fi
  fi
}

SUB="${1:-}"; shift 2>/dev/null || true
case "$SUB" in
  render) render; exit 0 ;;
  check|fix|audit) ;;
  *) die "usage: decisions-lint.sh check|fix <decisions.md> [--new-only] | audit <decisions.md> | render" ;;
esac
FILE="${1:-}"; shift 2>/dev/null || true
[ -n "$FILE" ] || die "decisions-lint: file required"
NEWONLY=0
for a in "$@"; do
  case "$a" in --new-only) NEWONLY=1 ;; *) die "decisions-lint: unknown argument $a" ;; esac
done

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
  awk -v base="$(basename "$1")" '
    function walk(i,   k, j, c) {
      c = 0
      for (k = 1; k <= nby[i]; k++) {
        j = tgt[i, k]
        if (j && !(j in seen)) { seen[j] = 1; c += 1 + walk(j) }
      }
      return c
    }
    function find(d, t,   j) {
      gsub(/`/, "", t)
      for (j = 1; j <= n_e; j++) if (date[j] == d && index(ntitle[j], t) == 1) return j
      return 0
    }
    /^## \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/ {
      n_e++; cur = n_e; line[cur] = FNR; date[cur] = substr($0, 5, 10)
      r = substr($0, 16); sub(/^[ \t]+/, "", r); sub(/^\[rule\] */, "", r); sub(/[ \t\r]+$/, "", r)
      gsub(/`/, "", r); ntitle[cur] = r; next
    }
    /^#+ / { cur = 0; next }
    cur > 0 && /^Superseded by: / { full[cur] = 1; next }
    cur > 0 && /^Superseded in part by: \[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\]/ {
      k = ++nby[cur]; bd[cur, k] = substr($0, 25, 10); t = substr($0, 37); sub(/[ \t\r]+$/, "", t); bt[cur, k] = t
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

lint "$SUB" "$FILE" "$NEWK"

# Archive and decisions.md must link to each other (lore decide writes both lines).
if [ "$SUB" = check ] && [ -f "$ARCHF" ]; then
  # The link target carries the project name the writer used; accept any
  # /projects/<name>/ so the check never depends on the directory name.
  grep -qE -- '^Superseded entries: \[decisions-archive\]\(/projects/[^/)]+/decisions-archive\.md\)$' "$FILE" || echo "DECISIONS_ARCHIVE_UNLINKED=$(basename "$FILE")"
  grep -qE -- '^Current rules: \[decisions\]\(/projects/[^/)]+/decisions\.md\)$' "$ARCHF" || echo "DECISIONS_ARCHIVE_UNLINKED=$(basename "$ARCHF")"
fi
exit 0
