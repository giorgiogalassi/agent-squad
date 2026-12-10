#!/usr/bin/env bash
# lore-map.sh -- writes one project mapping into the vault config, choosing the
# target deterministically (#372). Called by `/seed` and `lore start`. Contract:
# SCRIPT_CONTRACT.md (KEY=value lines on stdout).
#
# Usage: lore-map.sh set --root <path> --name <display> [--local] [--vault <dir>]
#        lore-map.sh ignore [--vault <dir>]
#
# set: `projects[<root>] = <name>` goes to lore-config.local.json when --local is
#   passed or the vault git-ignores projects/<name>/ (lore_local_only), else to
#   lore-config.json. A local-only name never reaches the tracked file. The tracked
#   write is committed through lore commit; the local file is never
#   committed and the vault .gitignore is made to list it. On a local target
#   projects/<name>/ is also added to the untracked .git/info/exclude so every vault
#   writer sees the project as local-only; tracked files there get a stderr notice.
# ignore: creates the vault .gitignore listing lore-config.local.json, or appends
#   the line when missing; committed when the vault is a git repo.
#
# Stdout: OUTCOME=applied|unchanged  CHANGED=yes|no  [TARGET=local|tracked
#   TRACKED_FILES=yes|no]. TRACKED_FILES=yes: projects/<name>/ already has tracked
#   files on a local target (the stderr notice carries the `git rm -r --cached`
#   command); `no` otherwise. Exit stays 0.
# Exit: 0 ok, 2 usage, 10 precondition (no jq, no vault, config is not valid JSON),
#       20 resolution or I/O failure.
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"

VERB="${1:-}"; [ $# -gt 0 ] && shift
VAULT=""; ROOT=""; NAME=""; LOCAL=no
while [ $# -gt 0 ]; do
  case "$1" in
    --vault) [ $# -ge 2 ] || lore_fail 2 "--vault needs a value"; VAULT="$2"; shift 2 ;;
    --root) [ $# -ge 2 ] || lore_fail 2 "--root needs a value"; ROOT="$2"; shift 2 ;;
    --name) [ $# -ge 2 ] || lore_fail 2 "--name needs a value"; NAME="$2"; shift 2 ;;
    --local) LOCAL=yes; shift ;;
    *) lore_fail 2 "lore-map.sh: unknown option $1" ;;
  esac
done
case "$VERB" in set|ignore) ;; *) lore_fail 2 "usage: lore-map.sh set|ignore [options]" ;; esac
if [ "$VERB" = set ]; then
  [ -n "$ROOT" ] && [ -n "$NAME" ] || lore_fail 2 "set needs --root and --name"
  # Canonical key (#440): the same physical path path-resolve.sh looks up.
  [ -d "$ROOT" ] && ROOT="$(cd "$ROOT" && pwd -P)"
fi

if [ -z "$VAULT" ]; then
  SQUAD_ALLOW_UNMAPPED=1 lore_resolve || lore_fail 20 "path resolution failed"
  VAULT="$VAULT_PATH"
fi
[ -d "$VAULT" ] || lore_fail 10 "no vault at $VAULT"

