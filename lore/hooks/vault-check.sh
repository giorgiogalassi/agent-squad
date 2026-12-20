#!/usr/bin/env bash
# vault-check.sh -- one implementation of the vault health checks (#333),
# called by the SessionStart orientation (lore-orient.sh, via `render`) and by
# `lore check [--fix] [--all]`. Contract: SCRIPT_CONTRACT.md (stdout is
# KEY=value lines only, one per finding; exit 0 on success even with
# findings, 2 usage). Exception: like decisions-lint.sh, check emits finding
# keys only, no OUTCOME=/CHANGED=; an empty stdout means clean.
#
# Usage:
#   vault-check.sh check [--fix] [--all] [--descriptions] [--links] [--vault-wide] [--vault <dir>]
#                        [--project <name>] [--context repo] [--repo <dir>]
#   vault-check.sh render                  (KEY=value on stdin -> text block)
#
# Without --vault/--project the current project is resolved with
# path-resolve.sh. Read-only unless --fix. --fix applies only mechanical
# repairs and never touches decision text: INDEX row date, INDEX row added,
# orphaned session starts closed as "closed without teardown", and inverse
# markers through `decisions-lint.sh fix`. Each repair is a function
# (index_set_row, close_orphans) so the INDEX writer (#328) and the session
# closer (#329) can source this file and call the same code.
# --all checks every project plus the vault-wide pass; --vault-wide runs only
# the vault-wide pass (the orientation does this when the vault is small).
#
# Finding keys (project scope, preceded by VAULT_SCOPE=<project>):
#   DECISIONS_*                 passed through from decisions-lint.sh check
#   STATUS_FILE=missing
#   STATUS_STALE=<date>         last update older than 7 days
#   STATUS_CHECKPOINT_NEWER=<checkpoint> > <updated>
#   STATUS_OVER_BUDGET=<words>  over 300 words
#   INDEX_FILE=missing
#   INDEX_NO_ROW=<project>
#   INDEX_ROW_BEHIND=<row date> < <status date>
#   SESSION_UNCLOSED=<n> oldest <date> <tag>
#   JOURNAL_POINTER_MISSING=<project>   context: repo only (#330)
# Vault scope (preceded by VAULT_SCOPE=vault):
#   VAULT_STRAY_ROOT=<file>
#   VAULT_PROJECT_NO_INDEX=<project>
#   FRONTMATTER_INVALID=<file>:<line> <reason>   (#655) frontmatter that cannot be a YAML mapping.
#                                      Reasons: no-colon, duplicate-key <key> (line of the 2nd
#                                      occurrence), tab-indent, unclosed-quote (line where the quote
#                                      opens), colon-space-in-plain-value (plain scalars and plain
#                                      flow-list items, never the pairs inside a flow map),
#                                      unclosed-block (no closing ---; line 1). Awk subset checker
#                                      over every *.md outside dot-prefixed directories; a file
#                                      without frontmatter gives no finding.
#   FRONTMATTER_UNCHECKED=<file>:<line> <construct>   a construct outside the subset, a warning:
#                                      block-scalar (| >), anchor (&), alias (*), tag (!),
#                                      nested-map (indented key: value under a key with no value)
#   OKF_TYPE_MISSING=<file>            Lore-owned file (lore_okf_type paths) with frontmatter, no type
#   OKF_KEY_UNPREFIXED=<file> <key>    Lore-owned file key that is neither an OKF key nor x-*
#   OKF_MIGRATE=lore migrate okf       once, when any OKF_TYPE_MISSING is present (#656)
#   WIKILINK_LEFTOVER=<file>:<line>    (#685) a [[wikilink]] outside fenced and inline code, one
#                                      per link (a warning, exit code unchanged). One lore_link_scan
#                                      pass over every *.md outside dot-prefixed directories
#                                      (.obsidian, .git, .claude/worktrees); report only.
#   NOTE_DESCRIPTION_MISSING=<n> <first file>   (#822) only with --all or --descriptions (the
#                                      orientation runs neither, so it stays quiet); a warning: <n> hot notes of projects/,
#                                      preferences/, knowledge/ or index.md have no OKF `description`
#                                      (lore_note_needs_description); never fails; lore notes --propose
#   BROKEN_LINK=<file>:<line> <target>  (#821) only with --all or --links: a CommonMark link to a .md note
#                                      that does not resolve in the vault, outside fenced and inline code
#                                      (lore_link_table, the table the lore view index reads); a warning,
#                                      never fails the exit code
#   INDEX_DUPLICATE=<legacy name>      both index.md and a legacy upper-case index exist; index.md wins
#   LOCAL_LEAK=<file> <public>         tracked file under projects/, squad-stats/ or index.md
#                                      holding the real name of a local-only project (#401)
#   VAULT_CONFIG_INVALID=<file>        lore-config(.local).json that fails to parse;
#                                      UNMAPPED is not reported while one is invalid
#   VAULT_PROJECT_UNMAPPED=<project>   folder in projects/ named by no entry in
#                                      lore-config.json or lore-config.local.json
# Fix results: INDEX_ROW_HEALED=<project> (a wikilink row and a CommonMark row for one
#   project merged into one CommonMark row, #682), FIXED_INDEX_ROW_DATE, FIXED_INDEX_ROW_ADDED,
#   FIXED_SESSION_CLOSED=<n> <tag>, DECISIONS_APPLIED_INVERSE.
set -u
# shellcheck source=lore-common.sh
VC_HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
. "$VC_HOOK_DIR/lore-common.sh"
# shellcheck source=lore-links.sh
. "$VC_HOOK_DIR/lore-links.sh"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
KNOWN_ROOT_FILES=" CLAUDE.md index.md $LORE_LEGACY_INDEX lore-config.json lore-config.local.json "
STATUS_WORDS_MAX=300

die() { echo "$1" >&2; exit "${2:-2}"; }

now_ts() { echo "${VAULT_CHECK_NOW:-$(date '+%Y-%m-%d %H:%M')}"; }
week_ago() {
  if [ -n "${VAULT_CHECK_NOW:-}" ]; then
    date -j -v-7d -f '%Y-%m-%d %H:%M' "$VAULT_CHECK_NOW" '+%Y-%m-%d %H:%M' 2>/dev/null \
      || date -d "${VAULT_CHECK_NOW} 7 days ago" '+%Y-%m-%d %H:%M' 2>/dev/null
  else
    date -v-7d '+%Y-%m-%d %H:%M' 2>/dev/null || date -d '7 days ago' '+%Y-%m-%d %H:%M' 2>/dev/null
  fi
}

# ---- INDEX link forms (#682) ------------------------------------------------
# INDEX rows and the Status: line may be wikilinks (an older client) or CommonMark
# links; vault-check reads both through lore_link_parse and writes only CommonMark.

# index_link_project <target>: the project a status link names, "" when it is no
# status link. [[projects/p/status]], [p](/projects/p/status.md) and fragments all match.
index_link_project() {
  local t="${1%%#*}" n
  t="${t#/}"; t="${t%.md}"
  case "$t" in projects/*/status) n="${t#projects/}"; n="${n%/status}" ;; *) return 0 ;; esac
  case "$n" in */*|'') return 0 ;; esac
  printf '%s\n' "$n"
}

