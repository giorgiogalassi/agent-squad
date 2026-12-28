#!/usr/bin/env bash
# lore-redact.sh -- the one owner of name redaction (#425, #865): the term set, the matcher,
# the writers' filter, the pre-commit guard and the `lore check` scan. Sourced by
# lore-common.sh; do not execute. Bash 3.2.
#
# Terms: the names of the local-only projects (folders of projects/ the vault git-ignores),
# plus `clients` and `redact` of lore-config.local.json, never of the tracked lore-config.json.
# Matching is literal, ASCII case-insensitive, and on word boundaries: a term does not match
# when a letter or digit touches it, so `-`, `_`, `.`, `/` and spaces all delimit it.
# A tracked project's name is already in the vault tree, so its structure is exempt: files under
# its own folder, a `projects/<name>/` path or link, its index.md row and lore-config.json.
# A config that cannot be used (no jq, not a JSON object, a wrong type) warns and leaves those
# terms out; the folder names still apply. Nothing here ever prints a term.
# A "term set" is lines of terms, plus \001<name> per tracked project and \002<name> for the
# project being written.

LORE_REDACT_TOKEN="client-project"

# lore_redact_main <vault>: the main checkout of <vault> (a session worktree has neither
# lore-config.local.json nor the local-only folders). Non-zero when git cannot name it.
lore_redact_main() {
  local c
  c="$(lore_git_common_dir "$1")"
  [ -n "$c" ] || [ ! -e "$1/.git" ] || return 1
  if [ "${c##*/}" = .git ]; then printf '%s' "${c%/*}"; else printf '%s' "$1"; fi
}

# lore_local_names <vault>: names of the vault's local-only projects, one per line.
lore_local_names() {
  local all shared
  all="$(for d in "$1"/projects/*/; do [ -d "$d" ] || continue; d="${d%/}"; printf '%s\n' "${d##*/}"; done)"
  [ -n "$all" ] || return 0
  shared="$(printf '%s\n' "$all" | lore_shared_projects "$1")" || return 1
  printf '%s\n' "$all" | grep -vxF -- "$shared"
  [ $? -le 1 ]
}

# lore_redact_config <vault>: t<TAB><term> and w<TAB><reason> lines from lore-config.local.json.
# Non-zero when jq fails for any other reason than the file's content (exit 4 or 5: not JSON).
lore_redact_config() {
  local f="$1/lore-config.local.json"
  [ -f "$f" ] || return 0
  if ! command -v jq >/dev/null 2>&1; then printf 'w\tjq not found, lore-config.local.json not read\n'; return 0; fi
  jq -r 'if type != "object" then "w\tlore-config.local.json is not a JSON object"
    else (["clients", "redact"][] as $k | .[$k]
      | if . == null then empty
        elif type == "string" then "t\t" + .
        elif type == "array" and all(.[]; type == "string") then "t\t" + .[]
        else "w\t`" + $k + "` in lore-config.local.json must be a string or a list of strings",
             (if type == "array" then "t\t" + (.[] | strings) else empty end) end) end' "$f" 2>/dev/null
  case $? in
    0) ;;
    4|5) printf 'w\tlore-config.local.json is not valid JSON\n' ;;
    *) echo "lore: jq failed on lore-config.local.json; its terms are unknown" >&2; return 1 ;;
  esac
}

# lore_redact_terms <vault> [<checkout>]: the term set; no term, no output. Returns non-zero
# when it could not be built. <checkout>: where the commit happens (a session worktree).
lore_redact_terms() {
  local v root cfg locals terms pub tab
  v="$(lore_redact_main "$1")" || { echo "lore: git cannot name the vault checkout of $1" >&2; return 1; }
  root="${2:-$1}"; tab="$(printf '\t')"
  if command -v jq >/dev/null 2>&1 && grep -q '"redact"' "$v/lore-config.json" 2>/dev/null \
     && [ "$(jq -r 'has("redact")' "$v/lore-config.json" 2>/dev/null)" = true ]; then
    echo "lore: \`redact\` in lore-config.json is ignored; put it in lore-config.local.json" >&2
  fi
  cfg="$(lore_redact_config "$v")" || return 1
  printf '%s\n' "$cfg" | sed -n "s/^w$tab\(.*\)/lore: \1; those terms are not applied/p" >&2
  locals="$(lore_local_names "$v")" || return 1
  terms="$(set -o pipefail
    { printf '%s\n' "$locals"; printf '%s\n' "$cfg" | sed -n "s/^t$tab//p"; } \
      | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d' | LC_ALL=C sort -u)" || return 1
  [ -n "$terms" ] || return 0
  # Tracked projects: the folders, and the names lore-config.json maps.
  pub="$({ for d in "$v"/projects/*/ "$root"/projects/*/; do [ -d "$d" ] && basename "$d"; done
           command -v jq >/dev/null 2>&1 && jq -r '.projects[]? | strings' "$root/lore-config.json" 2>/dev/null
         } | sed '/^$/d' | LC_ALL=C sort -u | lore_shared_projects "$v")" || return 1
  printf '%s\n' "$terms"
  [ -z "$pub" ] || printf '%s\n' "$pub" | sed "s/^/$(printf '\001')/"
}

