#!/usr/bin/env bash
# squad-common.sh -- shared guard and output helpers for squad scripts.
# SOURCE this file; do not execute it. Bash 3.2 compatible. Contract:
# see SCRIPT_CONTRACT.md at the repo root.
#
# Functions that EXIT the calling script:   squad_fail
# Functions that RETURN a code (no exit):   squad_resolve, squad_gh_write, squad_gh_write_out,
#                                           squad_apply_on,
#                                           squad_record_local, squad_emit
# The vault functions (squad_vault_*, squad_local_only, ...) live in Lore; reach them with
# squad_lore <verb> (squad-lore).
# Return codes: squad_resolve 0/20; squad_gh_write 0/20;
#   squad_record_local 0 changed / 1 unchanged / 20 I/O error;
#   squad_emit 0/2. The 1 is library-only, never a script exit code; callers
#   under `set -e` must guard it (`squad_record_local ... || rc=$?`).
#

# Directory of this file (core/hooks/).
SQUAD_COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SQUAD_HOOKS_DIR="$SQUAD_COMMON_DIR"
# Directory of the non-core scripts (squad-incidents.sh, lore): the sibling hooks/. Core
# works without it (ADR-0006): empty when absent, and every use below checks the file.
SQUAD_PLUGIN_HOOKS_DIR="$(cd "$SQUAD_COMMON_DIR/../../hooks" 2>/dev/null && pwd)" || SQUAD_PLUGIN_HOOKS_DIR=""

# squad_lore <verb> [args]: run the Lore shim through squad-lore (exit 20 with the fix message
# when Lore is not installed). Returns the exit code; stdout passes through.
squad_lore() { "$SQUAD_COMMON_DIR/squad-lore" "$@"; }

# Pure helpers with no Lore verb (small squad-side copies of what Lore keeps for itself):
# squad_git_common_dir <dir>: absolute git common dir of <dir>'s repo, empty when none.
squad_git_common_dir() {
  local d
  d="$(cd "$1" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null)" && [ -n "$d" ] || return 0
  (cd "$1" && cd "$d" && pwd -P) 2>/dev/null
  return 0
}

# squad_local_only <vault> <project>: 0 when the vault git-ignores the project's folder.
squad_local_only() {
  [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
  git -C "$1" check-ignore -q "projects/$2/status.md" >/dev/null 2>&1
}

# squad_public_name <vault> <project>: the project name, or its public alias (else `local`)
# for a local-only project.
squad_public_name() {
  local f pub=""
  if ! squad_local_only "$1" "$2"; then printf '%s' "$2"; return 0; fi
  f="$1/lore-config.local.json"
  if [ -f "$f" ] && command -v jq >/dev/null 2>&1; then
    pub="$(jq -r --arg n "$2" '. as $c | [($c.projects // {}) | to_entries[] | select(.value == $n) | .key] | map($c.public[.]? // empty | strings) | first // empty' "$f" 2>/dev/null | tr -c 'A-Za-z0-9._-' '-' | sed 's/^-*//; s/-*$//')"
  fi
  printf '%s' "${pub:-local}"
}

# squad_state_name <vault>: the state directory name (last part of STATE_DIR from
# `squad_lore resolve` run for that vault); `.lore` when Lore reports none.
squad_state_name() {
  local sd
  sd="$(SECOND_BRAIN_PATH="$1" squad_lore resolve 2>/dev/null | sed -n 's/^STATE_DIR=//p' | head -n 1)"
  [ -n "$sd" ] && basename "$sd" || printf '.lore'
}

# squad_fail <code> <reason>: one stderr line, then exit <code>.
squad_fail() {
  local code="$1"; shift
  local reason
  reason="$(printf '%s' "$*" | tr '\n' ' ')"
  printf '%s\n' "$reason" >&2
  exit "$code"
}

# squad_incident <component> <exit> <reason> [kind]: record an incident via
# squad-incidents.sh (the plugin's hooks/). Opt-in; silent, never fails, safe under set -e
# and before squad_resolve (store path has its own fallback). Without that script (core
# used alone) it is a no-op with one stderr line, unless SQUAD_INCIDENTS=off.
squad_incident() {
  if [ -z "$SQUAD_PLUGIN_HOOKS_DIR" ] || [ ! -f "$SQUAD_PLUGIN_HOOKS_DIR/squad-incidents.sh" ]; then
    [ "${SQUAD_INCIDENTS:-}" = off ] || echo "squad: incident not recorded (squad-incidents.sh not installed)" >&2
    return 0
  fi
  bash "$SQUAD_PLUGIN_HOOKS_DIR/squad-incidents.sh" record --source script \
    --kind "${4:-failure}" --component "${1:-}" --exit "${2:-}" --reason "${3:-}" \
    --project "${DISPLAY_NAME:-}" --session "${CLAUDE_SESSION_ID:-}" \
    >/dev/null 2>&1 || true
  return 0
}

# squad_fail_incident <component> <code> <reason>: squad_incident, then squad_fail.
squad_fail_incident() {
  squad_incident "$1" "$2" "$3"
  squad_fail "$2" "$3"
}

# squad_resolve: run `squad_lore resolve` and export VAULT_PATH, PROJECT_ROOT,
# DISPLAY_NAME, SQUAD_DIR, TRACKER_MODE, STATE_DIR. Returns 0, or 20 if resolution fails
# or Lore is missing (squad-lore prints the fix message).
squad_resolve() {
  local out line key val
  unset TRACKER_MODE
  if ! out="$(squad_lore resolve)"; then
    echo "squad: lore resolve failed" >&2
    return 20
  fi
  while IFS= read -r line; do
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      VAULT_PATH|PROJECT_ROOT|DISPLAY_NAME|SQUAD_DIR|TRACKER_MODE|STATE_DIR)
        export "$key=$val" ;;
    esac
  done <<EOF2
$out
EOF2
  if [ -z "${TRACKER_MODE:-}" ]; then
    echo "squad: lore resolve did not emit TRACKER_MODE" >&2
    return 20
  fi
  return 0
}

