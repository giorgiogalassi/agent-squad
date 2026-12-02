#!/usr/bin/env bash
# readiness-gate.sh -- Ralph's detached readiness gate (core; ADR-0006, #530).
# Contract: SCRIPT_CONTRACT.md. Bash 3.2 compatible; no jq, no gh.
#
# Usage:
#   readiness-gate.sh gate --batch <file> [--named <ID>[,<ID>...]]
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

. "$(dirname "${BASH_SOURCE[0]}")/squad-common.sh"

[ "${1:-}" = gate ] || squad_fail 2 "usage: readiness-gate.sh gate --batch <file> [--named <ID>[,<ID>...]]"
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