# lore_redact_terms_own <vault> <project>: the term set for text that belongs to <project>.
lore_redact_terms_own() {
  local t
  t="$(lore_redact_terms "$1")" || return 1
  [ -n "$t" ] || return 0
  printf '%s\n\002%s\n' "$t" "${2:-}"
}

# One awk program for every use. LR_TERMS: the term set. -v mode:
#   redact  print stdin with each match replaced
#   last    like redact, on the last \037-separated field only
#   new     files <old> -: lines of <old> pass as they are; others are redacted outside links
#   diff    stdin is `git diff -U0`: print <path>:<line> for each added line with a match
#   grep    stdin is `git grep -n ... HEAD`: print <path>:<line> for each real match
#   paths   stdin is a path per line: print <path>:0 for each path with a match
# A printed path is itself redacted.
LORE_REDACT_AWK='
function alnum(c) { return c ~ /^[A-Za-z0-9]$/ }
function owner(p) { if (p !~ /^projects\/[^\/]+\//) return ""; split(p, seg, "/"); return tolower(seg[2]) }
# Is the tracked project name t, at position i of low, part of the vault structure?
function exempt(t, low, i, own, path,   before, after) {
  if (t == own || path == "lore-config.json") return 1
  before = substr(low, 1, i - 1); after = substr(low, i + length(t))
  if (before ~ /(^|[^a-z0-9])projects\/$/ && substr(after, 1, 1) == "/") return 1
  if (before ~ /\[$/ && (index(after, "](/projects/" t "/") == 1 || index(after, "](projects/" t "/") == 1)) return 1
  if (tolower(path) == "index.md" && ((substr(low, 1, 1) == "|" && index(low, "projects/" t "/")) || low == "name: " t)) return 1
  return 0
}
# A link as compared with the ones already held: punctuation after a URL is not part of it.
function bare(u) { if (u ~ /^https?:/) sub(/[.,;:!?]+$/, "", u); return u }
function red(s, own, path, old,   low, out, i, n, j, l, any, u) {
  HIT = 0; low = tolower(s); any = 0
  for (j = 1; j <= nt; j++) if (index(low, T[j])) { any = 1; break }
  if (!any) return s
  out = ""; n = length(s); i = 1
  while (i <= n) {
    if (substr(low, i, length(tok)) == tok) { out = out substr(s, i, length(tok)); i += length(tok); continue }
    if (old != "" && match(substr(low, i), "^" LINK)) {
      u = bare(substr(low, i, RLENGTH))
      if (index(old "\n", "\n" u "\n")) { out = out substr(s, i, length(u)); i += length(u); continue }
    }
    for (j = 1; j <= nt; j++) {
      l = length(T[j])
      if (substr(low, i, l) != T[j]) continue
      if (i > 1 && alnum(substr(T[j], 1, 1)) && alnum(substr(s, i - 1, 1))) continue
      if (i + l <= n && alnum(substr(T[j], l, 1)) && alnum(substr(s, i + l, 1))) continue
      if ((T[j] in PUB) && exempt(T[j], low, i, own, path)) { out = out substr(s, i, l); i += l; j = 0; break }
      if (T[j] in TERM) break
    }
    if (j == 0) continue
    if (j <= nt) { out = out tok; i += l; HIT = 1; continue }
    out = out substr(s, i, 1); i++
  }
  return out
}
function report(path, line,   p) { p = red(path, owner(path), ""); print p ":" line }
function add(t,   j) {   # longest first
  if (t in SEEN) return
  SEEN[t] = 1
  for (j = nt; j >= 1 && length(T[j]) < length(t); j--) T[j + 1] = T[j]
  T[j + 1] = t; nt++
}
# A line of a moved entry: the archive move rewrites its links to the archive file.
function moved(p, s) { sub(/[^\/]*$/, "", p); gsub(/decisions-archive\.md#/, "decisions.md#", s); return p SUBSEP s }
# Does HEAD hold the entry or anchor <id> in folder d? A -<n> suffix only tells same titles apart.
function held(d, id) {
  if ((d, id) in ID) return 1
  sub(/-[0-9]+$/, "", id)
  return (d, id) in ID
}
# In a decisions file, the references to entries HEAD already holds are not new text.
function known(p, s,   d, i, k, r, f, head) {
  if (p !~ /(^|\/)decisions(-archive)?\.md$/) return s
  d = p; sub(/[^\/]*$/, "", d)
  if (s ~ /^<a id="d-[0-9][a-z0-9-]*"><\/a>$/) return held(d, substr(s, 8, length(s) - 13)) ? "" : s
  head = ""
  while (match(s, /decisions(-archive)?\.md#d-[0-9][a-z0-9-]*/)) {
    f = substr(s, RSTART, RLENGTH); k = index(f, "#")
    head = head substr(s, 1, RSTART - 1); s = substr(s, RSTART + RLENGTH)
    head = head (held(d, substr(f, k + 1)) ? "decisions.md#" : f)
  }
  s = head s
  for (i = 1; i <= nr; i++) {
    r = "[" REF[i] "]("
    while (REF[i] != "" && (k = index(s, r))) s = substr(s, 1, k - 1) "[](" substr(s, k + length(r))
  }
  return s
}
BEGIN {
  LINK = "(\\]\\([^)]*\\)|\\[\\[[^]|]*|https?://[^ )>]+)"
  nk = split(ENVIRON["LR_LINKS"], KL, "\n")
  for (i = 1; i <= nk; i++) if ((k = index(KL[i], "\t"))) { d = substr(KL[i], 1, k - 1); HEADLINKS[d] = HEADLINKS[d] "\n" bare(tolower(substr(KL[i], k + 1))) }
  nk = split(ENVIRON["LR_IDS"], KL, "\n")
  for (i = 1; i <= nk; i++) if ((k = index(KL[i], "\t"))) ID[substr(KL[i], 1, k - 1), substr(KL[i], k + 1)] = 1
  tok = ENVIRON["LR_TOKEN"]; m = split(ENVIRON["LR_TERMS"], a, "\n")
  for (i = 1; i <= m; i++) {
    mark = substr(a[i], 1, 1)
    if (mark == "\001") { t = tolower(substr(a[i], 2)); PUB[t] = 1; add(t) }
    else if (mark == "\002") OWN = tolower(substr(a[i], 2))
    else if (a[i] != "") { t = tolower(a[i]); TERM[t] = 1; add(t) }
  }
  nr = split(ENVIRON["LR_REFS"], REF, "\n")
}
mode == "redact" { print red($0, OWN, ""); next }
mode == "last" { k = split($0, f, "\037"); f[k] = red(f[k], OWN, ""); s = f[1]; for (i = 2; i <= k; i++) s = s "\037" f[i]; print s; next }
mode == "new" { if (FILENAME == ARGV[1]) { OLD[$0] = 1; t = tolower($0); while (match(t, LINK)) { ALL = ALL "\n" bare(substr(t, RSTART, RLENGTH)); t = substr(t, RSTART + RLENGTH) } } else if ($0 in OLD) print; else print red($0, OWN, "", ALL); next }
mode == "paths" { red($0, owner($0), ""); if (HIT) report($0, 0); next }
mode == "grep" {
  s = $0; sub(/^HEAD:/, "", s)
  if (!match(s, /:[0-9]+:/)) next
  p = substr(s, 1, RSTART - 1); ln = substr(s, RSTART + 1, RLENGTH - 2)
  red(substr(s, RSTART + RLENGTH), owner(p), p); if (HIT) report(p, ln); next
}
mode == "diff" {
  if ($0 ~ /^diff --git /) { hunk = 0; next }
  if (!hunk && $0 ~ /^--- /) { q = substr($0, 7); sub(/\t$/, "", q); next }
  if (!hunk && $0 ~ /^\+\+\+ /) { p = substr($0, 7); sub(/\t$/, "", p); next }
  if ($0 ~ /^@@ /) { hunk = 1; split($0, h, " "); split(substr(h[3], 2), c, ","); ln = c[1]; next }
  if (hunk && substr($0, 1, 1) == "-") GONE[moved(q, substr($0, 2))]++
  if (hunk && substr($0, 1, 1) == "+") {
    d = p; sub(/[^\/]*$/, "", d)
    red(known(p, substr($0, 2)), owner(p), p, HEADLINKS[d])
    if (HIT) { nh++; HP[nh] = p; HL[nh] = ln; HK[nh] = moved(p, substr($0, 2)) }
    ln++
  }
}
# A line the same commit removes from the same folder was only moved.
END { for (i = 1; i <= nh; i++) if (GONE[HK[i]] > 0) GONE[HK[i]]--; else report(HP[i], HL[i]) }
'

# lore_redact_awk <mode> <term set> [<file>...]: run the program above (stdin without files).
lore_redact_awk() {
  local mode="$1" terms="$2"
  shift 2
  LR_TERMS="$terms" LR_TOKEN="$LORE_REDACT_TOKEN" LC_ALL=C awk -v mode="$mode" "$LORE_REDACT_AWK" "$@"
}

# lore_redact_apply <term set> <text> [<mode>]: the text with each term replaced. A failed
# matcher returns the text as it is and non-zero: the commit guard then refuses it.
lore_redact_apply() {
  local out
  [ -n "$1" ] || { printf '%s' "$2"; return 0; }
  out="$(printf '%s\n' "$2" | lore_redact_awk "${3:-redact}" "$1")" || { printf '%s' "$2"; return 1; }
  printf '%s' "$out"
}

# lore_redact_terms_for <vault> <project>: the term set that applies to a write into <project>'s
# files: none for a local-only project, whose own files stay unredacted. An empty or
# vault-level project takes them all.
lore_redact_terms_for() {
  if [ -n "${2:-}" ] && lore_local_only "$1" "$2"; then return 0; fi
  lore_redact_terms_own "$1" "${2:-}"
}

# lore_redact_text <vault> <project> <text>: what a writer puts into <project>'s files.
lore_redact_text() { lore_redact_apply "$(lore_redact_terms_for "$1" "$2")" "$3"; }

# lore_redact_msg <vault> <project> <message>: a commit message, redacted. No guard reads the
# message, so non-zero (no term set, or a failed matcher) means: do not commit it.
lore_redact_msg() {
  local terms
  terms="$(lore_redact_terms_own "$1" "$2")" || return 1
  lore_redact_apply "$terms" "$3"
}

# lore_redact_new <vault> <project> <old> <new>: redact, in <new>, the lines <old> does not hold.
lore_redact_new() {
  local terms tmp
  terms="$(lore_redact_terms_for "$1" "$2")" || return 1
  [ -n "$terms" ] || return 0
  tmp="$(mktemp "${TMPDIR:-/tmp}/lore-redact.XXXXXX")" || return 1
  lore_redact_awk new "$terms" "$3" - < "$4" > "$tmp" && cat "$tmp" > "$4" || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
}

# lore_commit_index <root> <index> <path>...: the one answer to "what does a commit of
# <path>s in <root> hold". Builds it in the throwaway <index>: HEAD plus the worktree state of
# every file a <path> selects that is in HEAD, in the real index (force-added too), or new and
# not ignored. A path that selects nothing here adds nothing. An entry the real index flags
# skip-worktree (`ls-files -t`: S, a sparse checkout or update-index) keeps HEAD's version.
# The guard judges this index and lore_redact_commit commits it, never the paths again.
# Non-zero: not built; <index>.err holds git's reason.
lore_commit_index() {
  local root="$1" idx="$2" p head
  shift 2
  # <index>.head: the commit this index is built on (empty: none yet).
  head="$(git -C "$root" rev-parse -q --verify HEAD 2>/dev/null)"
  printf '%s' "$head" > "$idx.head" || return 1
  if [ -n "$head" ]; then
    GIT_INDEX_FILE="$idx" git -C "$root" read-tree "$head" || return 1
  fi
  for p in "$@"; do
    # Non-zero: a path outside this checkout, which this commit cannot hold.
    GIT_INDEX_FILE="$idx" git -C "$root" ls-files -z -- "$p" 2>/dev/null
    git -C "$root" ls-files -z -co --exclude-standard -- "$p" 2>/dev/null
  done > "$idx.list"
  # The throwaway index has no flags, so the flagged names are taken off the list. NUL and
  # newline swap places, \001 standing in, to filter a -z list with line tools.
  (set -o pipefail; git -C "$root" ls-files -z -t | tr '\n\0' '\001\n' | LC_ALL=C sed -n 's/^S //p') > "$idx.skip" || return 1
  if [ -s "$idx.skip" ]; then
    tr '\n\0' '\001\n' < "$idx.list" | LC_ALL=C grep -a -vxF -f "$idx.skip" | tr '\001\n' '\n\0' > "$idx.kept"
    mv "$idx.kept" "$idx.list" || return 1
  fi
  # update-index takes file names, not pathspecs, and no ignore rule applies to them.
  GIT_INDEX_FILE="$idx" git -C "$root" update-index --add --remove --replace -z --stdin < "$idx.list" >/dev/null 2>"$idx.err" || return 1
  [ -s "$idx.skip" ] || return 0
  # --replace drops the entries below a directory that became a file, flagged ones too.
  if GIT_INDEX_FILE="$idx" git -C "$root" diff --cached --no-renames --name-only -z | tr '\n\0' '\001\n' | LC_ALL=C grep -a -xF -f "$idx.skip" >/dev/null; then
    echo "error: a file or directory now stands where a skip-worktree entry is" > "$idx.err"
    return 1
  fi
}

# lore_redact_judge <vault> <root> <term set>: (run in a subshell) <path>:<line> of each match that the index in
# GIT_INDEX_FILE adds to HEAD (added lines, new and renamed paths). Non-zero: not checked.
# A local-only project's own folder is exempt: writers leave its files unredacted.
lore_redact_judge() {
  local v="$1" root="$2" terms="$3" p f dir names refs="" links="" ids=""
  local skip=()
  set -o pipefail
  names="$(lore_local_names "$(lore_redact_main "$v")")" || return 1
  while IFS= read -r p; do
    [ -z "$p" ] || skip[${#skip[@]}]=":(exclude,literal)projects/$p"
  done <<< "$names"
  names="$(git -C "$root" -c core.quotePath=false diff --cached --no-renames --name-only)" || return 1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    dir=""; case "$p" in (*/*) dir="${p%/*}/" ;; esac
    links="$links$(git -C "$root" show "HEAD:$p" 2>/dev/null | grep -oE '\]\([^)]*\)|\[\[[^]|]*|https?://[^ )>]+' | DIR="$dir" awk '{ print ENVIRON["DIR"] "\t" $0 }')"$'\n'
    case "$p" in
      (*decisions.md|*decisions-archive.md)
        # A failed read leaves fewer entries known, which only refuses more.
        for f in "${dir}decisions.md" "${dir}decisions-archive.md"; do
          git -C "$root" cat-file -e "HEAD:$f" 2>/dev/null || continue
          ids="$ids$(git -C "$root" show "HEAD:$f" | bash "${BASH_SOURCE[0]%/*}/decisions-lint.sh" ids - | DIR="$dir" awk '{ print ENVIRON["DIR"] "\t" $0 }')"$'\n'
        done
        if git -C "$root" cat-file -e "HEAD:$p" 2>/dev/null; then
          refs="$refs$(git -C "$root" show "HEAD:$p" | sed -n -E 's/[[:space:]]+$//; s/^## (\[[0-9-]+\]) (\[rule\] )?/\1 /p')"$'\n' || return 1
        fi ;;
    esac
  done <<< "$names"
  # Exclude magic must work under a caller's GIT_LITERAL_PATHSPECS (#922): taken literally,
  # these would select nothing.
  GIT_LITERAL_PATHSPECS=0 git -C "$root" -c core.quotePath=false diff --cached -M --no-color --no-ext-diff --no-textconv \
    --src-prefix=a/ --dst-prefix=b/ -U0 -- ${skip[@]+"${skip[@]}"} | LR_REFS="$refs" LR_LINKS="$links" LR_IDS="$ids" lore_redact_awk diff "$terms" || return 1
  GIT_LITERAL_PATHSPECS=0 git -C "$root" -c core.quotePath=false diff --cached -M --name-only --diff-filter=AR -- ${skip[@]+"${skip[@]}"} \
    | lore_redact_awk paths "$terms"
}

# lore_redact_run <message> <vault> <root> <path>...: build the index of a commit of <path>s,
# judge it and, with a <message>, commit that very index: a line written after the check is not
# in the commit. Without a message only the check runs. 0 clean or committed, 3 nothing to
# commit, 1 failed, 10 refused (REDACT_BLOCKED=<path>:<line> on stderr, line 0 for the path
# itself), also when any step of the check fails. A refusal is kept for the next session start.
lore_redact_run() {
  local msg="$1" v="$2" root="$3" terms d found="" why="" gd rc=0
  shift 3
  terms="$(lore_redact_terms "$v" "$root")" || { echo "lore: commit refused: the redaction guard cannot build its term list" >&2; return 10; }
  [ -n "$terms$msg" ] || return 0
  d="$(mktemp -d "${TMPDIR:-/tmp}/lore-guard.XXXXXX")" || { echo "lore: commit refused: cannot create a temp dir for the redaction guard" >&2; return 10; }
  if ! lore_commit_index "$root" "$d/index" "$@"; then
    why="$(head -n 1 "$d/index.err" 2>/dev/null)"
    [ -z "$why" ] || [ -z "$terms" ] || why="$(lore_redact_apply "$terms" "$why")" || why=""
    echo "lore: commit refused: git cannot build the commit${terms:+, so it was not checked}: ${why:-see the errors above}" >&2
    if [ -n "$terms" ]; then found="(check failed):0"; else rc=1; fi
  elif [ -n "$terms" ]; then
    found="$(GIT_INDEX_FILE="$d/index" lore_redact_judge "$v" "$root" "$terms")" || found="(check failed):0"
  fi
  if [ -n "$found" ]; then
    [ -n "$why" ] || echo "lore: commit refused: a local-only or client name would be committed, or the check failed; remove it and retry" >&2
    printf '%s\n' "$found" | sed 's/^/REDACT_BLOCKED=/' >&2
    gd="$(lore_git_common_dir "$root")" && [ -n "$gd" ] && printf '%s\n' "$found" | paste -sd' ' - > "$gd/lore-redact-refused"
    rc=10
  elif [ "$rc" = 0 ] && [ -n "$msg" ]; then
    lore_commit_checked "$root" "$d/index" "$msg" || rc=$?
  fi
  rm -rf "$d"
  return "$rc"
}

# lore_commit_checked <root> <index> <message>: commit <index> as it is, then level the real
# index for the committed files. 0 committed, 3 nothing to commit, 1 failed.
lore_commit_checked() {
  local root="$1" idx="$2" msg="$3" id=() head out ours parent
  GIT_INDEX_FILE="$idx" git -C "$root" diff --cached --quiet 2>/dev/null
  case $? in 0) return 3 ;; 1) ;; *) return 1 ;; esac
  # <index> is a whole tree: on a HEAD that moved since, it would undo what moved it.
  head="$(cat "$idx.head")"
  if [ "$(git -C "$root" rev-parse -q --verify HEAD 2>/dev/null)" != "$head" ]; then
    echo "lore: HEAD of $root moved during the commit; retry" >&2
    return 1
  fi
  # As a partial commit would: not in the middle of a merge, and not when the real index
  # cannot be written afterwards.
  if git -C "$root" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 \
     || git -C "$root" rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1 \
     || (cd "$root" && [ -e "$(git rev-parse --git-path index.lock)" ]); then
    echo "lore: a merge or cherry-pick is in progress, or index.lock exists, in $root" >&2
    return 1
  fi
  # No git identity (fresh CI runner) would fail the commit silently.
  git -C "$root" config user.name >/dev/null 2>&1 || id+=(-c user.name=lore)
  git -C "$root" config user.email >/dev/null 2>&1 || id+=(-c user.email=lore@localhost)
  # `git commit` and not commit-tree: hooks, signing and the reflog stay. It can read a HEAD
  # that moved after the comparison above, so its parent is checked afterwards. The summary
  # line names the new commit; HEAD may already be a later one.
  out="$(GIT_INDEX_FILE="$idx" git -C "$root" ${id[@]+"${id[@]}"} -c core.abbrev=40 commit -m "$msg")" || return 1
  ours="$(printf '%s\n' "$out" | sed -n -E 's/^\[.* ([0-9a-f]{40,64})\] .*/\1/p' | head -n 1)"
  if [ -z "$ours" ]; then
    echo "lore: cannot read the id of the new commit in $root; check that its parent is ${head:-none}" >&2
    return 1
  fi
  parent="$(git -C "$root" rev-parse -q --verify "$ours^1" 2>/dev/null)"
  if [ "$parent" != "$head" ]; then
    # Only if HEAD is still this commit, so nothing on top of it is dropped.
    if [ -n "$parent" ] && git -C "$root" update-ref -m "lore: undo a commit on a moved HEAD" HEAD "$parent" "$ours" 2>/dev/null; then
      echo "lore: HEAD of $root moved during the commit; the commit was undone; retry" >&2
    else
      echo "lore: HEAD of $root moved during the commit and $ours could not be undone; it undoes that change: run git -C $root revert $ours" >&2
    fi
    return 1
  fi
  lore_commit_level "$root" "$idx" "$ours"
  return 0
}

# lore_commit_level <root> <index> <commit>: bring the real index up to the committed files.
# The commit stands either way, so a failure only prints the command that repairs it.
lore_commit_level() {
  local root="$1" idx="$2" ours="$3" f names="" x=()
  git -C "$root" diff-tree -r -z --root --no-renames --no-commit-id --name-only "$ours" > "$idx.done"
  # core.fileMode=false: a staged +x is only in the real index, and the reset would drop it.
  if [ "$(git -C "$root" config --bool core.filemode 2>/dev/null)" = false ]; then
    while IFS= read -r -d '' f; do
      case "$(GIT_LITERAL_PATHSPECS=1 git -C "$root" ls-files -s -- "$f")" in 100755\ *) x[${#x[@]}]="$f" ;; esac
    done < "$idx.done"
  fi
  if ! GIT_LITERAL_PATHSPECS=1 xargs -0 git -C "$root" reset -q HEAD -- < "$idx.done" >/dev/null 2>&1; then
    while IFS= read -r -d '' f; do names="$names $(printf '%q' "$f")"; done < "$idx.done"
    echo "lore: committed $ours, but the index of $root was not updated; run: git -C $(printf '%q' "$root") reset -q HEAD --$names" >&2
  elif [ "${#x[@]}" -gt 0 ]; then
    git -C "$root" update-index --chmod=+x -- "${x[@]}"
  fi
}

# lore_redact_guard <vault> <root> <path>...: fail closed before anything is moved for a commit
# of <path>s in the checkout <root>. No file and no real index entry changes. 0 or 10.
lore_redact_guard() { lore_redact_run "" "$@"; }

# lore_redact_commit <vault> <root> <message> <path>...: check and commit (lore_redact_run).
lore_redact_commit() {
  local v="$1" root="$2" msg="$3"
  shift 3
  lore_redact_run "$msg" "$v" "$root" "$@"
}

# lore_redact_scan <vault>: REDACT_LEAK=<path>:<line> of every match in a file tracked on HEAD
# (line 0: the path), and REDACT_UNCHECKED=<reason> when configured terms could not be read.
# One git grep and one awk, whatever the number of files and terms.
lore_redact_scan() {
  local v="$1" terms
  git -C "$v" rev-parse -q --verify HEAD >/dev/null 2>&1 || return 0
  lore_redact_config "$(lore_redact_main "$v")" | sed -n "s/^w$(printf '\t')/REDACT_UNCHECKED=/p"
  terms="$(lore_redact_terms "$v" 2>/dev/null)" || { echo "REDACT_UNCHECKED=the term list cannot be built"; return 0; }
  [ -n "$terms" ] || return 0
  {
    git -C "$v" -c core.quotePath=false ls-tree -r --name-only HEAD | lore_redact_awk paths "$terms"
    printf '%s\n' "$terms" | LC_ALL=C sed "/^$(printf '\001')/d" \
      | LC_ALL=C git -C "$v" -c core.quotePath=false grep --no-color -n -I -i -F -f - HEAD -- . 2>/dev/null \
      | lore_redact_awk grep "$terms"
  } | sed 's/^/REDACT_LEAK=/'
  return 0
}
