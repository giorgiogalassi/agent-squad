#!/usr/bin/env bash
# ste.sh -- STE lint of one file with the project glossary (Readiness module).
# Contract: SCRIPT_CONTRACT.md "The ste.sh verb". Bash 3.2; needs jq, python3.
# Moved from `ready.sh lint` when /ready was removed (#587); same findings and exits.
#
# Usage:
#   ste.sh lint --file <path>
#
# lint: runs core/hooks/ste-lint.py on <path> with the project glossary
#   (`glossary` in <SQUAD_DIR>/config.json, else <SQUAD_DIR>/glossary.md; the
#   flag is left out when the file is missing). Passes its FINDING= lines,
#   FINDINGS, GLOSSARY and OUTCOME through. Exit 0 clean, 10 findings, 2 usage, 20 failure.
#   Exit 10 with REASON=not-configured also when no project directory resolves.

. "$(dirname "${BASH_SOURCE[0]}")/../../../core/hooks/squad-common.sh"
HOOKS_CORE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../core/hooks" && pwd)"

fail20() { squad_emit REASON "$1"; squad_fail 20 "$2"; }

[ "${1:-}" = lint ] || squad_fail 2 "usage: ste.sh lint --file <path>"
shift
[ "${1:-}" = --file ] && [ $# -eq 2 ] || squad_fail 2 "usage: ste.sh lint --file <path>"

command -v jq >/dev/null 2>&1 || fail20 jq-missing "ste.sh: jq not found"
command -v python3 >/dev/null 2>&1 || fail20 python3-missing "ste.sh: python3 not found"
[ -r "$2" ] || fail20 unreadable "cannot read $2"

# resolve_paths: sets SQUAD_DIR_R, or exits 10 with the hint.
resolve_paths() {
  local out err
  err="$(mktemp "${TMPDIR:-/tmp}/ste-err.XXXXXX")" || fail20 tmp-failed "cannot create a temp file"
  if ! out="$(bash "$HOOKS_CORE/path-resolve.sh" 2>"$err")"; then
    local hint; hint="$(tr '\n' ' ' < "$err")"; rm -f "$err"
    squad_emit REASON not-configured
    squad_fail 10 "${hint:-path resolution failed; run /lore start (vault), or create .squad/config.json with {\"schema_version\":0,\"memory\":\"repo\"} (repo mode)}"
  fi
  rm -f "$err"
  SQUAD_DIR_R="$(printf '%s\n' "$out" | sed -n 's/^SQUAD_DIR=//p' | head -n 1)"
  if [ -z "$SQUAD_DIR_R" ]; then
    squad_emit REASON not-configured
    squad_fail 10 "no project directory resolved; run /lore start (vault), or create .squad/config.json with {\"schema_version\":0,\"memory\":\"repo\"} (repo mode)"
  fi
}

# glossary_path: prints the glossary file, or `none`.
glossary_path() {
  local cfg="$SQUAD_DIR_R/config.json" g="" p
  [ -f "$cfg" ] && g="$(jq -r '(.glossary // empty) | strings' "$cfg" 2>/dev/null)"
  [ -n "$g" ] || g="glossary.md"
  case "$g" in /*) p="$g" ;; *) p="$SQUAD_DIR_R/$g" ;; esac
  if [ -f "$p" ]; then printf '%s' "$p"; else printf 'none'; fi
}

resolve_paths
G="$(glossary_path)"
if [ "$G" = none ]; then
  python3 "$HOOKS_CORE/ste-lint.py" --file "$2"
else
  python3 "$HOOKS_CORE/ste-lint.py" --file "$2" --glossary "$G"
fi
exit $?
