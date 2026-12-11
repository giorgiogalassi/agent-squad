#!/usr/bin/env bash
# lore-migrate-decision-links.sh - `lore migrate decision-links [--apply] [--vault <dir>]` (#718).
# Sourced by `lore` (needs lore-common.sh and lore-migrate-links.sh), never executed. Bash 3.2.
# Dry-run-first back-fill of entry IDs and marker links in every decisions.md / decisions-archive.md;
# the matching lives in decisions-lint.sh (`links`). Local-only projects are converted in place and not committed.

LORE_MIGRATE_DLINKS_USAGE="usage: lore migrate decision-links [--apply] [--vault <dir>]"

cmd_migrate_decision_links() {
  local vault="" apply=0 vp blockers rc d proj f out line k v rel
  local c_conv=0 c_ids=0 c_unres=0 c_amb=0 report="" projs="" shared=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --apply) apply=1; shift ;;
      --vault) [ $# -ge 2 ] || lore_fail 2 "$LORE_MIGRATE_DLINKS_USAGE"; vault="$2"; shift 2 ;;
      *) lore_fail 2 "$LORE_MIGRATE_DLINKS_USAGE" ;;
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
      printf '%s\n' "$blockers" | while IFS= read -r line; do lore_emit BLOCKER "$line"; done
      lore_fail 10 "open Lore work, merge or close it first: $(printf '%s' "$blockers" | tr '\n' ';')"
    fi
  fi

  for d in "$vp"/projects/*/; do
    [ -d "$d" ] || continue
    proj="$(basename "$d")"
    f="$d/decisions.md"; [ -f "$f" ] || f="$d/decisions-archive.md"
    [ -f "$f" ] || continue
    projs="$projs$proj"$'\n'
    out="$(bash "$HOOK_DIR/decisions-lint.sh" links "$f")" || lore_fail 20 "decisions-lint links failed for $proj"
    while IFS='=' read -r k v; do
      case "$k" in
        CONVERTED) c_conv=$((c_conv + v)) ;;
        IDS) c_ids=$((c_ids + v)) ;;
        UNRESOLVED) c_unres=$((c_unres + 1)); report="$report$k projects/$proj/$v"$'\n' ;;
        AMBIGUOUS) c_amb=$((c_amb + 1)); report="$report$k projects/$proj/$v"$'\n' ;;
      esac
    done <<EOF_OUT
$out
EOF_OUT
  done

  local outcome=dry-run changed=no
  if [ "$apply" = 1 ]; then
    if [ "$c_unres" != 0 ] || [ "$c_amb" != 0 ]; then
      lore_emit CONVERTED "$c_conv"; lore_emit UNRESOLVED "$c_unres"; lore_emit AMBIGUOUS "$c_amb"
      printf '%s' "$report" | while IFS= read -r line; do [ -n "$line" ] && lore_emit REPORT "$line"; done
      lore_fail 10 "UNRESOLVED or AMBIGUOUS markers remain; fix them in the vault first (nothing written)"
    fi
    outcome=unchanged
    local cp=() lines
    while IFS= read -r proj; do
      [ -n "$proj" ] || continue
      f="$vp/projects/$proj/decisions.md"; [ -f "$f" ] || f="$vp/projects/$proj/decisions-archive.md"
      bash "$HOOK_DIR/decisions-lint.sh" links "$f" --apply >/dev/null || lore_fail 20 "cannot rewrite $proj decisions (partly written)"
      bash "$HOOK_DIR/decisions-lint.sh" fix "$f" >/dev/null || lore_fail 20 "decisions-lint fix failed for $proj (partly written)"
      if ! lore_local_only "$vp" "$proj"; then
        lines="$(git -C "$vp" diff --name-only -- "projects/$proj/decisions.md" "projects/$proj/decisions-archive.md")"
        while IFS= read -r rel; do [ -n "$rel" ] && cp[${#cp[@]}]="$rel"; done <<EOF_DIFF
$lines
EOF_DIFF
      fi
    done <<EOF_PROJS
$projs
EOF_PROJS
    if [ "${#cp[@]}" -gt 0 ]; then
      ( cd "$vp" && bash "$HOOK_DIR/lore" commit --vault "$vp" --vault-level --message "[lore] migrate decision-links" \
          --paths "${cp[@]}" ) >/dev/null \
        || lore_fail 20 "commit failed (files rewritten, uncommitted)"
    fi
    if [ "$c_conv" != 0 ] || [ "$c_ids" != 0 ] || [ "${#cp[@]}" -gt 0 ]; then outcome=applied; changed=yes; fi
  fi
  lore_emit OUTCOME "$outcome"; lore_emit CHANGED "$changed"
  lore_emit CONVERTED "$c_conv"; lore_emit IDS "$c_ids"; lore_emit UNRESOLVED "$c_unres"; lore_emit AMBIGUOUS "$c_amb"
  printf '%s' "$report" | while IFS= read -r line; do [ -n "$line" ] && lore_emit REPORT "$line"; done
}
