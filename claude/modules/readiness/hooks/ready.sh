#!/usr/bin/env bash
# ready.sh -- the deterministic steps of the /ready skill (Readiness module, #538).
# The skill orchestrates; every step that needs no judgement is a verb here.
# Contract: SCRIPT_CONTRACT.md "The ready.sh verbs". Bash 3.2; needs jq, python3.
# Never writes to a tracker: the only tracker access is core/hooks/read-ticket.
#
# Usage:
#   ready.sh init [--tracker github|jira] [--site <url>]
#   ready.sh prepare <key>
#   ready.sh lint --file <path>
#   ready.sh write <key> --reader <file> --clarifications <file> [--challenge <file>] [--work-dir <dir>]
#
# init: PROJECT_ROOT from `path-resolve.sh --project-root`; writes
#   <PROJECT_ROOT>/.squad/config.json (schema_version 0, memory repo, tracker,
#   apply false, glossary glossary.md, jira.site when given) and an empty
#   glossary.md (an existing glossary stays). A config already present: exit 10,
#   nothing changed. --tracker jira without --site: exit 2; --site without jira: exit 2.
#   Emits OUTCOME=initialised, CHANGED=yes, CONFIG_FILE, GLOSSARY_FILE.
#
# prepare: reads ticket <key> through core/hooks/read-ticket. Emits TICKET_FILE,
#   STATE_DIR, OUT_DIR (<STATE_DIR>/readiness/<key>), GLOSSARY (path or `none`),
#   WORK_DIR (a fresh temp dir for the Reader text and the clarifications) and
#   OUTCOME=prepared. Writes nothing in the project besides read-ticket's own file.
#   Exit 10: not configured (REASON=not-configured, hint on stderr) or ticket not
#   found; 20: read-ticket failed (its REASON= line is passed through); 2 usage.
#
# lint: runs core/hooks/ste-lint.py on <path> with the project glossary
#   (`glossary` in <SQUAD_DIR>/config.json, else <SQUAD_DIR>/glossary.md; the
#   flag is left out when the file is missing). Passes its FINDING= lines,
#   FINDINGS, GLOSSARY and OUTCOME through. Exit 0 clean, 10 findings, 2 usage, 20 failure.
#
# write: builds <OUT_DIR>/result.json and patch.md for <key> from the Reader text
#   (--reader), the clarifications section the skill drafted (--clarifications)
#   and the ticket file prepare read. Runs squad-readiness.sh result, sets `patch`
#   (one `append` op on `description`, the section wrapped in the squad:readiness
#   markers; no op when there is no blocker and no guess), lints the clarifications
#   and the Reader text and stores the remaining findings in `ste_findings`, validates
#   the result (readiness-result schema) and only then writes both files. With
#   --challenge the file's text goes into patch.md under `## Challenge`. --work-dir
#   is removed afterwards (only a directory named ready-work.*).
#   Emits VERDICT, BLOCKERS, GUESSES, INFERRED, STE_FINDINGS, RESULT_FILE,
#   PATCH_FILE, OUTCOME=written, CHANGED=yes.
#   Exit 10: no ticket file or Reader block for <key>, bad clarifications, or an
#   invalid result (nothing written); 20 tool failure; 2 usage.

. "$(dirname "${BASH_SOURCE[0]}")/../../../core/hooks/squad-common.sh"
HOOKS_CORE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../core/hooks" && pwd)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fail20() { squad_emit REASON "$1"; squad_fail 20 "$2"; }
fail10() { squad_emit REASON "$1"; squad_fail 10 "$2"; }

VERB="${1:-}"
[ $# -gt 0 ] && shift
case "$VERB" in
  init|prepare|lint|write) ;;
  *) squad_fail 2 "usage: ready.sh init|prepare|lint|write ... (see the header)" ;;
esac

command -v jq >/dev/null 2>&1 || fail20 jq-missing "ready.sh: jq not found"
command -v python3 >/dev/null 2>&1 || fail20 python3-missing "ready.sh: python3 not found"