# squad_gh_write <argv...>: the ONLY place a mutating gh verb may run.
# Detached (or unresolved) mode: refuses, executes nothing, returns 20.
# Connected: runs `gh <argv>`; returns 0 on success, 20 on any gh failure
# (gh's own exit code is never passed through). gh stdout goes to stderr so
# stdout stays contract-only.
squad_gh_write() {
  if [ "${TRACKER_MODE:-}" != "connected" ]; then
    echo "squad: refused gh write in ${TRACKER_MODE:-unresolved} mode" >&2
    return 20
  fi
  if gh "$@" >&2; then
    return 0
  fi
  echo "squad: gh $1 failed" >&2
  return 20
}

# squad_github_repo <config-file|-> : prints OWNER/NAME: github.repo from the config
# file, else the origin remote of ${PROJECT_ROOT:-.}. Prints nothing when neither
# gives one (the caller fails). Shared by the GitHub tracker scripts.
squad_github_repo() {
  local config="${1:--}" repo="" url
  if [ "$config" != "-" ] && [ -f "$config" ]; then
    repo="$(jq -r '(.github.repo // empty) | strings' "$config" 2>/dev/null)"
  fi
  if [ -z "$repo" ]; then
    url="$(git -C "${PROJECT_ROOT:-.}" remote get-url origin 2>/dev/null)"
    repo="$(printf '%s' "$url" | sed -n -E 's#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|git@)[^/:]+[:/]+([^/]+/[^/]+)$#\4#p' | sed 's/\.git$//')"
  fi
  printf '%s' "$repo"
}

# squad_apply_on [<config-file>]: prints true or false, whether tracker writes of the
# readiness path are on (#539, #542). The config's `apply` key when it is a boolean, else
# true. Without a config file the default alone. Returns 1 when the config file is not
# valid JSON.
squad_apply_on() {
  local cfg="${1:-}" d=true
  if [ -n "$cfg" ]; then
    jq -r --arg d "$d" 'if (.apply | type) == "boolean" then (.apply | tostring) else $d end' "$cfg" 2>/dev/null || return 1
  else
    printf '%s\n' "$d"
  fi
}

# squad_gh_write_out <out-file> <argv...>: squad_gh_write with gh's stdout kept in
# <out-file> (for `gh issue create`, which prints the new issue's URL). Same guard:
# refuses outside connected mode (20), returns 20 on any gh failure.
squad_gh_write_out() {
  local out="$1"; shift
  if [ "${TRACKER_MODE:-}" != "connected" ]; then
    echo "squad: refused gh write in ${TRACKER_MODE:-unresolved} mode" >&2
    return 20
  fi
  if gh "$@" > "$out"; then
    return 0
  fi
  echo "squad: gh $1 failed" >&2
  return 20
}

# squad_record_local <handoff> <line>: append <line> to <handoff> unless an
# identical line is already present. Creates parent dirs.
# Returns 0 if appended (changed), 1 if already present (unchanged),
# 20 on I/O error.
squad_record_local() {
  local file="$1" line="$2"
  case "$line" in *'
'*) echo "squad: record line must be single-line" >&2; return 20 ;; esac
  mkdir -p "$(dirname "$file")" 2>/dev/null || { echo "squad: cannot create dir for $file" >&2; return 20; }
  if [ -f "$file" ] && grep -qxF -- "$line" "$file"; then
    return 1
  fi
  printf '%s\n' "$line" >> "$file" || { echo "squad: cannot write $file" >&2; return 20; }
  return 0
}

# Text that closes an issue, matched on lowercased input (#888): a closing word, then
# SQUAD_ISSUE_TAIL (optional "**" and ":", then #N, owner/repo#N, GH-N or an issue URL).
SQUAD_CLOSE_WORDS='close[sd]?|fix(es|ed)?|resolve[sd]?'
SQUAD_ISSUE_TAIL='[[:space:]*_]*:?[[:space:]*_]*(([a-z0-9_.-]+/[a-z0-9_.-]+)?#|gh-|https?://github[.]com/[a-z0-9_.-]+/[a-z0-9_.-]+/(issues|pull)/)[0-9]+'

# squad_emit KEY value: print KEY=value on stdout. KEY must match
# ^[A-Z_]+$ ([[:upper:]] class: a-z range globs accept lowercase under UTF-8
# locales in bash 3.2), value must be single-line; backslash is escaped as \\.
# Returns 0, or 2 (with a stderr reason) on invalid input.
squad_emit() {
  local key="${1:-}" val="${2-}"
  case "$key" in
    ''|*[![:upper:]_]*) echo "squad: invalid output key '$key'" >&2; return 2 ;;
  esac
  case "$val" in *'
'*) echo "squad: multi-line value for $key" >&2; return 2 ;; esac
  case "$val" in *$'\r'*) echo "squad: CR in value for $key" >&2; return 2 ;; esac
  val="$(printf '%s' "$val" | sed 's/\\/\\\\/g')"
  printf '%s=%s\n' "$key" "$val"
}