# index_rows <index.md> <project>: one "line US form US status US date" per row of the
# Projects table whose link names <project> (US = \037).
index_rows() {
  local idx="$1" name="$2" n st d line tgt txt form
  [ -f "$idx" ] || return 0
  while IFS=$'\037' read -r n st d line; do
    [ -n "$n" ] || continue
    while IFS=$'\t' read -r tgt txt form; do
      if [ "$(index_link_project "$tgt")" = "$name" ]; then
        printf '%s\037%s\037%s\037%s\n' "$n" "$form" "$st" "$d"
        break
      fi
    done <<EOF
$(lore_link_parse "$line")
EOF
  done <<EOF
$(awk -v name="$name" '
    /^## / { insec = ($0 == "## Projects") }
    insec && substr($0, 1, 1) == "|" && index($0, name) > 0 {
      c = split($0, f, "|"); st = f[c - 2]; d = f[c - 1]
      gsub(/^ +| +$/, "", st); gsub(/^ +| +$/, "", d)
      printf "%d\037%s\037%s\037%s\n", NR, st, d, $0 }' "$idx")
EOF
}

# index_pick <rows from index_rows>: "first US status US date US drops US count":
# the position of the first row, the status and date of the winning row (newer
# date, CommonMark on a tie, else the earlier row) and the other line numbers,
# comma-separated. Prints nothing for no rows. Three or more rows follow the same rule.
index_pick() {
  local rows="$1" n form st d first="" wst="" wd="" wform="" drops="" cnt=0
  [ -n "$rows" ] || return 0
  while IFS=$'\037' read -r n form st d; do
    [ -n "$n" ] || continue
    cnt=$((cnt + 1))
    if [ -z "$first" ]; then first="$n"; wst="$st"; wd="$d"; wform="$form"; continue; fi
    drops="${drops:+$drops,}$n"
    if [[ "$d" > "$wd" ]] || { [ "$d" = "$wd" ] && [ "$form" = md ] && [ "$wform" != md ]; }; then
      wst="$st"; wd="$d"; wform="$form"
    fi
  done <<EOF
$rows
EOF
  printf '%s\037%s\037%s\037%s\037%s\n' "$first" "$wst" "$wd" "$drops" "$cnt"
}

# index_status_projects <index.md>: every project any link in the file names as status.
index_status_projects() {
  local tgt txt form
  [ -f "$1" ] || return 0
  while IFS=$'\t' read -r tgt txt form; do
    [ -n "$tgt" ] && index_link_project "$tgt"
  done <<EOF
$(lore_link_parse "$(cat "$1")")
EOF
  return 0
}

# ---- reusable repairs (also the entry points for #328 and #329) -----------

# index_set_row <index.md> <project> <status> <date> [set-status]
# With set-status=1 (SessionEnd, #328) an existing row also takes <status> when
# its current status is empty, active or paused (a hand-set blocked or done
# stays), and an up-to-date date no longer short-circuits a status change.
# Prints CHANGED/ADDED/NONE-style result on stdout: "date", "added" or "".
# Updates the date of the project's row when behind, or appends a row at the
# end of the Projects table when there is none. Never touches other rows.
index_set_row() {
  local idx="$1" name="$2" st="$3" date="$4" setst="${5:-0}" tmp res pick
  local prow="" pst="" pd="" pdrops="" pcnt=0
  [ -f "$idx" ] || return 0
  lore_local_only "$(dirname "$idx")" "$name" && return 0
  pick="$(index_pick "$(index_rows "$idx" "$name")")"
  [ -z "$pick" ] || IFS=$'\037' read -r prow pst pd pdrops pcnt <<EOF
$pick
EOF
  tmp="$idx.vc.$$"
  res="$(IDX_NAME="$name" IDX_ST="$st" IDX_DATE="$date" IDX_SET="$setst" IDX_ROW="$prow" IDX_OST="$pst" \
    IDX_OLD="$pd" IDX_DROPS="$pdrops" IDX_HEAL="$([ "${pcnt:-0}" -gt 1 ] && echo 1 || echo 0)" awk -v out="$tmp" '
    BEGIN { name = ENVIRON["IDX_NAME"]; st = ENVIRON["IDX_ST"]; date = ENVIRON["IDX_DATE"]; setst = ENVIRON["IDX_SET"]
            row = ENVIRON["IDX_ROW"] + 0; old = ENVIRON["IDX_OLD"]; ost = ENVIRON["IDX_OST"]; heal = ENVIRON["IDX_HEAL"] + 0
            nd = split(ENVIRON["IDX_DROPS"], dl, ","); for (i = 1; i <= nd; i++) drop[dl[i] + 0] = 1
            link = "[" name "](/projects/" name "/status.md)"; res = "" }
    { lines[++n] = $0
      if ($0 ~ /^## /) insec = ($0 == "## Projects")
      if (insec && substr($0, 1, 1) == "|") last = n }
    END {
      if (row) {
        chgd = (old < date); chgs = (setst == 1 && ost != st && (ost == "" || ost == "active" || ost == "paused"))
        if (!chgd && !chgs && !heal) exit
        nd2 = chgd ? date : old; ns = chgs ? st : ost
        lines[row] = "| " link " | " ns " | " nd2 " |"
        res = (heal ? "healed " : "") (chgd ? "date" : (chgs ? "status" : ""))
        sub(/ $/, "", res)
      } else if (last) {
        new = "| " link " | " st " | " date " |"
        for (i = n; i > last; i--) lines[i + 1] = lines[i]
        lines[last + 1] = new; n++; res = "added"
      } else exit
      for (i = 1; i <= n; i++) if (!(i in drop)) print lines[i] > out
      print res
    }' "$idx")" || res=""
  if [ -n "$res" ] && [ -s "$tmp" ]; then mv "$tmp" "$idx"; else rm -f "$tmp"; res=""; fi
  echo "$res"
}

# index_set_local_row <index.md> <project> <date> [<vault>]: the INDEX row of a local-only
# project (#401): its public name (lore_public_name), status "local", the date, no
# wikilink (the folder is not in the remote, and the real name must not be either).
# Same table and same awk shape as index_set_row; prints "date", "added" or "".
# A project that is not local-only is left to index_set_row; one with no public name
# gets no row.
index_set_local_row() {
  local idx="$1" name="$2" date="$3" vault="${4:-}" pub tmp res
  [ -f "$idx" ] || return 0
  [ -n "$vault" ] || vault="$(dirname "$idx")"
  lore_local_only "$vault" "$name" || return 0
  pub="$(lore_public_name "$vault" "$name")"
  # No public name set: no row (several unnamed projects would share "local").
  [ "$pub" != local ] || return 0
  tmp="$idx.vl.$$"
  res="$(IDX_NAME="$pub" IDX_DATE="$date" awk -v out="$tmp" '
    BEGIN { name = ENVIRON["IDX_NAME"]; date = ENVIRON["IDX_DATE"]; res = "" }
    { lines[++n] = $0
      if ($0 ~ /^## /) insec = ($0 == "## Projects")
      if (insec && substr($0, 1, 1) == "|") last = n
      if (insec && substr($0, 1, 1) == "|") {
        c = split($0, f, "|"); cell = f[2]; gsub(/^ +| +$/, "", cell)
        if (cell == name) { row = n; old = f[c - 1]; gsub(/^ +| +$/, "", old); ost = f[c - 2]; gsub(/^ +| +$/, "", ost) } } }
    END {
      if (row) {
        if (old >= date && ost == "local") exit
        c = split(lines[row], f, "|")
        f[c - 1] = " " date " "; f[c - 2] = " local "
        s = ""; for (i = 2; i < c; i++) s = s "|" f[i]
        lines[row] = s "|"; res = "date"
      } else if (last) {
        for (i = n; i > last; i--) lines[i + 1] = lines[i]
        lines[last + 1] = "| " name " | local | " date " |"; n++; res = "added"
      } else exit
      for (i = 1; i <= n; i++) print lines[i] > out
      print res
    }' "$idx")" || res=""
  if [ -n "$res" ] && [ -s "$tmp" ]; then mv "$tmp" "$idx"; else rm -f "$tmp"; res=""; fi
  echo "$res"
}

# index_set_active <index.md> <project> [<date>]: points the "## Active project"
# section at <project> (Name, Status wikilink, and Last worked when the line
# exists). Replaces those lines only; prints "set" when the file changed.
index_set_active() {
  local idx="$1" name="$2" date="${3:-}" tmp
  [ -f "$idx" ] || return 0
  lore_local_only "$(dirname "$idx")" "$name" && return 0
  grep -q '^## Active project' "$idx" || return 0
  tmp="$idx.va.$$"
  IDX_NAME="$name" IDX_DATE="$date" awk '
    BEGIN { name = ENVIRON["IDX_NAME"]; date = ENVIRON["IDX_DATE"] }
    /^## / { insec = ($0 == "## Active project") }
    insec && /^Name:/ { print "Name: " name; next }
    insec && /^Status:/ { print "Status: [" name "](/projects/" name "/status.md)"; next }
    insec && date != "" && /^Last worked:/ { print "Last worked: " date; next }
    { print }' "$idx" > "$tmp" || { rm -f "$tmp"; return 0; }
  if cmp -s "$tmp" "$idx"; then rm -f "$tmp"; else mv "$tmp" "$idx" && echo set; fi
}

# index_heal_status <index.md>: rewrites a wikilink "Status:" line of the Active project
# section to CommonMark (same project). Prints "healed" when the file changed.
index_heal_status() {
  local idx="$1" tmp
  [ -f "$idx" ] || return 0
  tmp="$idx.vh.$$"
  awk '
    /^## / { insec = ($0 == "## Active project") }
    insec && /^Status: \[\[projects\/[^\/\]|]+\/status\]\][ ]*$/ {
      n = $0; sub(/^Status: \[\[projects\//, "", n); sub(/\/status\]\].*$/, "", n)
      print "Status: [" n "](/projects/" n "/status.md)"; next }
    { print }' "$idx" > "$tmp" || { rm -f "$tmp"; return 0; }
  if cmp -s "$tmp" "$idx"; then rm -f "$tmp"; else mv "$tmp" "$idx" && echo healed; fi
}

# session_orphans <session.log> [<before-date>]: "ts<TAB>tag" per start with no
# end. A closure line ("... end — closed without teardown (start <ts>)") closes
# exactly the start it names; a plain end closes the most recent open start of
# its tag. A closure whose named start is absent closes nothing, so it can
# never swallow a live session's start. With <before-date> only starts dated
# before it are listed, so a session running today is never reported or closed.
session_orphans() {
  [ -f "$1" ] || return 0
  awk -v before="${2:-9999-99-99}" '
    match($0, /^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\] \[[^]]+\] (start|end)/) {
      ts = substr($0, 2, 16); rest = substr($0, 21)
      tag = rest; sub(/\].*/, "", tag)
      if (rest ~ /\] start/) {
        c[tag]++; st[tag, c[tag]] = ts
        if (!(tag in seen)) { seen[tag] = 1; tags[++nt] = tag }
      } else {
        ref = ""
        if (match($0, /\(start [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\)$/)) ref = substr($0, RSTART + 7, 16)
        if (ref != "") {
          for (j = 1; j <= c[tag]; j++) if (!cl[tag, j] && st[tag, j] == ref) { cl[tag, j] = 1; break }
        } else {
          for (j = c[tag]; j >= 1; j--) if (!cl[tag, j]) { cl[tag, j] = 1; break }
        }
      }
    }
    END { for (i = 1; i <= nt; i++) for (j = 1; j <= c[tags[i]]; j++)
            if (!cl[tags[i], j] && substr(st[tags[i], j], 1, 10) < before) print st[tags[i], j] "\t" tags[i] }' "$1" \
    | sort
}

# close_orphans <session.log> <before-date>: appends one end line per orphan
# and prints the number closed. Append-only: the log is never rewritten.
close_orphans() {
  local log="$1" before="$2" ts tag n=0 now
  now="$(now_ts)"
  while IFS=$'\t' read -r ts tag; do
    [ -n "$ts" ] || continue
    printf '[%s] [%s] end — closed without teardown (start %s)\n' "$now" "$tag" "$ts" >> "$log" || return 0
    n=$((n + 1))
  done < <(session_orphans "$log" "$before")
  echo "$n"
}

# close_session_starts <session.log> <since "YYYY-MM-DD HH:MM"> <branch>:
# SessionEnd (#329). Closes the open starts that belong to the session that
# just ended and prints how many. Start lines carry no session id (skills write
# them), so ownership is: the start is dated at or after <since> (the first
# transcript timestamp of the ending session, in local time) AND its
# "branch: <b>" field equals <branch>. A start of another live session is left
# alone unless it was written after this session began on the very same
# branch; a start with no branch field is never closed here (--fix closes it
# once it is past-day). Starts already closed by a skill are not open, so no
# duplicate end is written. Same "(start <ts>)" closure format as close_orphans.
close_session_starts() {
  local log="$1" since="$2" branch="$3" ts tag n=0 now b
  [ -f "$log" ] && [ -n "$since" ] && [ -n "$branch" ] || { echo 0; return 0; }
  now="$(now_ts)"
  while IFS=$'\t' read -r ts tag; do
    [ -n "$ts" ] || continue
    [[ "$ts" < "$since" ]] && continue
    b="$(grep -F -m 1 "[$ts] [$tag] start" "$log" | sed -n 's/.*branch: \([^,)[:space:]]*\).*/\1/p')"
    [ "$b" = "$branch" ] || continue
    printf '[%s] [%s] end — closed at session end (start %s)\n' "$now" "$tag" "$ts" >> "$log" || { echo "$n"; return 0; }
    n=$((n + 1))
  done < <(session_orphans "$log")
  echo "$n"
}

# ---- checks ---------------------------------------------------------------

emit() { printf '%s=%s\n' "$1" "$2"; }

# vc_vault_file <vault> <name> <relpath>: where a vault-level file (index.md,
# lore-config*.json) is read (#460). The checkout may be behind origin in a PR-mode
# vault, so the read owners come first: the vault-level session worktree, then the
# project's, then the checkout. Prints the first that has the file; the checkout path
# (maybe absent) when none does.
vc_vault_file() {
  local v="$1" n="$2" rel="$3" r f
  for r in "$(lore_vault_rroot "$v" "$SQUAD_VAULT_LEVEL")" "$(lore_vault_rroot "$v" "$n")" "$v"; do
    if [ "$rel" = index.md ]; then
      f="$(lore_index_path "$r")"; [ -f "$f" ] && { printf '%s' "$f"; return 0; }
    else
      [ -f "$r/$rel" ] && { printf '%s' "$r/$rel"; return 0; }
    fi
  done
  if [ "$rel" = index.md ]; then lore_index_path "$v" | tr -d '\n'; else printf '%s' "$v/$rel"; fi
}

# fm_dedupe_generated <file>: drop every `generated` entry but the last from the leading
# frontmatter block (#824). Succeeds only when it rewrote the file.
fm_dedupe_generated() {
  local f="$1" t cl rc
  cl="$(lore_fm_close "$f")"
  [ "$cl" != none ] && [ "$cl" != bad ] || return 1
  [ "$(awk -v n="$cl" 'NR>1 && NR<n && /^generated[[:space:]]*:/ { c++ } END { print c+0 }' "$f")" -gt 1 ] || return 1
  # Temp file beside the original, so the final mv is an atomic same-filesystem rename;
  # cp -p seeds it with the original's mode, which the awk redirect below keeps.
  t="$(mktemp "$(dirname "$f")/.lore-dedupe.XXXXXX")" || return 1
  cp -p "$f" "$t" || { rm -f "$t"; return 1; }
  # The last `generated` entry survives: its key line plus the continuation lines after it.
  awk -v n="$cl" '
    { lines[NR] = $0 }
    END {
      for (i = 2; i < n; i++) if (lines[i] ~ /^generated[[:space:]]*:/) last = i
      skip = 0
      for (i = 1; i <= NR; i++) {
        if (i > 1 && i < n) {
          if (lines[i] ~ /^[A-Za-z0-9_.-]+[[:space:]]*:/) skip = (lines[i] ~ /^generated[[:space:]]*:/ && i != last)
          if (skip) continue
        }
        print lines[i]
      }
    }' "$f" > "$t" && mv -f "$t" "$f"
  rc=$?
  rm -f "$t"
  return $rc
}

# check_project <vault> <name> <context> <fix:0|1>
check_project() {
  local vault="$1" name="$2" ctx="$3" fix="$4"
  # Project files are read where a PR-mode vault holds them (#453): the session worktree.
  local rr; rr="$(lore_vault_rroot "$vault" "$name")"
  local proj="$rr/projects/$name" idx="$(vc_vault_file "$vault" "$name" index.md)"
  local status="$proj/status.md" log="$proj/$STATE_NAME/session.log" today out="" r line
  today="$(now_ts)"; today="${today%% *}"
  local fixed="" findings=""

  # status.md: one awk pass -> updated, latest checkpoint, word count, tags
  local updated="" cp="" words=0 paused=0
  if [ -f "$status" ]; then
    line="$(awk '
      /^tags:.*paused/ { p = 1 }
      /^## / { insec = ($0 == "## Last checkpoint") }
      insec && match($0, /^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\]/) { c = substr($0, 2, 16); if (c > cp) cp = c }
      { w += NF }
      END { printf "%s|%d|%d\n", cp, w, p }' "$status")"
    updated="$(lore_generated_local "$status")"
    cp="${line%%|*}"; line="${line#*|}"
    words="${line%%|*}"; paused="${line#*|}"
  fi

  # --fix first, so the findings below describe what is left.
  if [ "$fix" = 1 ]; then
    # The INDEX is a vault-level file (#806): fix it where the vault-level scope writes
    # (its session worktree in a PR-mode vault, else the checkout), never in another
    # project's worktree, and read it from there too so the findings describe what is left.
    idx="$(lore_index_path "$(lore_vault_rroot "$vault" "$SQUAD_VAULT_LEVEL")")"
    if [ -f "$status" ] && [ -n "$updated" ]; then
      if lore_local_only "$vault" "$name"; then
        r="$(index_set_local_row "$idx" "$name" "${updated%% *}" "$vault")"
      else
        r="$(index_set_row "$idx" "$name" "$([ "$paused" = 1 ] && echo paused || echo active)" "${updated%% *}")"
      fi
      # A write that touched the INDEX also moves a wikilink Status: line to CommonMark.
      [ -n "$r" ] && [ -n "$(index_heal_status "$idx")" ] && FIXED_FILES="${FIXED_FILES}$SQUAD_VAULT_LEVEL$TAB${idx##*/}${NL}"
      case "$r" in
        healed*) fixed="${fixed}INDEX_ROW_HEALED=$name${NL}"; FIXED_FILES="${FIXED_FILES}$SQUAD_VAULT_LEVEL$TAB${idx##*/}${NL}"; r="${r#healed}"; r="${r# }" ;;
      esac
      case "$r" in
        date) fixed="${fixed}FIXED_INDEX_ROW_DATE=$name${NL}"; FIXED_FILES="${FIXED_FILES}$SQUAD_VAULT_LEVEL$TAB${idx##*/}${NL}" ;;
        added) fixed="${fixed}FIXED_INDEX_ROW_ADDED=$name${NL}"; FIXED_FILES="${FIXED_FILES}$SQUAD_VAULT_LEVEL$TAB${idx##*/}${NL}" ;;
      esac
    fi
    if [ -f "$log" ]; then
      r="$(close_orphans "$log" "$today")"
      if [ "${r:-0}" -gt 0 ]; then
        fixed="${fixed}FIXED_SESSION_CLOSED=$r $name${NL}"
        FIXED_FILES="${FIXED_FILES}$name${TAB}projects/$name/$STATE_NAME/session.log${NL}"
      fi
    fi
    # A repeated `generated` key makes the frontmatter invalid YAML (#824): keep the last one.
    local gf
    for gf in decisions status golden; do
      if [ -f "$proj/$gf.md" ] && fm_dedupe_generated "$proj/$gf.md"; then
        fixed="${fixed}FIXED_FRONTMATTER_GENERATED=$name $gf.md${NL}"
        FIXED_FILES="${FIXED_FILES}$name${TAB}projects/$name/$gf.md${NL}"
      fi
    done
    if [ -s "$proj/decisions.md" ]; then
      local dsum; dsum="$(cksum < "$proj/decisions.md")"
      r="$(bash "$HERE/decisions-lint.sh" fix "$proj/decisions.md" 2>/dev/null | grep '^DECISIONS_APPLIED_INVERSE=')"
      [ -n "$r" ] && fixed="${fixed}${r}${NL}"
      [ "$(cksum < "$proj/decisions.md")" != "$dsum" ] && FIXED_FILES="${FIXED_FILES}$name${TAB}projects/$name/decisions.md${NL}"
    fi
  fi

  # decisions.md (shared implementation)
  if [ -f "$proj/decisions.md" ]; then
    findings="${findings}$(bash "$HERE/decisions-lint.sh" check "$proj/decisions.md" 2>/dev/null | sed '/^DECISIONS_APPLIED_INVERSE=/d')"
  else
    findings="${findings}DECISIONS_FILE=missing"
  fi
  [ -n "$findings" ] && findings="${findings}${NL}"

  # status.md
  if [ ! -f "$status" ]; then
    findings="${findings}STATUS_FILE=missing${NL}"
  else
    local wk; wk="$(week_ago)"
    if [ -n "$updated" ] && [ -n "$wk" ] && [[ "$updated" < "$wk" ]]; then findings="${findings}STATUS_STALE=${updated%% *}${NL}"; fi
    if [ -n "$updated" ] && [ -n "$cp" ] && [[ "$cp" > "$updated" ]]; then findings="${findings}STATUS_CHECKPOINT_NEWER=$cp > $updated${NL}"; fi
    [ "$words" -gt "$STATUS_WORDS_MAX" ] && findings="${findings}STATUS_OVER_BUDGET=$words${NL}"
  fi

  # index.md
  if [ ! -f "$idx" ]; then
    findings="${findings}INDEX_FILE=missing${NL}"
  else
    local pk found=1 rdate=""
    pk="$(index_pick "$(index_rows "$idx" "$name")")"
    if [ -z "$pk" ]; then found=0; else pk="${pk#*$'\037'}"; pk="${pk#*$'\037'}"; rdate="${pk%%$'\037'*}"; fi
    if [ "$found" = 0 ]; then
      [ -f "$status" ] && ! lore_local_only "$vault" "$name" && findings="${findings}INDEX_NO_ROW=$name${NL}"
    elif [ -n "$updated" ] && [[ "$rdate" < "${updated%% *}" ]]; then
      findings="${findings}INDEX_ROW_BEHIND=$rdate < ${updated%% *}${NL}"
    fi
  fi

  # session.log
  if [ -f "$log" ]; then
    local orph first ots n
    orph="$(session_orphans "$log" "$today")"
    if [ -n "$orph" ]; then
      n="$(printf '%s\n' "$orph" | wc -l | tr -d ' ')"
      first="${orph%%$'\n'*}"; ots="${first%%$'\t'*}"
      findings="${findings}SESSION_UNCLOSED=$n oldest ${ots%% *} ${first#*$'\t'}${NL}"
    fi
  fi

  # JOURNAL pointer (#330) for projects whose knowledge lives in the repo
  if [ "$ctx" = repo ] && [ -f "$proj/decisions.md" ] && ! grep -q 'JOURNAL' "$proj/decisions.md"; then
    findings="${findings}JOURNAL_POINTER_MISSING=$name${NL}"
  fi

  out="${fixed}${findings}"
  if [ -n "$out" ]; then emit VAULT_SCOPE "$name"; printf '%s' "$out"; fi
}

