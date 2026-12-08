#!/usr/bin/env bash
# lore-migrate-links.sh - `lore migrate links [--apply] [--vault <dir>]` (#683). Sourced by `lore`
# (needs lore-common.sh and lore-links.sh), never executed. Bash 3.2 + awk.
# One-time, dry-run-first move of [[wikilinks]] to CommonMark root-relative links:
#   [[p]] -> [p](/p.md)    [[p|t]] -> [t](/p.md)    [[p\|t]] (table cell) -> [t](/p.md)
# Target resolution: relative to the file, the vault root, then a unique case-insensitive
# basename over the vault's .md files (Obsidian's rule). Left as they are, and reported:
# #heading / ^block anchors (ANCHORED), non-.md targets (NONMD), targets or resolved paths
# with spaces (SPACED), embeds ![[x]] (EMBEDS), several matches (AMBIGUOUS), no match
# (UNRESOLVED; also text holding a bracket, which a CommonMark label cannot carry).
# Wikilinks in fenced or inline code are never touched (SKIPPED_CODE). Hidden directories
# (.git, .claude, .obsidian) are not scanned.

LORE_MIGRATE_LINKS_USAGE="usage: lore migrate links [--apply] [--vault <dir>]"

# Phase 1: FILE<TAB>LINE<TAB>STATE<TAB>RAW per wikilink; STATE live|embed|code.
_mlinks_scan_awk() {
  awk -- '
    function emit(txt, state,   s) {
      s = txt
      while (match(s, /\[\[[^]]+\]\]/)) {
        printf "%s\t%d\t%s\t%s\n", FILENAME, FNR, state, substr(s, RSTART, RLENGTH)
        s = substr(s, RSTART + RLENGTH)
      }
    }
    FNR == 1 { fence = "" }
    {
      line = $0
      if (match(line, /^ ? ? ?(```+|~~~+)/)) {
        s = substr(line, RSTART, RLENGTH); gsub(/^ +/, "", s); c = substr(s, 1, 1)
        if (fence == "") { fence = c; next }
        if (fence == c) { fence = ""; next }
      }
      if (fence != "") { emit(line, "code"); next }
      live = ""; rest = line
      while (match(rest, /`[^`]*`/)) {
        a = RSTART; l = RLENGTH   # emit() calls match() too
        live = live substr(rest, 1, a - 1) "\001"
        emit(substr(rest, a, l), "code")
        rest = substr(rest, a + l)
      }
      live = live rest; prev = ""; s = live
      while (match(s, /\[\[[^]]+\]\]/)) {
        p = (RSTART > 1) ? substr(s, RSTART - 1, 1) : prev
        printf "%s\t%d\t%s\t%s\n", FILENAME, FNR, (p == "!" ? "embed" : "live"), substr(s, RSTART, RLENGTH)
        prev = "]"; s = substr(s, RSTART + RLENGTH)
      }
    }' "$@"
}

# Phase 2: rewrite <file> with the RAW<TAB>NEW pairs of <map>; same code/embed rules as phase 1.
# hasnl=0 keeps a missing final newline missing.
_mlinks_rewrite_awk() {  # <hasnl> <map> <file>
  awk -v hasnl="$1" -- '
    function conv(txt,   out, s, p, prev, raw) {
      out = ""; s = txt; prev = ""
      while (match(s, /\[\[[^]]+\]\]/)) {
        p = (RSTART > 1) ? substr(s, RSTART - 1, 1) : prev
        raw = substr(s, RSTART, RLENGTH)
        out = out substr(s, 1, RSTART - 1) ((p != "!" && (raw in map)) ? map[raw] : raw)
        prev = "]"; s = substr(s, RSTART + RLENGTH)
      }
      return out s
    }
    NR == FNR { i = index($0, "\t"); if (i > 1) map[substr($0, 1, i - 1)] = substr($0, i + 1); next }
    FNR == 1 { fence = "" }
    {
      line = $0; out = line; isfence = 0
      if (match(line, /^ ? ? ?(```+|~~~+)/)) {
        s = substr(line, RSTART, RLENGTH); gsub(/^ +/, "", s); c = substr(s, 1, 1)
        if (fence == "") { fence = c; isfence = 1 } else if (fence == c) { fence = ""; isfence = 1 }
      }
      if (!isfence && fence == "") {
        out = ""; rest = line
        while (match(rest, /`[^`]*`/)) {
          a = RSTART; l = RLENGTH   # conv() calls match() too
          out = out conv(substr(rest, 1, a - 1)) "\001"
          spans[++n] = substr(rest, a, l)
          rest = substr(rest, a + l)
        }
        # A code span ends a segment; "\001" stands for it so the next segment sees no "!".
        out = out conv(rest)
        k = 0
        while ((j = index(out, "\001")) > 0) { out = substr(out, 1, j - 1) spans[++k] substr(out, j + 1) }
        n = 0
      }
      if (FNR > 1) printf "\n"
      printf "%s", out
    }
    END { if (hasnl == 1 && NR > FNR) printf "\n" }' "$2" "$3"
}

