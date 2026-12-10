#!/usr/bin/env bash
# Compute the next plugin version from the current one and a label set.
# Pure: no git, no gh, no file access. Used by .github/workflows/plugin-version.yml.
#
# Usage: scripts/plugin-version-bump.sh --version X.Y.Z --labels "a,b,c"
#        scripts/plugin-version-bump.sh --files-from <file|-> [--skip <plugin>]...
#
# Targets mode (#600): reads the changed file names (one per line) and prints
# which plugins the PR bumps: `claude/` -> agent-squad, `lore/` -> lore, both
# when both changed (the PR's bump label then applies to both). --skip drops a
# plugin from the list (first release: lore is skipped while its manifest is
# absent on the base, so it is not bumped past 1.0.0).
# --tags "<tag names, one per line>" (first release): a plugin with no `<plugin>--v*` tag
# in the list is skipped, so it is never bumped before its first tag exists; the release
# job tags the manifest version as it is. Without --tags nothing is skipped this way.
#   TARGETS=<space-separated plugin names, possibly empty>
#   CHANGED=yes|no   OUTCOME=applied|unchanged   (applied when TARGETS is not empty)
#
# Rule (owner decision, #293), highest match wins:
#   breaking-change -> major   (X+1.0.0)
#   enhancement     -> minor   (X.Y+1.0)
#   bug             -> patch   (X.Y.Z+1)
#   anything else (documentation only, no labels) -> none
#
# Stdout (SCRIPT_CONTRACT.md): KEY=value lines
#   BUMP=major|minor|patch|none
#   NEW_VERSION=<version>      (equals the input when BUMP=none)
#   CHANGED=yes|no
#   OUTCOME=applied|unchanged   (applied when the version moves)
# Exit: 0 ok (including no bump), 2 usage error, 10 malformed version.
set -u

version="" labels="" have_v=0 have_l=0 files_from="" skips="," have_tags=0 tags=""
while [ $# -gt 0 ]; do
  case "$1" in
    --files-from) [ $# -ge 2 ] || { echo "error: --files-from needs a value" >&2; exit 2; }
               files_from="$2"; shift 2 ;;
    --tags)    [ $# -ge 2 ] || { echo "error: --tags needs a value" >&2; exit 2; }
               tags="$2"; have_tags=1; shift 2 ;;
    --skip)    [ $# -ge 2 ] || { echo "error: --skip needs a value" >&2; exit 2; }
               skips="$skips$2,"; shift 2 ;;
    --version) [ $# -ge 2 ] || { echo "error: --version needs a value" >&2; exit 2; }
               version="$2"; have_v=1; shift 2 ;;
    --labels)  [ $# -ge 2 ] || { echo "error: --labels needs a value" >&2; exit 2; }
               labels="$2"; have_l=1; shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done
if [ -n "$files_from" ]; then
  if [ "$files_from" = - ]; then list="$(cat)"; else
    list="$(cat "$files_from" 2>/dev/null)" || { echo "error: cannot read $files_from" >&2; exit 2; }
  fi
  if [ "$have_tags" = 1 ]; then
    for pl in agent-squad lore; do
      printf '%s\n' "$tags" | grep -q "^$pl--v" || skips="$skips$pl,"
    done
  fi
  targets=""
  if printf '%s\n' "$list" | grep -q '^claude/'; then
    case "$skips" in *,agent-squad,*) ;; *) targets="agent-squad" ;; esac
  fi
  if printf '%s\n' "$list" | grep -q '^lore/'; then
    case "$skips" in *,lore,*) ;; *) targets="${targets:+$targets }lore" ;; esac
  fi
  echo "TARGETS=$targets"
  if [ -n "$targets" ]; then echo "CHANGED=yes"; echo "OUTCOME=applied"; else echo "CHANGED=no"; echo "OUTCOME=unchanged"; fi
  exit 0
fi
[ "$have_v" = 1 ] && [ "$have_l" = 1 ] || { echo "usage: $0 --version X.Y.Z --labels a,b,c" >&2; exit 2; }

case "$version" in
  ''|*[!0-9.]*|.*|*.|*..*) echo "error: malformed version: $version" >&2; exit 10 ;;
esac
IFS=. read -r major minor patch extra <<EOV
$version
EOV
if [ -z "$major" ] || [ -z "$minor" ] || [ -z "$patch" ] || [ -n "$extra" ]; then
  echo "error: malformed version: $version" >&2; exit 10
fi

bump=none
case ",$labels," in *,breaking-change,*) bump=major ;; esac
if [ "$bump" = none ]; then case ",$labels," in *,enhancement,*) bump=minor ;; esac; fi
if [ "$bump" = none ]; then case ",$labels," in *,bug,*) bump=patch ;; esac; fi

# 10# forces base 10 so a leading zero is never read as octal.
major=$((10#$major)); minor=$((10#$minor)); patch=$((10#$patch))
case "$bump" in
  major) new="$((major + 1)).0.0" ;;
  minor) new="$major.$((minor + 1)).0" ;;
  patch) new="$major.$minor.$((patch + 1))" ;;
  none)  new="$version" ;;
esac

echo "BUMP=$bump"
echo "NEW_VERSION=$new"
if [ "$bump" = none ]; then echo "CHANGED=no"; echo "OUTCOME=unchanged"; else echo "CHANGED=yes"; echo "OUTCOME=applied"; fi