# check_vault <vault>: stray root files and projects with no INDEX row.
check_vault() {
  local vault="$1" out="" f b idx="" have=0 p n
  local known="$KNOWN_ROOT_FILES$(lore_root_files)"
  local ivf; ivf="$(vc_vault_file "$vault" "" index.md)"
  lore_index_duplicate "$vault" && out="${out}INDEX_DUPLICATE=$LORE_LEGACY_INDEX${NL}"
  [ -s "$ivf" ] && { have=1; idx="$(index_status_projects "$ivf")"; }
  for f in "$vault"/*; do
    [ -f "$f" ] || continue
    b="${f##*/}"
    case "$known$b" in *" $b "*) ;; *) out="${out}VAULT_STRAY_ROOT=$b${NL}" ;; esac
  done
  if [ "$have" = 1 ]; then
    local miss=""
    for p in "$vault"/projects/*/status.md; do
      [ -f "$p" ] || continue
      n="${p%/status.md}"; n="${n##*/}"
      case "$NL$idx$NL" in *"$NL$n$NL"*) ;; *) miss="${miss}$n${NL}" ;; esac
    done
    while IFS= read -r n; do
      [ -n "$n" ] && out="${out}VAULT_PROJECT_NO_INDEX=$n${NL}"
    done <<EOF