# _mlinks_canon_case <rel>: the $T/files entry equal to <rel> (exact first, else case-insensitive); empty when none.
# Non-.md paths pass through unchanged. Bash 3.2: no ${var,,}.
_mlinks_canon_case() {
  case "$1" in
    *.md) awk -v r="$1" 'BEGIN { k = tolower(r) } $0 == r { print; found = 1; exit } tolower($0) == k && ci == "" { ci = $0 } END { if (!found && ci != "") print ci }' "$T/files" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# _mlinks_classify <vault-real> <rel-file> <raw>: sets CLS (CONVERT|UNRESOLVED|AMBIGUOUS|ANCHORED|
# NONMD|SPACED|SKIP) and NEW. Needs $T/names (lowercase basename<TAB>vault-relative path).
_mlinks_classify() {
  local vp="$1" file="$2" raw="$3" parsed t x abs rel key n
  CLS=""; NEW=""
  parsed="$(lore_link_parse "$raw")"
  if [ -z "$parsed" ]; then
    case "$raw" in '[[#'*|'[[^'*) CLS=ANCHORED ;; *) CLS=NONMD ;; esac
    return 0
  fi
  t="${parsed%%$'\t'*}"; x="${parsed#*$'\t'}"; x="${x%$'\t'*}"
  t="$(printf '%s' "$t" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  case "$t" in *'#'*|*'^'*) CLS=ANCHORED; return 0 ;; esac
  case "$t" in *[[:space:]]*) CLS=SPACED; return 0 ;; esac
  case "${t##*/}" in
    *.md) ;;
    *.[A-Za-z]|*.[A-Za-z][A-Za-z0-9]|*.[A-Za-z][A-Za-z0-9][A-Za-z0-9]|*.[A-Za-z][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9]|*.[A-Za-z][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9])
      CLS=NONMD; return 0 ;;
  esac
  [ -n "$x" ] || x="$t"
  case "$x" in *'['*|*']'*) CLS=UNRESOLVED; return 0 ;; esac
  case "$t" in
    /*) abs="$(lore_link_resolve "$vp" "$vp/$file" "$t")" ;;
    *)  abs="$(lore_link_resolve "$vp" "$vp/$file" "$t")" \
          || abs="$(lore_link_resolve "$vp" "$vp/$file" "/$t")" ;;
  esac
  if [ -n "$abs" ]; then
    # [ -f ] also matches the wrong case on a case-insensitive filesystem: take the real name from the listing.
    rel="$(_mlinks_canon_case "${abs#"$vp"/}")"
    [ -n "$rel" ] || abs=""
    case "$abs" in "") ;; *) abs="$vp/$rel" ;; esac
  fi
  if [ -z "$abs" ]; then
    case "$t" in
      */*) CLS=UNRESOLVED; return 0 ;;
    esac
    key="$(printf '%s' "${t%.md}" | tr '[:upper:]' '[:lower:]')"
    n="$(awk -F'\t' -v k="$key" '$1 == k { c++ } END { print c + 0 }' "$T/names")"
    if [ "$n" -gt 1 ]; then CLS=AMBIGUOUS; return 0; fi
    if [ "$n" -lt 1 ]; then CLS=UNRESOLVED; return 0; fi
    rel="$(awk -F'\t' -v k="$key" '$1 == k { print $2; exit }' "$T/names")"
  else
    rel="${abs#"$vp"/}"
  fi
  case "$rel" in *.md) ;; *) CLS=NONMD; return 0 ;; esac
  case "$rel" in *[[:space:]]*|*'('*|*')'*|*'<'*|*'>'*) CLS=SPACED; return 0 ;; esac
  CLS=CONVERT; NEW="[$x](/$rel)"
}