# resolve_paths: sets SQUAD_DIR_R and STATE_DIR_R, or exits 10 with the hint.
resolve_paths() {
  local out err
  err="$(mktemp "${TMPDIR:-/tmp}/ready-err.XXXXXX")" || fail20 tmp-failed "cannot create a temp file"
  if ! out="$(bash "$HOOKS_CORE/path-resolve.sh" 2>"$err")"; then
    local hint; hint="$(tr '\n' ' ' < "$err")"; rm -f "$err"
    squad_emit REASON not-configured
    squad_fail 10 "${hint:-path resolution failed; run /ready --init}"
  fi
  rm -f "$err"
  SQUAD_DIR_R="$(printf '%s\n' "$out" | sed -n 's/^SQUAD_DIR=//p' | head -n 1)"
  STATE_DIR_R="$(printf '%s\n' "$out" | sed -n 's/^STATE_DIR=//p' | head -n 1)"
  if [ -z "$SQUAD_DIR_R" ] || [ -z "$STATE_DIR_R" ]; then
    squad_emit REASON not-configured
    squad_fail 10 "no project directory resolved; run /ready --init"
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

# run_lint <file>: prints ste-lint's stdout; returns its exit code.
run_lint() {
  local g; g="$(glossary_path)"
  if [ "$g" = none ]; then
    python3 "$HOOKS_CORE/ste-lint.py" --file "$1"
  else
    python3 "$HOOKS_CORE/ste-lint.py" --file "$1" --glossary "$g"
  fi
}

case "$VERB" in
init)
  TRACKER=github; SITE=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --tracker|--site)
        [ $# -ge 2 ] || squad_fail 2 "$1 requires a value"
        if [ "$1" = --tracker ]; then TRACKER="$2"; else SITE="$2"; fi
        shift 2 ;;
      *) squad_fail 2 "unknown argument: $1" ;;
    esac
  done
  case "$TRACKER" in github|jira) ;; *) squad_fail 2 "--tracker must be github or jira" ;; esac
  [ "$TRACKER" = jira ] && [ -z "$SITE" ] && squad_fail 2 "--tracker jira needs --site <url>"
  [ "$TRACKER" != jira ] && [ -n "$SITE" ] && squad_fail 2 "--site needs --tracker jira"
  ROOT="$(bash "$HOOKS_CORE/path-resolve.sh" --project-root 2>/dev/null | sed -n 's/^PROJECT_ROOT=//p' | head -n 1)"
  [ -n "$ROOT" ] && [ -d "$ROOT" ] || fail20 no-project "cannot resolve the project root"
  CFG="$ROOT/.squad/config.json"
  [ -e "$CFG" ] && fail10 already-initialised "$CFG already exists; nothing changed"
  mkdir -p "$ROOT/.squad" || fail20 write-failed "cannot create $ROOT/.squad"
  if [ "$TRACKER" = jira ]; then
    jq -n --arg t "$TRACKER" --arg s "$SITE" \
      '{schema_version: 0, memory: "repo", tracker: $t, apply: false, glossary: "glossary.md", jira: {site: $s}}' > "$CFG.tmp.$$"
  else
    jq -n --arg t "$TRACKER" \
      '{schema_version: 0, memory: "repo", tracker: $t, apply: false, glossary: "glossary.md"}' > "$CFG.tmp.$$"
  fi || { rm -f "$CFG.tmp.$$"; fail20 write-failed "cannot write $CFG"; }
  mv "$CFG.tmp.$$" "$CFG" || { rm -f "$CFG.tmp.$$"; fail20 write-failed "cannot write $CFG"; }
  [ -e "$ROOT/.squad/glossary.md" ] || : > "$ROOT/.squad/glossary.md" || fail20 write-failed "cannot write the glossary"
  squad_emit CONFIG_FILE "$CFG"; squad_emit GLOSSARY_FILE "$ROOT/.squad/glossary.md"
  squad_emit OUTCOME initialised; squad_emit CHANGED yes
  exit 0 ;;

