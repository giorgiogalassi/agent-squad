#!/usr/bin/env bash
# squad-readiness.sh -- put a reader result into an issue body (Chisel).
# Contract: SCRIPT_CONTRACT.md. Bash 3.2 compatible; no jq, no gh.
#
# Usage:
#   squad-readiness.sh apply --body <file> --reader <file> --key <key> --mode connected|detached
#
# apply: takes the block `## Issue <key>` from the reader output file, drops that
#   heading, and rewrites <file> (the issue body) so it ends with exactly one
#   `## Readiness` section holding the block. An earlier `## Readiness` section
#   (heading up to the next `## ` heading or the end) and an earlier marker line
#   are removed first, so a re-run replaces and never appends. With one or more
#   open items under `### Blockers` (`- none` and an empty list count as zero) the
#   marker goes above the section: `Readiness: blocked (<n>)` (connected) or
#   `Blocked: readiness` (detached). Emits BLOCKERS=<n>; OUTCOME=applied|unchanged,
#   CHANGED=yes|no.
#
#   squad-readiness.sh gate --batch <file> [--named <ID>[,<ID>...]]
#
# gate: Ralph's detached readiness gate. Reads a detached batch file and lists the
#   entries (`## <ID>: <title>`) that carry the exact line `Blocked: readiness`,
#   which is the line `apply --mode detached` writes. An ID in --named is an
#   explicit override: never skipped, readiness-blocked or dependent. Dependents (transitively, via
#   first-line `Blocked by: [ID]` lines) of a skipped entry are skipped too, unless
#   named. Emits SKIPPED=<n> and SKIPPED_IDS=<ids> (readiness-blocked only; meaning
#   unchanged), SKIPPED_DEPENDENTS=<n>, SKIPPED_DEPENDENT_IDS=<ids>, SKIP_LINE=<the
#   report line, empty when SKIPPED is 0>; OUTCOME=
#   unchanged, CHANGED=no (read-only). Exit 0 done, 2 usage, 20 file unreadable.
#
# Exit (apply): 0 done, 2 usage, 10 no block for <key> in the reader file (body untouched),
#   20 file unreadable or unwritable.

. "$(dirname "${BASH_SOURCE[0]}")/squad-common.sh"

if [ "${1:-}" = gate ]; then
  shift
  GBATCH=""; GNAMED=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --batch|--named)
        [ $# -ge 2 ] || squad_fail 2 "$1 requires a value"
        case "$1" in --batch) GBATCH="$2" ;; --named) GNAMED="$2" ;; esac
        shift 2 ;;
      *) squad_fail 2 "unknown argument: $1" ;;
    esac
  done
  [ -n "$GBATCH" ] || squad_fail 2 "--batch is required"
  [ -r "$GBATCH" ] || squad_fail 20 "cannot read $GBATCH"
  GOUT="$(NAMED="$GNAMED" awk '
    BEGIN { n = split(ENVIRON["NAMED"], a, ","); for (i = 1; i <= n; i++) named[a[i]] = 1 }
    /^## [^ ]+:/ { id = $2; sub(/:$/, "", id); ids[++cnt] = id; hdr = 1; next }
    hdr && /^Blocked by: *\[/ { b = $0; sub(/^Blocked by: *\[/, "", b); sub(/\].*$/, "", b); dep[id] = dep[id] " " b " "; next }
    { hdr = 0 }
    /^Blocked: readiness[[:space:]]*$/ { if (id != "") rb[id] = 1 }
    END {
      for (i = 1; i <= cnt; i++) if ((ids[i] in rb) && !(ids[i] in named)) sk[ids[i]] = 1
      do {
        ch = 0
        for (i = 1; i <= cnt; i++) {
          x = ids[i]
          if ((x in sk) || (x in named)) continue
          m = split(dep[x], ds, " ")
          for (j = 1; j <= m; j++) if (ds[j] in sk) { sk[x] = 1; dp[x] = 1; ch = 1; break }
        }
      } while (ch)
      for (i = 1; i <= cnt; i++) {
        x = ids[i]
        if (x in dp) d = d (d == "" ? "" : ",") x
        else if (x in sk) r = r (r == "" ? "" : ",") x
      }
      print r; print d
    }
  ' "$GBATCH")" || squad_fail 20 "cannot read $GBATCH"
  GIDS="$(printf '%s\n' "$GOUT" | sed -n 1p)"; GDEP="$(printf '%s\n' "$GOUT" | sed -n 2p)"
  GN=0; [ -z "$GIDS" ] || GN="$(printf '%s' "$GIDS" | awk -F, '{print NF}')"
  GD=0; [ -z "$GDEP" ] || GD="$(printf '%s' "$GDEP" | awk -F, '{print NF}')"
  GLINE=""
  if [ "$GN" -gt 0 ]; then
    GLINE="Skipped $GN issue(s) blocked by readiness: $GIDS"
    [ "$GD" -eq 0 ] || GLINE="$GLINE; $GD dependent(s): $GDEP"
    GLINE="$GLINE (name one explicitly to run it)."
  fi
  squad_emit SKIPPED "$GN"; squad_emit SKIPPED_IDS "$GIDS"
  squad_emit SKIPPED_DEPENDENTS "$GD"; squad_emit SKIPPED_DEPENDENT_IDS "$GDEP"
  squad_emit SKIP_LINE "$GLINE"
  squad_emit OUTCOME unchanged; squad_emit CHANGED no
  exit 0
fi
[ "${1:-}" = apply ] || squad_fail 2 "usage: squad-readiness.sh apply --body <file> --reader <file> --key <key> --mode connected|detached"
shift
BODY=""; READER=""; KEY=""; MODE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --body|--reader|--key|--mode)
      [ $# -ge 2 ] || squad_fail 2 "$1 requires a value"
      case "$1" in --body) BODY="$2" ;; --reader) READER="$2" ;; --key) KEY="$2" ;; --mode) MODE="$2" ;; esac
      shift 2 ;;
    *) squad_fail 2 "unknown argument: $1" ;;
  esac