$(printf '%s' "$miss" | lore_shared_projects "$vault")
EOF
  fi
  if command -v jq >/dev/null 2>&1; then
    local mapped="" d f m bad=""
    # Mappings are read through the read owners too (#460): the checkout may be behind.
    # Every session worktree is a candidate root: one directory listing, no git calls.
    local roots="$vault" w
    for w in "$vault"/.claude/worktrees/lore-*; do [ -d "$w" ] && roots="$roots"$'\n'"$w"; done
    for f in lore-config.json lore-config.local.json; do
      while IFS= read -r rt; do
        [ -n "$rt" ] && [ -f "$rt/$f" ] || continue
        if m="$(jq -r '.projects[]? // empty' "$rt/$f" 2>/dev/null)"; then
          mapped="${mapped}${m}${NL}"
        else
          printf '%s' "$out" | grep -qxF "VAULT_CONFIG_INVALID=$f" || out="${out}VAULT_CONFIG_INVALID=$f${NL}"
          bad=1
        fi
      done <<EOF2
$(printf '%s\n' "$roots" | sort -u)
EOF2
    done
    # An unreadable config hides its mappings: report it, not every folder.
    if [ -z "$bad" ]; then
      for d in "$vault"/projects/*/; do
        [ -d "$d" ] || continue
        n="${d%/}"; n="${n##*/}"
        printf '%s\n' "$mapped" | grep -qxF -- "$n" || out="${out}VAULT_PROJECT_UNMAPPED=$n${NL}"
      done
    fi
  fi
  local fm; fm="$(check_frontmatter "$vault")"
  [ -n "$fm" ] && out="${out}${fm}${NL}"
  case "$fm" in *OKF_TYPE_MISSING=*) out="${out}OKF_MIGRATE=lore migrate okf${NL}" ;; esac
  local wl; wl="$(check_wikilinks "$vault")"
  [ -n "$wl" ] && out="${out}${wl}${NL}"
  if [ "$VC_DESC" = 1 ]; then
    local nd; nd="$(check_descriptions "$vault")"
    [ -n "$nd" ] && out="${out}${nd}${NL}"
  fi
  if [ "$VC_LINKS" = 1 ]; then
    local bl; bl="$(check_broken_links "$vault")"
    [ -n "$bl" ] && out="${out}${bl}${NL}"
  fi
  out="${out}$(check_local_leak "$vault")"
  if [ -n "$out" ]; then emit VAULT_SCOPE vault; printf '%s' "$out"; fi
}