prepare)
  [ $# -eq 1 ] || squad_fail 2 "usage: ready.sh prepare <key>"
  KEY="$1"
  resolve_paths
  # No config file means tracker github (read-ticket's own default).
  RT_CFG=""; [ -f "$SQUAD_DIR_R/config.json" ] && RT_CFG="$SQUAD_DIR_R/config.json"
  RT_OUT="$(bash "$HOOKS_CORE/read-ticket" "$KEY" ${RT_CFG:+--config "$RT_CFG"} 2>"${TMPDIR:-/tmp}/ready-rt.$$")"; RC=$?
  RT_ERR="$(tr '\n' ' ' < "${TMPDIR:-/tmp}/ready-rt.$$")"; rm -f "${TMPDIR:-/tmp}/ready-rt.$$"
  if [ "$RC" -ne 0 ]; then
    printf '%s\n' "$RT_OUT" | grep '^REASON=' | head -n 1
    squad_fail "$RC" "${RT_ERR:-read-ticket failed for $KEY (exit $RC)}"
  fi
  TICKET="$(printf '%s\n' "$RT_OUT" | sed -n 's/^TICKET_FILE=//p' | head -n 1)"
  [ -f "$TICKET" ] || fail20 no-ticket-file "read-ticket reported no ticket file"
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/ready-work.XXXXXX")" || fail20 tmp-failed "cannot create a work dir"
  squad_emit TICKET_FILE "$TICKET"; squad_emit STATE_DIR "$STATE_DIR_R"
  squad_emit OUT_DIR "$STATE_DIR_R/readiness/$KEY"; squad_emit GLOSSARY "$(glossary_path)"
  squad_emit WORK_DIR "$WORK"; squad_emit OUTCOME prepared
  exit 0 ;;

lint)
  [ "${1:-}" = --file ] && [ $# -eq 2 ] || squad_fail 2 "usage: ready.sh lint --file <path>"
  [ -r "$2" ] || fail20 unreadable "cannot read $2"
  resolve_paths
  run_lint "$2"; exit $? ;;

write)
  KEY="${1:-}"; [ $# -gt 0 ] && shift
  READER=""; CLAR=""; CHAL=""; WORK=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --reader|--clarifications|--challenge|--work-dir)
        [ $# -ge 2 ] || squad_fail 2 "$1 requires a value"
        case "$1" in --reader) READER="$2" ;; --clarifications) CLAR="$2" ;; --challenge) CHAL="$2" ;; --work-dir) WORK="$2" ;; esac
        shift 2 ;;
      *) squad_fail 2 "unknown argument: $1" ;;
    esac
  done
  [ -n "$KEY" ] && [ -n "$READER" ] && [ -n "$CLAR" ] || squad_fail 2 "usage: ready.sh write <key> --reader <f> --clarifications <f> [--challenge <f>] [--work-dir <d>]"
  case "$KEY" in *[!A-Za-z0-9._-]*|.|..|.*) squad_fail 2 "invalid ticket key '$KEY'" ;; esac
  [ -r "$READER" ] && [ -r "$CLAR" ] || fail20 unreadable "cannot read $READER or $CLAR"
  [ -z "$CHAL" ] || [ -r "$CHAL" ] || fail20 unreadable "cannot read $CHAL"
  resolve_paths
  TICKET="$STATE_DIR_R/readiness/tickets/$KEY.json"
  [ -f "$TICKET" ] || fail10 no-ticket "no ticket file for $KEY; run prepare first"
  OUT_DIR="$STATE_DIR_R/readiness/$KEY"

  TMPD="$(mktemp -d "${TMPDIR:-/tmp}/ready-write.XXXXXX")" || fail20 tmp-failed "cannot create a temp dir"
  [ -n "$TMPD" ] && [ -d "$TMPD" ] || fail20 tmp-failed "cannot create a temp dir"
  trap 'rm -rf "$TMPD"' EXIT   # lint:tmp-ok

  bash "$HERE/squad-readiness.sh" result --reader "$READER" --key "$KEY" --ticket "$TICKET" --out "$TMPD/result.json" >/dev/null 2>"$TMPD/err"; RC=$?
  [ "$RC" -eq 0 ] || squad_fail "$RC" "$(tr '\n' ' ' < "$TMPD/err")"

  # The text the patch will carry, without markers, so it can be linted.
  python3 "$HERE/ready-build.py" body --clarifications "$CLAR" --result "$TMPD/result.json" --out "$TMPD/body.md" 2>"$TMPD/err"; RC=$?
  [ "$RC" -eq 0 ] || squad_fail "$RC" "$(tr '\n' ' ' < "$TMPD/err")"
  : > "$TMPD/lint-body.out"
  if [ -s "$TMPD/body.md" ]; then
    run_lint "$TMPD/body.md" > "$TMPD/lint-body.out" 2>"$TMPD/err"; RC=$?
    { [ "$RC" -eq 0 ] || [ "$RC" -eq 10 ]; } || squad_fail 20 "ste-lint failed on the patch text"
  fi
  run_lint "$READER" > "$TMPD/lint-reader.out" 2>"$TMPD/err"; RC=$?
  { [ "$RC" -eq 0 ] || [ "$RC" -eq 10 ]; } || squad_fail 20 "ste-lint failed on the Reader text"

  CHAL_ARGS=""
  [ -n "$CHAL" ] && CHAL_ARGS="$CHAL"
  python3 "$HERE/ready-build.py" assemble --result "$TMPD/result.json" --body "$TMPD/body.md" \
    --lint "$TMPD/lint-body.out" --lint "$TMPD/lint-reader.out" \
    --patch-md "$TMPD/patch.md" ${CHAL_ARGS:+--challenge "$CHAL_ARGS"} 2>"$TMPD/err"; RC=$?
  [ "$RC" -eq 0 ] || squad_fail "$RC" "$(tr '\n' ' ' < "$TMPD/err")"

  VAL="$(python3 "$HOOKS_CORE/squad-validate.py" --schema readiness-result --file "$TMPD/result.json" 2>&1)"; RC=$?
  if [ "$RC" -ne 0 ]; then
    [ "$RC" -eq 10 ] && fail10 invalid-result "result for $KEY is invalid: $(printf '%s' "$VAL" | tr '\n' ' ')"
    fail20 validator-failed "the validator failed (exit $RC)"
  fi

  mkdir -p "$OUT_DIR" || fail20 write-failed "cannot create $OUT_DIR"
  cp "$TMPD/result.json" "$OUT_DIR/result.json" && cp "$TMPD/patch.md" "$OUT_DIR/patch.md" || fail20 write-failed "cannot write under $OUT_DIR"
  case "$WORK" in */ready-work.*) [ -d "$WORK" ] && rm -rf "$WORK" ;; esac   # lint:tmp-ok

  squad_emit VERDICT "$(jq -r .verdict "$OUT_DIR/result.json")"
  squad_emit BLOCKERS "$(jq -r .counts.blockers "$OUT_DIR/result.json")"
  squad_emit GUESSES "$(jq -r .counts.guesses "$OUT_DIR/result.json")"
  squad_emit INFERRED "$(jq -r .counts.inferred "$OUT_DIR/result.json")"
  squad_emit STE_FINDINGS "$(jq -r '.ste_findings | length' "$OUT_DIR/result.json")"
  squad_emit RESULT_FILE "$OUT_DIR/result.json"; squad_emit PATCH_FILE "$OUT_DIR/patch.md"
  squad_emit OUTCOME written; squad_emit CHANGED yes
  exit 0 ;;
esac