# _mlinks_open_work <vault>: prints one blocker per line (worktrees, then PRs); returns 20 when gh fails.
_mlinks_open_work() {
  local v="$1" cur wt br heads rc
  cur="$(cd "$(git -C "$v" rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null && pwd -P)"
  git -C "$v" worktree list --porcelain 2>/dev/null | while IFS= read -r l; do
    case "$l" in
      "worktree "*) wt="${l#worktree }" ;;
      "branch refs/heads/lore/"*)
        br="${l#branch refs/heads/}"
        [ "$(cd "$wt" 2>/dev/null && pwd -P)" = "$cur" ] || printf 'worktree %s (%s)\n' "$wt" "$br" ;;
    esac
  done
  if lore_vault_pr_mode_any "$v"; then
    command -v gh >/dev/null 2>&1 || return 20
    heads="$(cd "$v" && gh pr list --state open --json headRefName --jq '.[].headRefName')" || return 20
    printf '%s\n' "$heads" | grep '^lore/' | sed 's/^/pull request /' || true
  fi
  return 0
}

cmd_migrate_links() {
  local vault="" apply=0 vp blockers rc f lineno state raw n l key
  local c_conv=0 c_unres=0 c_amb=0 c_emb=0 c_code=0 c_anch=0 c_non=0 c_sp=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --apply) apply=1; shift ;;
      --vault) [ $# -ge 2 ] || lore_fail 2 "$LORE_MIGRATE_LINKS_USAGE"; vault="$2"; shift 2 ;;
      *) lore_fail 2 "$LORE_MIGRATE_LINKS_USAGE" ;;
    esac
  done
  [ -n "$vault" ] || vault="${SECOND_BRAIN_PATH:-$HOME/second-brain}"
  [ -d "$vault" ] || lore_fail 10 "no vault: $vault"
  [ -n "$(lore_git_common_dir "$vault")" ] || lore_fail 10 "$vault is not a git repository"
  vp="$(cd "$vault" && pwd -P)" || lore_fail 20 "cannot read $vault"

  if [ "$apply" = 1 ]; then
    blockers="$(_mlinks_open_work "$vp")"; rc=$?
    [ "$rc" = 0 ] || lore_fail 20 "gh pr list failed; cannot tell whether vault PRs are open (nothing written)"
    if [ -n "$blockers" ]; then
      printf '%s\n' "$blockers" | while IFS= read -r l; do lore_emit BLOCKER "$l"; done
      lore_fail 10 "open Lore work, merge or close it first: $(printf '%s' "$blockers" | tr '\n' ';')"
    fi
  fi

  T="$(mktemp -d "${TMPDIR:-/tmp}/lore-migrate-links.XXXXXX")" || lore_fail 20 "cannot create a temp dir"
  # shellcheck disable=SC2064
  trap "rm -rf '$T'" EXIT
  ( cd "$vp" && find . -mindepth 1 -type d -name '.*' -prune -o -type f -name '*.md' -print ) \
    | sed 's|^\./||' | LC_ALL=C sort > "$T/files" || lore_fail 20 "cannot list $vault"
  while IFS= read -r f; do
    key="$(printf '%s' "$(basename "$f" .md)" | tr '[:upper:]' '[:lower:]')"
    printf '%s\t%s\n' "$key" "$f"
  done < "$T/files" > "$T/names"

  local fl=()
  while IFS= read -r f; do fl[${#fl[@]}]="$f"; done < "$T/files"
  : > "$T/scan"; : > "$T/report"; : > "$T/changed"
  [ "${#fl[@]}" -gt 0 ] && { ( cd "$vp" && _mlinks_scan_awk "${fl[@]}" ) > "$T/scan" || lore_fail 20 "cannot scan $vault"; }

  local cur="" tab=$'\t'
  while IFS="$tab" read -r f lineno state raw; do
    if [ "$f" != "$cur" ]; then
      [ -s "$T/map" ] && [ -n "$cur" ] && printf '%s\n' "$cur" >> "$T/changed" && mv "$T/map" "$T/map.$(wc -l < "$T/changed" | tr -d ' ')"
      : > "$T/map"; cur="$f"
    fi
    case "$state" in
      code)  c_code=$((c_code + 1)); continue ;;
      embed) c_emb=$((c_emb + 1)); printf 'EMBEDS %s:%s %s\n' "$f" "$lineno" "$raw" >> "$T/report"; continue ;;
    esac
    _mlinks_classify "$vp" "$f" "$raw"
    case "$CLS" in
      CONVERT) c_conv=$((c_conv + 1)); printf '%s\t%s\n' "$raw" "$NEW" >> "$T/map"; continue ;;
      UNRESOLVED) c_unres=$((c_unres + 1)) ;;
      AMBIGUOUS) c_amb=$((c_amb + 1)) ;;
      ANCHORED) c_anch=$((c_anch + 1)) ;;
      NONMD) c_non=$((c_non + 1)) ;;
      SPACED) c_sp=$((c_sp + 1)) ;;
    esac
    printf '%s %s:%s %s\n' "$CLS" "$f" "$lineno" "$raw" >> "$T/report"
  done < "$T/scan"
  [ -s "$T/map" ] && [ -n "$cur" ] && printf '%s\n' "$cur" >> "$T/changed" && mv "$T/map" "$T/map.$(wc -l < "$T/changed" | tr -d ' ')"

  local outcome=dry-run changed=no hasnl
  if [ "$apply" = 1 ]; then
    outcome=unchanged
    if [ -s "$T/changed" ]; then
      n=0
      while IFS= read -r f; do
        n=$((n + 1))
        if [ -n "$(tail -c1 "$vp/$f" 2>/dev/null)" ]; then hasnl=0; else hasnl=1; fi
        _mlinks_rewrite_awk "$hasnl" "$T/map.$n" "$vp/$f" > "$T/out" || lore_fail 20 "cannot rewrite $f (nothing written)"
        cp "$T/out" "$T/out.$n" || lore_fail 20 "cannot stage $f (nothing written)"
      done < "$T/changed"
      n=0
      while IFS= read -r f; do
        n=$((n + 1))
        cat "$T/out.$n" > "$vp/$f" || lore_fail 20 "cannot write $f"
      done < "$T/changed"
      # One vault commit for every file, through the single committer.
      local cp=()
      while IFS= read -r f; do cp[${#cp[@]}]="$f"; done < "$T/changed"
      ( cd "$vp" && bash "$HOOK_DIR/lore" commit --vault "$vp" --vault-level --message "[lore] migrate links" \
          --paths "${cp[@]}" ) >/dev/null \
        || lore_fail 20 "commit failed (files rewritten, uncommitted)"
      outcome=applied; changed=yes
    fi
  fi
  lore_emit OUTCOME "$outcome"; lore_emit CHANGED "$changed"
  lore_emit CONVERTED "$c_conv"; lore_emit UNRESOLVED "$c_unres"; lore_emit AMBIGUOUS "$c_amb"
  lore_emit EMBEDS "$c_emb"; lore_emit SKIPPED_CODE "$c_code"; lore_emit ANCHORED "$c_anch"
  lore_emit NONMD "$c_non"; lore_emit SPACED "$c_sp"
  while IFS= read -r l; do lore_emit REPORT "$l"; done < "$T/report"
}