# check_frontmatter <vault> (#655): FRONTMATTER_* and OKF_* findings for every *.md outside
# dot-prefixed directories, one awk pass over the subset of YAML Lore writes (top-level
# key: value, flow lists/maps, block lists, quoted scalars). No YAML parser: PyYAML needs a
# per-machine install and `yq` is two incompatible tools. Lore-owned paths come from
# lore_okf_type (lore-common.sh), passed to awk as LORE_OWNED.
VC_FM_AWK='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function bad(ln, why) { print "FRONTMATTER_INVALID=" FN ":" ln " " why }
function unchecked(ln, c) { print "FRONTMATTER_UNCHECKED=" FN ":" ln " " c }
function colon_in(s) { return index(s, ": ") > 0 || substr(s, length(s)) == ":" }
function check_value(v, ln,    c, i, n, q, depth, atStart, top, item, cs, f, cmt) {
  c = substr(v, 1, 1)
  if (c != "[" && c != "{" && c != "\"" && c != "\047") {
    cmt = index(v, " #"); if (cmt > 0) v = trim(substr(v, 1, cmt - 1))
    if (colon_in(v)) bad(ln, "colon-space-in-plain-value")
    return
  }
  n = length(v); q = ""; depth = 0; atStart = 1; top = (c == "["); item = ""; cs = 0
  for (i = 1; i <= n; i++) {
    c = substr(v, i, 1)
    if (q != "") {
      if (depth == 1 && top) item = item c
      if (q == "\"" && c == "\\") { i++; if (depth == 1 && top) item = item substr(v, i, 1); continue }
      if (c == q) {
        if (q == "\047" && substr(v, i + 1, 1) == "\047") { i++; if (depth == 1 && top) item = item "\047"; continue }
        q = ""
      }
      continue
    }
    if ((c == "\"" || c == "\047") && atStart) { q = c; atStart = 0; if (depth == 1 && top) item = item c; continue }
    if (c == "[" || c == "{") { if (depth == 1 && top) item = item c; depth++; atStart = 1; continue }
    if (c == "]" || c == "}") {
      depth--
      if (depth <= 0) {
        f = trim(item); item = ""
        if (top && f != "" && f !~ /^["\047{\[]/ && colon_in(f)) cs = 1
        break
      }
      if (depth == 1 && top) item = item c
      atStart = 0; continue
    }
    if (c == "," && depth == 1 && top) {
      f = trim(item); item = ""
      if (f != "" && f !~ /^["\047{\[]/ && colon_in(f)) cs = 1
      atStart = 1; continue
    }
    if (depth == 1 && top) item = item c
    if (c == " " || c == "\t") continue
    atStart = (c == "," || c == ":") ? 1 : 0
  }
  if (q != "") bad(ln, "unclosed-quote")
  else if (cs) bad(ln, "colon-space-in-plain-value")
}
function finish(    i, line, ln, ind, t, key, v, c, j, pos, lastEmpty, inblk, nk, hasType, k, lead, item) {
  if (!fm) return
  if (!closed) { bad(1, "unclosed-block"); return }
  split("", seen); nk = 0; lastEmpty = 0; inblk = 0
  for (i = 1; i <= n; i++) {
    line = L[i]; ln = LN[i]
    if (line ~ /^[ \t]*(#.*)?$/) continue
    match(line, /^[ \t]*/); ind = RLENGTH; lead = substr(line, 1, ind)
    if (ind > 0 && inblk) continue
    if (index(lead, "\t") > 0) { bad(ln, "tab-indent"); continue }
    if (ind > 0) {
      t = substr(line, ind + 1)
      if (t ~ /^-( |$)/) { item = trim(substr(t, 2)); if (item != "" && item !~ /^#/) check_value(item, ln); continue }
      if (lastEmpty && t ~ /^[^ :#\[\]{}"\047&*!|>-][^:]*:( |$)/) { unchecked(ln, "nested-map"); lastEmpty = 0 }
      continue
    }
    inblk = 0; lastEmpty = 0
    pos = 0
    for (j = 1; j <= length(line); j++) {
      c = substr(line, j, 1)
      if (c == ":" && (j == length(line) || substr(line, j + 1, 1) ~ /[ \t]/)) { pos = j; break }
    }
    key = trim(substr(line, 1, pos - 1))
    if (!pos || key == "") { bad(ln, "no-colon"); continue }
    v = trim(substr(line, pos + 1))
    if (key in seen) bad(ln, "duplicate-key " key); else seen[key] = 1
    keys[++nk] = key
    if (v == "" || v ~ /^#/) { lastEmpty = 1; continue }
    c = substr(v, 1, 1)
    if (c == "|" || c == ">") { unchecked(ln, "block-scalar"); inblk = 1; continue }
    if (c == "&") { unchecked(ln, "anchor"); continue }
    if (c == "*") { unchecked(ln, "alias"); continue }
    if (c == "!") { unchecked(ln, "tag"); continue }
    check_value(v, ln)
  }
  if (FN in owned) {
    hasType = 0
    for (k = 1; k <= nk; k++) {
      key = keys[k]
      if (key == "type") hasType = 1
      if (!(key in okf) && key !~ /^x-/) print "OKF_KEY_UNPREFIXED=" FN " " key
    }
    if (!hasType) print "OKF_TYPE_MISSING=" FN
  }
}
BEGIN {
  m = split(ENVIRON["LORE_OWNED"], oa, "\n"); for (i = 1; i <= m; i++) if (oa[i] != "") owned[oa[i]] = 1
  m = split("type title description tags generated verified sources status superseded_by stale_after resource", ka, " ")
  for (i = 1; i <= m; i++) okf[ka[i]] = 1
}
FNR == 1 { if (started) finish(); started = 1; FN = FILENAME; sub(/^\.\//, "", FN); n = 0; closed = 0; fm = 0 }
{
  line = $0; sub(/\r$/, "", line)
  if (FNR == 1) { if (line ~ /^---[ \t]*$/) fm = 1 }
  else if (fm && !closed) { if (line ~ /^(---|\.\.\.)[ \t]*$/) closed = 1; else { L[++n] = line; LN[n] = FNR } }
}
END { if (started) finish() }
'

check_frontmatter() {
  local vault="$1" owned="" f
  for f in "$vault"/projects/*/status.md "$vault"/projects/*/decisions.md "$vault"/projects/*/golden.md "$vault"/preferences/*.md; do
    f="${f#"$vault"/}"
    [ -f "$vault/$f" ] && lore_okf_type "$f" >/dev/null && owned="${owned}${f}${NL}"
  done
  (
    cd "$vault" || exit 0
    # One NUL-separated stream, no intermediate copies: the awk strips the leading ./.
    find . -mindepth 1 -name '.*' -prune -o -type f -name '*.md' -print0 2>/dev/null \
      | LC_ALL=C sort -z | LORE_OWNED="$owned" xargs -0 awk "$VC_FM_AWK"
  )
}

# check_wikilinks <vault> (#685): WIKILINK_LEFTOVER=<file>:<line> per wikilink outside code.
# One lore_link_scan pass over the vault's *.md files; dot-prefixed directories are pruned.
check_wikilinks() {
  local vault="$1" f fl=()
  while IFS= read -r -d '' f; do fl[${#fl[@]}]="$f"; done < <(
    cd "$vault" 2>/dev/null && find . -mindepth 1 -name '.*' -prune -o -type f -name '*.md' -print0 2>/dev/null | LC_ALL=C sort -z
  )
  [ "${#fl[@]}" -gt 0 ] || return 0
  ( cd "$vault" || exit 0
    lore_link_scan "${fl[@]}" | awk -F'\t' '{ f = $1; sub(/^\.\//, "", f); print "WIKILINK_LEFTOVER=" f ":" $2 }' )
}

# check_broken_links <vault> (#821): BROKEN_LINK=<file>:<line> <target> per CommonMark link to a
# .md note that does not resolve inside the vault (lore_link_resolve), outside fenced and inline
# code. The same lore_link_table the `lore view` index reads, so the two agree. A warning.
check_broken_links() {
  local vault="$1" t
  t="$(mktemp "${TMPDIR:-/tmp}/vault-check.XXXXXX")" || return 0
  lore_note_files "$vault" "" --all > "$t"
  lore_link_table "$vault" "$t" | awk -F'\t' '$4 == "" { print "BROKEN_LINK=" $1 ":" $2 " " $3 }'
  rm -f "$t"
}

# check_descriptions <vault> (#822): NOTE_DESCRIPTION_MISSING=<n> <first file>, one line for the
# whole vault (a warning, never a failure). Notes that need a description are chosen by
# lore_note_needs_description (hot notes of projects/, preferences/, knowledge/ and the index).
# One awk pass over all of them; `lore notes --propose` lists the notes with a proposal.
check_descriptions() {
  local vault="$1" rel fl=()
  while IFS= read -r rel; do
    lore_note_needs_description "$rel" && fl[${#fl[@]}]="$vault/$rel"
  done < <(lore_note_files "$vault")
  [ "${#fl[@]}" -gt 0 ] || return 0
  # The listed files, a marker line, then one row per file with a description (an empty file
  # has no row): a listed file with no described row is missing one.
  { printf '%s\n' "${fl[@]}"; printf '@@\n'; lore_note_descriptions "${fl[@]}"; } | awk -F'\t' -v v="$vault/" '
    $0 == "@@" { ph = 1; next }
    !ph { L[++nl] = $0; next }
    $2 != "" { has[$1] = 1 }
    END {
      for (i = 1; i <= nl; i++) if (!(L[i] in has)) { n++; if (first == "") { first = L[i]; sub("^" v, "", first) } }
      if (n) print "NOTE_DESCRIPTION_MISSING=" n " " first
    }'
}

# check_local_leak <vault> (#401): LOCAL_LEAK=<file> <public name> for each tracked
# file under projects/, squad-stats/ or index.md that contains the real name of a
# local-only project (a substring match, case-insensitive). The finding names the file and
# the public name, never the real name (also not inside the path). Names come from the projects of
# lore-config.local.json and the folders of projects/ that the vault git-ignores.
check_local_leak() {
  local vault="$1" names="" n f pub
  git -C "$vault" rev-parse --git-dir >/dev/null 2>&1 || return 0
  if command -v jq >/dev/null 2>&1 && [ -f "$vault/lore-config.local.json" ]; then
    names="$(jq -r '.projects[]? | strings' "$vault/lore-config.local.json" 2>/dev/null)"
  fi
  for f in "$vault"/projects/*/; do
    [ -d "$f" ] || continue
    n="${f%/}"; n="${n##*/}"; names="${names}${NL}${n}"
  done
  # One git call for the whole list (a fork per project breaks the time budget).
  names="$(printf '%s\n' "$names" | sed '/^$/d' | sort -u)"
  [ -n "$names" ] || return 0
  local shared; shared="$(printf '%s\n' "$names" | lore_shared_projects "$vault")"
  local locals; locals="$(if [ -n "$shared" ]; then printf '%s\n' "$names" | grep -vxF "$shared"; else printf '%s\n' "$names"; fi)"
  [ -n "$locals" ] || return 0
  printf '%s\n' "$locals" | while IFS= read -r n; do
    [ -n "$n" ] || continue
    pub="$(lore_public_name "$vault" "$n")"
    git -C "$vault" grep -I -l -i -F -e "$n" -- projects squad-stats ':(icase)index.md' 2>/dev/null \
      | while IFS= read -r f; do
          # A path that carries the name is printed with the public name instead.
          f="$(printf '%s' "$f" | REAL="$n" PUB="$pub" awk '{ s=$0; r=tolower(ENVIRON["REAL"]); o="";
            while ((i=index(tolower(s), r)) > 0) { o=o substr(s,1,i-1) ENVIRON["PUB"]; s=substr(s,i+length(r)) }
            print o s }')"
          printf 'LOCAL_LEAK=%s %s\n' "$f" "$pub"
        done
  done
}

render() {
  local k v hdr=0 any=0 scope=""
  while IFS='=' read -r k v; do
    v="${v//\\\\/\\}"
    case "$k" in
      VAULT_SCOPE) scope="$v"; echo "### Vault health ($v)"; any=1 ;;
      DECISIONS_*) printf '%s=%s\n' "$k" "$v" | bash "$HERE/decisions-lint.sh" render ;;
      STATUS_FILE) echo "status.md: $v" ;;
      STATUS_STALE) echo "status.md: last update $v, older than 7 days" ;;
      STATUS_CHECKPOINT_NEWER) echo "status.md: Last checkpoint newer than the last update ($v)" ;;
      STATUS_OVER_BUDGET) echo "status.md: over budget ($v words); next rebuild compresses" ;;
      INDEX_DUPLICATE) echo "index.md: legacy $v also exists; index.md wins (lore migrate okf removes it)" ;;
      INDEX_FILE) echo "index.md: file is $v" ;;
      INDEX_NO_ROW) echo "index.md: no row for $v" ;;
      INDEX_ROW_BEHIND) echo "index.md: row says ${v%% < *}, status.md says ${v##* < }" ;;
      SESSION_UNCLOSED) echo "session.log: ${v%% oldest *} start(s) without end (oldest ${v##* oldest })" ;;
      JOURNAL_POINTER_MISSING) echo "decisions.md: context is repo and $v has no JOURNAL pointer (#330)" ;;
      VAULT_STRAY_ROOT) echo "vault root: stray file $v" ;;
      VAULT_PROJECT_UNMAPPED) echo "projects/$v exists but no lore-config.json or lore-config.local.json entry maps a checkout to it (run /seed, or map it in lore-config.local.json for a local-only project)" ;;
      LOCAL_LEAK) echo "tracked file ${v% *} contains the real name of a local-only project (public name ${v##* }): remove it and rewrite stats rows with: squad-stats.py collect --fix" ;;
      BROKEN_LINK) echo "${v%% *}: link to ${v#* } does not resolve in the vault" ;;
      WIKILINK_LEFTOVER) echo "$v: wikilink outside code; use a CommonMark link" ;;
      FRONTMATTER_INVALID)
        case "$v" in
          *" duplicate-key generated"*) echo "${v%% *}: frontmatter is not a YAML mapping (${v#* }); run lore check --fix: it keeps the latest generated" ;;
          *" duplicate-key "*) echo "${v%% *}: frontmatter is not a YAML mapping (${v#* }); lore check --fix does not repair it: delete the earlier line of the key by hand, keeping the latest value" ;;
          *) echo "${v%% *}: frontmatter is not a YAML mapping (${v#* })" ;;
        esac ;;
      FRONTMATTER_UNCHECKED) echo "${v%% *}: frontmatter construct ${v#* } is not checked (outside the Lore subset)" ;;
      OKF_TYPE_MISSING) echo "$v: Lore-owned file has frontmatter and no type (run lore stamp)" ;;
      NOTE_DESCRIPTION_MISSING) echo "${v%% *} notes have no description (first: ${v#* }); run lore notes --propose for proposals" ;;
      OKF_MIGRATE) echo "run \`$v\` to add the OKF keys" ;;
      OKF_KEY_UNPREFIXED) echo "${v%% *}: frontmatter key ${v#* } is neither an OKF key nor x-* (rename it x-${v#* })" ;;
      VAULT_CONFIG_INVALID) echo "$v is not valid JSON; project mappings in it are ignored (fix or restore it)" ;;
      VAULT_PROJECT_NO_INDEX) echo "index.md: project $v has a status.md and no row" ;;
      INDEX_ROW_HEALED) echo "fixed: INDEX had two rows for $v, merged into one CommonMark row" ;;
      FIXED_INDEX_ROW_DATE) echo "fixed: INDEX row date for $v" ;;
      FIXED_INDEX_ROW_ADDED) echo "fixed: INDEX row added for $v" ;;
      FIXED_SESSION_CLOSED) echo "fixed: closed ${v%% *} orphaned session start(s) in ${v#* } as 'closed without teardown'" ;;
      DECISIONS_APPLIED_INVERSE) echo "fixed: decisions.md inverse marker $v" ;;
      FIXED_FRONTMATTER_GENERATED) echo "fixed: duplicated generated key in ${v#* } of ${v%% *}, kept the latest" ;;
    esac
  done
  [ "$any" = 1 ] && echo "Fix: lore decide --supersedes ..., or run lore check --fix for the mechanical ones (INDEX rows, orphaned session starts, decisions inverse markers, a duplicated generated key)."
  return 0
}

