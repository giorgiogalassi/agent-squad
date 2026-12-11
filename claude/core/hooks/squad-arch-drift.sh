#!/usr/bin/env bash
# squad-arch-drift.sh <architecture.md> <repo> <config.json>: prints "<days>,<commits>" when
# architecture.md is older than N days and more than M structural commits touched the repo
# since; prints nothing otherwise (#404, moved from Lore's vault-check in #740).
# N/M come from chisel.architecture_drift.{days,commits} in the config, default 60/30.
# SQUAD_DRIFT_NOW ("YYYY-MM-DD HH:MM") replaces the current time, for tests.
# epoch_of <YYYY-MM-DD HH:MM>: epoch seconds (BSD date, then GNU date).
epoch_of() {
  date -j -f '%Y-%m-%d %H:%M' "$1" '+%s' 2>/dev/null || date -d "$1" '+%s' 2>/dev/null
}
# arch_drift <architecture.md> <repo> <config.json>: prints
# "<days>,<commits>" when the file is older than N days and more than M structural
# commits touched the repo since it was written; prints nothing otherwise. Structural =
# a commit touching package.json, a lockfile, a build/tooling config (root or one
# level down, for workspaces), or adding/removing a file directly under a top-level
# directory. Commits are only counted when the age test passes, so a fresh
# architecture.md costs one stat and one date. Not reported in a shallow clone:
# architecture.md's last commit there is the shallow boundary (dated at the tip) and
# the history to count is missing, so the age reads as fresh. Run on a full clone.
arch_drift() {
  local arch="$1" repo="$2" cfg="$3" nd=60 nc=30 m mt now age commits v
  [ -f "$arch" ] && [ -d "$repo" ] || return 0
  if [ -f "$cfg" ] && [[ "$(<"$cfg")" == *architecture_drift* ]] && command -v jq >/dev/null 2>&1; then
    v="$(jq -r '.chisel.architecture_drift.days // empty' "$cfg" 2>/dev/null)"
    case "$v" in ''|*[!0-9]*) ;; *) nd="$v" ;; esac
    v="$(jq -r '.chisel.architecture_drift.commits // empty' "$cfg" 2>/dev/null)"
    case "$v" in ''|*[!0-9]*) ;; *) nc="$v" ;; esac
  fi
  # BSD `stat -f %m` prints the mtime; GNU `stat -f` is filesystem status (it prints a
  # multi-line "File: ..." block), so accept the BSD output only when it is all digits.
  mt="$(stat -f %m -- "$arch" 2>/dev/null)"
  case "$mt" in ''|*[!0-9]*) mt="$(stat -c %Y -- "$arch" 2>/dev/null)" ;; esac
  case "$mt" in ''|*[!0-9]*) return 0 ;; esac
  # Written-at = max(commit date, mtime when the file is dirty); untracked -> mtime.
  # A fresh clone resets mtimes, so the commit date is the stable source.
  m="$mt"
  local ad ab ct
  ad="$(dirname -- "$arch")"; ab="$(basename -- "$arch")"
  if git -C "$ad" ls-files --error-unmatch -- "$ab" >/dev/null 2>&1; then
    ct="$(git -C "$ad" log -1 --format=%ct -- "$ab" 2>/dev/null)"
    case "$ct" in ''|*[!0-9]*) ;; *)
      m="$ct"
      if [ -n "$(git -C "$ad" status --porcelain -- "$ab" 2>/dev/null)" ] && [ "$mt" -gt "$ct" ]; then m="$mt"; fi ;;
    esac
  fi
  now="$(epoch_of "${SQUAD_DRIFT_NOW:-$(date "+%Y-%m-%d %H:%M")}")"; [ -n "$now" ] || return 0
  age=$(( (now - m) / 86400 ))
  [ "$age" -gt "$nd" ] || return 0
  commits="$( { 
    git -C "$repo" log --since="$m" --format=%H -- \
      package.json package-lock.json pnpm-lock.yaml yarn.lock bun.lockb \
      pyproject.toml uv.lock poetry.lock Cargo.toml Cargo.lock go.mod go.sum Gemfile.lock composer.lock \
      Makefile Dockerfile tsconfig.json angular.json next.config.js next.config.mjs next.config.ts \
      vite.config.ts vite.config.js webpack.config.js \
      ':(glob)*/package.json' ':(glob)*/tsconfig.json' 2>/dev/null
    git -C "$repo" log --since="$m" --diff-filter=AD --format=%H -- ':(glob)*/*' 2>/dev/null
  } | sort -u | head -n $((nc + 1)) | grep -c . )"
  [ "${commits:-0}" -gt "$nc" ] && echo "$age,$commits"
  return 0
}

arch_drift "${1:-}" "${2:-}" "${3:-}"
