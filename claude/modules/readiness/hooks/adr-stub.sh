#!/usr/bin/env bash
# adr-stub.sh -- write one Proposed ADR stub per decision of a PRD (Readiness module, #543).
# Contract: SCRIPT_CONTRACT.md. Bash 3.2 compatible; needs awk.
#
# Usage: adr-stub.sh --prd <file> --out-dir <dir>
#
# Reads the `### ` subsections under `## Architectural decisions` (up to the next
# `## ` heading). In each, the labelled lines `Decision:`, `Rationale:` and `Rejected:`
# (an optional leading list marker is allowed) start a value that runs to the next
# label or heading; multi-line values are kept. A missing or empty label gives
# `Not stated.` for its section.
#
# File: <out-dir>/proposed-<YYYYMMDD>-<slug>.md. The date is the local date at run
# time (SQUAD_ADR_DATE overrides it for tests). Slug: the heading in lower case, every
# run of non-alphanumerics as one `-`, edge dashes removed, at most 50 characters
# (`decision` when nothing is left). A slug used before in the same run gets `-2`, `-3`.
# A re-run on the same day overwrites the same files.
#
# Stub format: `# <heading>`, `Status: Proposed`, `## Context` (Rationale),
# `## Decision` (Decision), `## Consequences` (Rejected, as alternatives considered).
#
# Emits STUBS=<n>, one STUB=<path> per file, OUTCOME=applied|unchanged, CHANGED=yes|no.
# No decisions section: STUBS=0, exit 0, nothing written.
# Exit 0 done, 2 usage, 20 unreadable --prd or unwritable --out-dir.

. "$(dirname "${BASH_SOURCE[0]}")/../../../core/hooks/squad-common.sh"

PRD=""; OUT_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --prd) [ $# -ge 2 ] || squad_fail 2 "adr-stub.sh: --prd needs a value"; PRD="$2"; shift 2 ;;
    --out-dir) [ $# -ge 2 ] || squad_fail 2 "adr-stub.sh: --out-dir needs a value"; OUT_DIR="$2"; shift 2 ;;
    *) squad_fail 2 "usage: adr-stub.sh --prd <file> --out-dir <dir>" ;;
  esac
done
[ -n "$PRD" ] && [ -n "$OUT_DIR" ] || squad_fail 2 "usage: adr-stub.sh --prd <file> --out-dir <dir>"
if [ ! -f "$PRD" ] || [ ! -r "$PRD" ]; then
  squad_emit REASON prd-unreadable; squad_fail 20 "adr-stub.sh: cannot read $PRD"
fi
DATE="${SQUAD_ADR_DATE:-$(date +%Y%m%d)}"

# The out dir is created only when the PRD holds a decision.
if ! grep -q '^## Architectural decisions[[:space:]]*$' "$PRD"; then
  squad_emit STUBS 0; squad_emit OUTCOME unchanged; squad_emit CHANGED no
  exit 0
fi
mkdir -p "$OUT_DIR" 2>/dev/null && [ -w "$OUT_DIR" ] || {
  squad_emit REASON out-dir-unwritable; squad_fail 20 "adr-stub.sh: cannot write $OUT_DIR"
}
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

LIST="$(mktemp "${TMPDIR:-/tmp}/adr-stub.XXXXXX")" || { squad_emit REASON tmp-failed; squad_fail 20 "adr-stub.sh: cannot create a temp file"; }
trap 'rm -f "$LIST"' EXIT

awk -v dir="$OUT_DIR" -v date="$DATE" -v list="$LIST" '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function val(s,   t) {            # strip leading and trailing blank lines
  gsub(/^\n+/, "", s); gsub(/\n+$/, "", s)
  return (trim(s) == "") ? "Not stated." : s
}
function slugify(h,   s) {
  s = tolower(h); gsub(/[^a-z0-9]+/, "-", s); gsub(/^-+|-+$/, "", s)
  s = substr(s, 1, 50); gsub(/-+$/, "", s)
  return (s == "") ? "decision" : s
}
function flush(   base, slug, n, path) {
  if (heading == "") return
  base = slugify(heading); slug = base; n = 1
  while (slug in seen) { n++; slug = base "-" n }
  seen[slug] = 1
  path = dir "/proposed-" date "-" slug ".md"
  printf "# %s\n\nStatus: Proposed\n\n## Context\n\n%s\n\n## Decision\n\n%s\n\n## Consequences\n\n%s\n", \
    heading, val(v["Rationale"]), val(v["Decision"]), val(v["Rejected"]) > path
  close(path)
  print path >> list
  count++
}
BEGIN { insec = 0; heading = ""; label = ""; fence = 0 }
{
  line = $0; sub(/\r$/, "", line)
  if (line ~ /^[ ]{0,3}(```|~~~)/) { fence = !fence }
  if (!fence && line ~ /^## /) {
    if (insec) { flush(); heading = ""; label = "" }
    insec = (trim(substr(line, 4)) == "Architectural decisions")
    next
  }
  if (!insec) next
  if (!fence && line ~ /^### /) {
    flush()
    heading = trim(substr(line, 5)); label = ""
    v["Decision"] = ""; v["Rationale"] = ""; v["Rejected"] = ""
    next
  }
  if (heading == "") next
  if (!fence && match(line, /^[ \t]*([-*][ \t]+)?(Decision|Rationale|Rejected):/)) {
    head = substr(line, 1, RLENGTH); rest = substr(line, RLENGTH + 1)
    sub(/^[ \t]*([-*][ \t]+)?/, "", head); sub(/:$/, "", head)
    label = head; v[label] = trim(rest)
    next
  }
  if (label != "") v[label] = v[label] "\n" line
}
END { if (insec) flush(); print count + 0 > (list ".count") }
' "$PRD" || { squad_emit REASON write-failed; squad_fail 20 "adr-stub.sh: cannot write the stubs in $OUT_DIR"; }

N="$(cat "$LIST.count" 2>/dev/null)"; rm -f "$LIST.count"
squad_emit STUBS "${N:-0}"
if [ -s "$LIST" ]; then
  while IFS= read -r p; do squad_emit STUB "$p"; done < "$LIST"
fi
if [ "${N:-0}" -gt 0 ]; then squad_emit OUTCOME applied; squad_emit CHANGED yes
else squad_emit OUTCOME unchanged; squad_emit CHANGED no; fi
exit 0