is_git_vault() { [ "$(git -C "$VAULT" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$VAULT" && pwd -P)" ]; }

# ensure_ignore: 0 changed, 1 already listed; 20 on I/O error.
ensure_ignore() {
  local gi="$VAULT/.gitignore"
  # The pattern also covers lore-config.local.json.tmp.<pid> left by a killed write.
  if [ -f "$gi" ] && grep -qxF 'lore-config.local.json*' "$gi"; then return 1; fi
  if [ -s "$gi" ] && [ -n "$(tail -c 1 "$gi")" ]; then printf '\n' >> "$gi" || return 20; fi
  printf 'lore-config.local.json*\n' >> "$gi" || return 20
  return 0
}

if [ "$VERB" = ignore ]; then
  rc=0; ensure_ignore || rc=$?
  [ "$rc" = 20 ] && lore_fail 20 "cannot write $VAULT/.gitignore"
  if [ "$rc" = 1 ]; then lore_emit OUTCOME unchanged; lore_emit CHANGED no; exit 0; fi
  LORE_COMMIT_NONE=0
  is_git_vault && { _cout="$(bash "$HOOK_DIR/lore" commit --vault "$VAULT" --vault-level --message "[lore] ignore local config" --paths .gitignore)" || lore_commit_fail $? "$_cout"; }
  if [ "$LORE_COMMIT_NONE" = 1 ]; then lore_emit OUTCOME unchanged; lore_emit CHANGED no; else lore_emit OUTCOME applied; lore_emit CHANGED yes; fi
  exit 0
fi

command -v jq >/dev/null 2>&1 || lore_fail 10 "jq is required to write the mapping"

if [ "$LOCAL" = yes ] || lore_local_only "$VAULT" "$NAME"; then
  TARGET=local; FILE="$VAULT/lore-config.local.json"
else
  TARGET=tracked; FILE="$VAULT/lore-config.json"
fi

if [ -s "$FILE" ]; then
  jq empty "$FILE" >/dev/null 2>&1 || lore_fail 10 "$(basename "$FILE") is not valid JSON; fix it by hand, it was not touched"
  SRC="$FILE"
else
  SRC=""
fi

CHANGED=no; TRACKED_FILES=no
if [ "$TARGET" = local ]; then
  # Make the whole vault treat the project as local-only (lore_local_only, #351):
  # an entry in .git/info/exclude is untracked, so the name is never committed.
  if is_git_vault && ! lore_local_only "$VAULT" "$NAME"; then
    EXC="$(git -C "$VAULT" rev-parse --git-path info/exclude 2>/dev/null)"
    case "$EXC" in /*) ;; *) EXC="$VAULT/$EXC" ;; esac
    mkdir -p "$(dirname "$EXC")" || lore_fail 20 "cannot write $EXC"
    # A last line without a newline would swallow the entry and it would never match.
    if [ -s "$EXC" ] && [ -n "$(tail -c 1 "$EXC")" ]; then
      printf '\n' >> "$EXC" || lore_fail 20 "cannot write $EXC"
    fi
    # A re-run after an exit-20 failure must not append the entry a second time.
    if ! grep -qxF "projects/$NAME/" "$EXC" 2>/dev/null; then
      printf 'projects/%s/\n' "$NAME" >> "$EXC" || lore_fail 20 "cannot write $EXC"
    fi
    # --no-index: tracked files under the folder do not count against the rule.
    git -C "$VAULT" check-ignore -q --no-index "projects/$NAME/status.md" >/dev/null 2>&1 \
      || lore_fail 20 "projects/$NAME/ is still not ignored after writing $EXC (a negation pattern in .gitignore?)"
    CHANGED=yes
  fi
  if is_git_vault && [ -n "$(git -C "$VAULT" ls-files -- "projects/$NAME" 2>/dev/null | head -1)" ]; then
    TRACKED_FILES=yes
    echo "lore-map: projects/$NAME/ already has tracked files in the vault; ignoring does not untrack them. Run: git -C \"$VAULT\" rm -r --cached \"projects/$NAME\" (not done for you)" >&2
  fi
  # Ignore rule first: the name must never exist in the vault before it is ignored.
  rc=0; ensure_ignore || rc=$?
  [ "$rc" = 20 ] && lore_fail 20 "cannot write $VAULT/.gitignore"
  if [ "$rc" = 0 ]; then
    _prev="$CHANGED"; CHANGED=yes
    LORE_COMMIT_NONE=0
    is_git_vault && { _cout="$(bash "$HOOK_DIR/lore" commit --vault "$VAULT" --vault-level --message "[lore] ignore local config" --paths .gitignore)" || lore_commit_fail $? "$_cout"; }
    [ "$LORE_COMMIT_NONE" = 1 ] && CHANGED="$_prev"
  fi
fi

if [ -n "$SRC" ] && [ "$(jq -r --arg k "$ROOT" '.projects[$k] // empty' "$SRC")" = "$NAME" ]; then
  :
else
  TMP="$FILE.tmp.$$"
  trap 'rm -f "$TMP"' EXIT
  if [ -n "$SRC" ]; then
    jq --arg k "$ROOT" --arg n "$NAME" '.projects[$k] = $n' "$SRC" > "$TMP"
  else
    echo '{"projects":{}}' | jq --arg k "$ROOT" --arg n "$NAME" '.projects[$k] = $n' > "$TMP"
  fi || lore_fail 20 "jq failed; $(basename "$FILE") was not touched"
  mv "$TMP" "$FILE" || lore_fail 20 "cannot write $FILE"
  _prev="$CHANGED"; CHANGED=yes
  if [ "$TARGET" = tracked ]; then
    LORE_COMMIT_NONE=0
    is_git_vault && { _cout="$(bash "$HOOK_DIR/lore" commit --vault "$VAULT" --project "$NAME" --message "[lore] map project $NAME" --paths lore-config.json)" || lore_commit_fail $? "$_cout"; }
    [ "$LORE_COMMIT_NONE" = 1 ] && CHANGED="$_prev"
  fi
fi

if [ "$TARGET" = local ]; then
  # A root already in the tracked config is moved out of it; history is not rewritten.
  TRK="$VAULT/lore-config.json"
  if [ -s "$TRK" ] && jq empty "$TRK" >/dev/null 2>&1 \
     && [ -n "$(jq -r --arg k "$ROOT" '.projects[$k] // empty' "$TRK")" ]; then
    TTMP="$TRK.tmp.$$"
    trap 'rm -f "${TMP:-}" "$TTMP"' EXIT
    jq --arg k "$ROOT" 'del(.projects[$k])' "$TRK" > "$TTMP" || lore_fail 20 "jq failed; lore-config.json was not touched"
    mv "$TTMP" "$TRK" || lore_fail 20 "cannot write $TRK"
    # Message and project argument are name-free on purpose: no branch, worktree or PR title.
    LORE_COMMIT_NONE=0
    is_git_vault && { _cout="$(bash "$HOOK_DIR/lore" commit --vault "$VAULT" --vault-level --message "[lore] unmap project from shared config" --paths lore-config.json)" || lore_commit_fail $? "$_cout"; }
    echo "lore-map: the project name is still in the vault git history; history was not rewritten" >&2
    [ "$LORE_COMMIT_NONE" = 1 ] || CHANGED=yes
  fi
fi
if [ "$CHANGED" = yes ]; then lore_emit OUTCOME applied; else lore_emit OUTCOME unchanged; fi
lore_emit CHANGED "$CHANGED"; lore_emit TARGET "$TARGET"; lore_emit TRACKED_FILES "$TRACKED_FILES"
exit 0