done
[ -n "$BODY" ] && [ -n "$READER" ] && [ -n "$KEY" ] || squad_fail 2 "--body, --reader and --key are required"
case "$MODE" in connected|detached) ;; *) squad_fail 2 "--mode must be connected or detached" ;; esac
[ -r "$BODY" ] && [ -r "$READER" ] || squad_fail 20 "cannot read $BODY or $READER"

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/squad-readiness.XXXXXX")" || squad_fail 20 "cannot create a temp dir"
[ -n "$TMPD" ] && [ -d "$TMPD" ] || squad_fail 20 "cannot create a temp dir"
trap 'rm -rf "$TMPD"' EXIT   # lint:tmp-ok

# 1. The reader block for this key, without its heading.
KEY="$KEY" awk '
  /^## Issue / { if (on) exit; line=$0; sub(/[[:space:]]+$/, "", line); if (line == "## Issue " ENVIRON["KEY"]) { on=1; found=1; next } }
  on { print }
  END { exit found ? 0 : 1 }
' "$READER" > "$TMPD/block" || squad_fail 10 "no '## Issue $KEY' block in $READER"

# 2. Open blockers.
N="$(awk '
  /^### / { inb = ($0 ~ /^### Blockers[[:space:]]*$/); next }
  inb && /^- / { if (tolower($0) !~ /^- none[.]?[[:space:]]*$/) n++ }
  END { print n + 0 }
' "$TMPD/block")"

# 3. Body without an earlier section or marker, no trailing blank lines.
awk '
  /^## / { skip = ($0 ~ /^## Readiness[[:space:]]*$/) }
  skip { next }
  /^Readiness: blocked \([0-9]+\)[[:space:]]*$/ || /^Blocked: readiness[[:space:]]*$/ { next }
  { lines[++n] = $0 }
  END { while (n > 0 && lines[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print lines[i] }
' "$BODY" > "$TMPD/new"

# 4. Marker, then the one section.
{
  printf '\n'
  if [ "$N" -gt 0 ]; then
    if [ "$MODE" = connected ]; then printf 'Readiness: blocked (%s)\n\n' "$N"; else printf 'Blocked: readiness\n\n'; fi
  fi
  printf '## Readiness\n'
  cat "$TMPD/block"
} >> "$TMPD/new"

squad_emit BLOCKERS "$N"
if cmp -s "$TMPD/new" "$BODY"; then
  squad_emit OUTCOME unchanged; squad_emit CHANGED no
else
  cat "$TMPD/new" > "$BODY" || squad_fail 20 "cannot write $BODY"
  squad_emit OUTCOME applied; squad_emit CHANGED yes
fi