NL=$'\n'
TAB=$'\t'
FIXED_FILES=""  # lines "<scope><TAB><vault-relative path>"; scope = project name or $SQUAD_VAULT_LEVEL
VC_REPO=""
VC_DESC=0
VC_LINKS=0
main() {
  local cmd="${1:-}"; shift || true
  case "$cmd" in
    render) render; return 0 ;;
    check) ;;
    *) die "usage: vault-check.sh check [--fix] [--all] [--descriptions] [--links] [--vault-wide] [--vault <dir>] [--project <name>] [--context repo] [--repo <dir>] | render" ;;
  esac
  local fix=0 all=0 vwide=0 vault="" name="" ctx=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --fix) fix=1 ;;
      --all) all=1; VC_DESC=1; VC_LINKS=1 ;;
      --links) VC_LINKS=1 ;;
      --descriptions) VC_DESC=1 ;;
      --vault-wide) vwide=1 ;;
      --vault) vault="${2:-}"; shift ;;
      --project) name="${2:-}"; shift ;;
      --context) ctx="${2:-}"; shift ;;
      --repo) VC_REPO="${2:-}"; shift ;;
      *) die "vault-check.sh: unknown option $1" ;;
    esac
    shift
  done
  if [ -z "$vault" ]; then
    local k v sq=""
    while IFS='=' read -r k v; do
      case "$k" in VAULT_PATH) vault="$v" ;; DISPLAY_NAME) [ -z "$name" ] && name="$v" ;; SQUAD_DIR) sq="$v" ;; esac
    done < <("$HERE/path-resolve.sh" 2>/dev/null)
    lore_dir_is_repo "$vault" "$name" "$sq" && ctx=repo
  fi
  [ -d "$vault" ] || die "vault-check.sh: no vault at $vault" 2
  STATE_NAME="$(lore_state_name "$vault")"
  # --fix prints its FIXED_* lines only once the commits are made (#806): buffer stdout.
  local obuf=""
  if [ "$fix" = 1 ]; then
    obuf="$(mktemp "${TMPDIR:-/tmp}/vault-check.XXXXXX")" || die "vault-check.sh: cannot create a temp file" 20
    trap 'rm -f "$obuf"' EXIT
    exec 4>&1 1>"$obuf"
  fi
  if [ "$all" = 1 ]; then
    local d
    for d in "$vault"/projects/*/; do
      d="${d%/}"; [ -d "$d" ] || continue
      check_project "$vault" "${d##*/}" "" "$fix"
    done
    check_vault "$vault"
  else
    # --descriptions or --links alone is a vault-wide scan: it needs no project.
    if [ -n "$name" ] || [ "$VC_DESC$VC_LINKS" = 00 ] || [ "$vwide" = 1 ]; then
      [ -n "$name" ] || die "vault-check.sh: no project resolved (use --project or run inside a mapped project)" 2
      check_project "$vault" "$name" "$ctx" "$fix"
    fi
    if [ "$vwide" = 1 ]; then
      check_vault "$vault"
    elif [ "$VC_DESC$VC_LINKS" != 00 ]; then
      # --descriptions / --links alone: those vault-wide scans only (#822, #821), not the rest of check_vault.
      local nd="" bl=""
      [ "$VC_DESC" = 1 ] && nd="$(check_descriptions "$vault")"
      [ "$VC_LINKS" = 1 ] && bl="$(check_broken_links "$vault")"
      [ -n "$nd$bl" ] && { emit VAULT_SCOPE vault; [ -z "$nd" ] || printf '%s\n' "$nd"; [ -z "$bl" ] || printf '%s\n' "$bl"; }
    fi
  fi
  # Commit only the files --fix wrote, one `lore commit` per scope (#806): the INDEX
  # goes to the vault-level scope, a project's files to that project's own scope, so
  # each fix is committed in the worktree it was written in and never in one named for
  # another project. Nothing fixed, nothing committed. A refused or failed commit exits
  # non-zero (lore_commit_fail) before any FIXED_* line is printed. Pushing and the PR
  # are the same as for every Lore writer: `lore commit` (state-only auto-merge push)
  # and the session-end `lore push`.
  if [ "$fix" = 1 ] && [ -n "$FIXED_FILES" ] \
     && [ "$(git -C "$vault" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$vault" && pwd -P)" ]; then
    local f sc s2 scopes="" paths who cout
    while IFS="$TAB" read -r sc f; do
      [ -n "$sc" ] || continue
      case "$NL$scopes$NL" in *"$NL$sc$NL"*) ;; *) scopes="${scopes}${sc}${NL}" ;; esac
    done <<< "$FIXED_FILES"
    while IFS= read -r sc; do
      [ -n "$sc" ] || continue
      paths=()
      while IFS="$TAB" read -r s2 f; do
        [ "$s2" = "$sc" ] && [ -n "$f" ] || continue
        case " ${paths[*]:-} " in *" $f "*) continue ;; esac
        paths+=("$f")
      done <<< "$FIXED_FILES"
      [ "${#paths[@]}" -gt 0 ] || continue
      who=(--project "$sc"); [ "$sc" = "$SQUAD_VAULT_LEVEL" ] && who=(--vault-level)
      cout="$(bash "$VC_HOOK_DIR/lore" commit --vault "$vault" "${who[@]}" --message "[lore] check --fix $sc $(now_ts)" --paths "${paths[@]}")" || lore_commit_fail $? "$cout"
    done <<< "$scopes"
  fi
  if [ -n "$obuf" ]; then exec 1>&4 4>&-; cat "$obuf"; rm -f "$obuf"; trap - EXIT; fi
  return 0
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then main "$@"; fi
