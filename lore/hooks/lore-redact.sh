#!/usr/bin/env bash
# lore-redact.sh -- the one owner of name redaction (#425, #865): the term set, the matcher,
# the writers' filter, the pre-commit guard and the `lore check` scan. Sourced by
# lore-common.sh; do not execute. Bash 3.2.
#
# Terms: the names of the local-only projects (folders of projects/ the vault git-ignores),
# plus `clients` and `redact` of lore-config.local.json, never of the tracked lore-config.json.
# Matching is literal, ASCII case-insensitive, and on word boundaries: a term does not match
# when a letter or digit touches it, so `-`, `_`, `.`, `/` and spaces all delimit it.
# A missing lore-config.local.json (or no jq, or invalid JSON, which warns) leaves the folder
# names only, for the writers and for the guard. Nothing here ever prints a term.

LORE_REDACT_TOKEN="client-project"

# lore_redact_main <vault>: the main checkout of <vault> (a session worktree has neither
# lore-config.local.json nor the local-only folders).
lore_redact_main() {
  local c
  c="$(lore_git_common_dir "$1")"
  if [ "${c##*/}" = .git ]; then printf '%s' "${c%/*}"; else printf '%s' "$1"; fi
}

# lore_local_names <vault>: names of the vault's local-only projects, one per line.
lore_local_names() {
  local all shared
  all="$(for d in "$1"/projects/*/; do [ -d "$d" ] || continue; d="${d%/}"; printf '%s\n' "${d##*/}"; done)"
  [ -n "$all" ] || return 0
  shared="$(printf '%s\n' "$all" | lore_shared_projects "$1")"
  printf '%s\n' "$all" | grep -vxF -- "$shared"
  return 0
}

# lore_redact_terms <vault>: the terms, one per line; empty and blank entries dropped.
lore_redact_terms() {
  local v f cfg=""
  v="$(lore_redact_main "$1")"
  if command -v jq >/dev/null 2>&1; then
    if grep -q '"redact"' "$v/lore-config.json" 2>/dev/null && [ "$(jq -r 'has("redact")' "$v/lore-config.json" 2>/dev/null)" = true ]; then
      echo "lore: \`redact\` in lore-config.json is ignored; put it in lore-config.local.json" >&2
    fi
    f="$v/lore-config.local.json"
    if [ -f "$f" ]; then
      cfg="$(jq -r '(.clients, .redact) | if type == "array" then .[] else . end | strings' "$f" 2>/dev/null)" \
        || { cfg=""; echo "lore: lore-config.local.json is not valid JSON; its client and redact terms are not applied" >&2; }
    fi
  fi
  { lore_local_names "$v"; printf '%s\n' "$cfg"; } \
    | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$' | LC_ALL=C sort -u
  return 0
}

# One awk program for every use. LR_TERMS: the terms, one per line. -v mode:
#   redact  print stdin with each match replaced; exit 0 when something matched, else 1
#   diff    stdin is `git diff -U0`: print <path>:<line> for each added line with a match
#   grep    stdin is `git grep -n ... HEAD`: print <path>:<line> for each real match
#   paths   stdin is a path per line: print <path>:0 for each path with a match
# A printed path is itself redacted.
LORE_REDACT_AWK='
function alnum(c) { return c ~ /^[A-Za-z0-9]$/ }
function red(s,   low, out, i, n, j, l, any) {
  HIT = 0; low = tolower(s); any = 0
  for (j = 1; j <= nt; j++) if (index(low, T[j])) { any = 1; break }
  if (!any) return s
  out = ""; n = length(s); i = 1
  while (i <= n) {
    if (substr(low, i, length(tok)) == tok) { out = out substr(s, i, length(tok)); i += length(tok); continue }
    for (j = 1; j <= nt; j++) {
      l = length(T[j])
      if (substr(low, i, l) != T[j]) continue
      if (i > 1 && alnum(substr(T[j], 1, 1)) && alnum(substr(s, i - 1, 1))) continue
      if (i + l <= n && alnum(substr(T[j], l, 1)) && alnum(substr(s, i + l, 1))) continue
      break
    }
    if (j <= nt) { out = out tok; i += l; HIT = 1; continue }
    out = out substr(s, i, 1); i++
  }
  return out
}
function report(path, line,   p) { p = red(path); print p ":" line }
BEGIN {
  tok = ENVIRON["LR_TOKEN"]; m = split(ENVIRON["LR_TERMS"], a, "\n")
  for (i = 1; i <= m; i++) if (a[i] != "") {   # longest first
    t = tolower(a[i])
    for (j = nt; j >= 1 && length(T[j]) < length(t); j--) T[j + 1] = T[j]
    T[j + 1] = t; nt++
  }
}
mode == "redact" { r = red($0); if (HIT) changed = 1; print r; next }
mode == "paths" { red($0); if (HIT) report($0, 0); next }
mode == "grep" {
  s = $0; sub(/^HEAD:/, "", s)
  if (!match(s, /:[0-9]+:/)) next
  p = substr(s, 1, RSTART - 1); ln = substr(s, RSTART + 1, RLENGTH - 2)
  red(substr(s, RSTART + RLENGTH)); if (HIT) report(p, ln); next
}
mode == "diff" {
  if ($0 ~ /^diff --git /) { hunk = 0; next }
  if (!hunk && $0 ~ /^\+\+\+ /) { p = substr($0, 7); sub(/\t$/, "", p); next }
  if ($0 ~ /^@@ /) { hunk = 1; split($0, h, " "); split(substr(h[3], 2), c, ","); ln = c[1]; next }
  if (hunk && substr($0, 1, 1) == "+") { red(substr($0, 2)); if (HIT) report(p, ln); ln++ }
}
END { if (mode == "redact") exit (changed ? 0 : 1) }
'

# lore_redact_awk <mode> <terms>: run the program above on stdin.
lore_redact_awk() {
  LR_TERMS="$2" LR_TOKEN="$LORE_REDACT_TOKEN" LC_ALL=C awk -v mode="$1" "$LORE_REDACT_AWK"
}

# lore_redact_apply <terms> <text>: the text with each term replaced.
lore_redact_apply() {
  [ -n "$1" ] || { printf '%s' "$2"; return 0; }
  printf '%s' "$(printf '%s\n' "$2" | lore_redact_awk redact "$1")"
}

# lore_redact_terms_for <vault> <project>: the terms that apply to a write into <project>'s
# files: none for a local-only project, whose own files stay unredacted. An empty or
# vault-level project takes them all.
lore_redact_terms_for() {
  if [ -n "${2:-}" ] && lore_local_only "$1" "$2"; then return 0; fi
  lore_redact_terms "$1"
}

# lore_redact_text <vault> <project> <text>: what a writer puts into <project>'s files.
lore_redact_text() { lore_redact_apply "$(lore_redact_terms_for "$1" "$2")" "$3"; }

# lore_redact_file <vault> <project> <file>: redact <file> in place; untouched when no match.
lore_redact_file() {
  local terms tmp
  [ -f "$3" ] || return 0
  terms="$(lore_redact_terms_for "$1" "$2")"
  [ -n "$terms" ] || return 0
  tmp="$(mktemp "${TMPDIR:-/tmp}/lore-redact.XXXXXX")" || return 1
  if lore_redact_awk redact "$terms" < "$3" > "$tmp"; then cat "$tmp" > "$3" || { rm -f "$tmp"; return 1; }; fi
  rm -f "$tmp"
}

# lore_redact_guard <vault> <root> <path>...: fail closed before a commit of <path>s in the
# checkout <root>. Looks at what the commit would add (added lines, new and renamed paths),
# through a throwaway index: no file and no real index entry changes. 0 clean, 10 refused
# (REDACT_BLOCKED=<path>:<line> on stderr, line 0 for the path itself). A local-only
# project's own folder is exempt: writers leave its files unredacted.
lore_redact_guard() {
  local v="$1" root="$2" terms d p found
  local skip=()
  shift 2
  terms="$(lore_redact_terms "$v")"
  [ -n "$terms" ] || return 0
  while IFS= read -r p; do
    [ -z "$p" ] || skip[${#skip[@]}]=":(exclude,literal)projects/$p"
  done < <(lore_local_names "$(lore_redact_main "$v")")
  d="$(mktemp -d "${TMPDIR:-/tmp}/lore-guard.XXXXXX")" || { echo "lore: commit refused: cannot create a temp dir for the redaction guard" >&2; return 10; }
  found="$(
    export GIT_INDEX_FILE="$d/index"
    if git -C "$root" rev-parse -q --verify HEAD >/dev/null 2>&1; then git -C "$root" read-tree HEAD || exit 1; fi
    # One path at a time: a path absent from this checkout must not stop the others.
    for p in "$@"; do git -C "$root" add -A -- "$p" >/dev/null 2>&1; done
    git -C "$root" -c core.quotePath=false diff --cached -M --no-color --no-ext-diff --no-textconv \
      --src-prefix=a/ --dst-prefix=b/ -U0 -- "$@" ${skip[@]+"${skip[@]}"} | lore_redact_awk diff "$terms"
    git -C "$root" -c core.quotePath=false diff --cached -M --name-only --diff-filter=AR -- "$@" ${skip[@]+"${skip[@]}"} \
      | lore_redact_awk paths "$terms"
  )" || found="(diff unavailable):0"
  rm -rf "$d"
  [ -n "$found" ] || return 0
  echo "lore: commit refused: a local-only or client name would be committed; remove it and retry" >&2
  printf '%s\n' "$found" | sed 's/^/REDACT_BLOCKED=/' >&2
  return 10
}

# lore_redact_scan <vault>: <path>:<line> of every match in a file tracked on HEAD (line 0:
# the path). One git grep and one awk, whatever the number of files and terms.
lore_redact_scan() {
  local v="$1" terms
  git -C "$v" rev-parse -q --verify HEAD >/dev/null 2>&1 || return 0
  terms="$(lore_redact_terms "$v")"
  [ -n "$terms" ] || return 0
  git -C "$v" -c core.quotePath=false ls-tree -r --name-only HEAD | lore_redact_awk paths "$terms"
  printf '%s\n' "$terms" \
    | LC_ALL=C git -C "$v" -c core.quotePath=false grep --no-color -n -I -i -F -f - HEAD -- . 2>/dev/null \
    | lore_redact_awk grep "$terms"
  return 0
}
