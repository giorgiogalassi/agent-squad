#!/usr/bin/env bash
# Create the release tag `<plugin>--v<version>` for a plugin manifest (#600).
# Used by the release job in .github/workflows/plugin-version.yml. Plugin
# dependency resolution reads these tags, so a missing or wrong one breaks
# installs of agent-squad.
#
# Usage: scripts/plugin-release-tag.sh --plugin agent-squad|lore [--sha <ref>] [--push]
#
# The version is the one in the manifest at <sha> (default HEAD), never a
# computed one: a plugin already at its first version (lore 1.0.0 with no
# `lore--v1.0.0` tag) is tagged as is, without a bump. An existing tag is left
# alone (idempotent); if it points at another commit than <sha> that is
# reported, not moved. --push pushes the new tag to origin.
#
# Stdout (SCRIPT_CONTRACT.md): KEY=value lines
#   OUTCOME=applied|unchanged  CHANGED=yes|no  TAG=<tag>  VERSION=<version>
# Exit: 0 ok, 2 usage error, 10 manifest unreadable or malformed version,
#       20 git failure (tag or push).
set -u
plugin="" sha=HEAD push=0
while [ $# -gt 0 ]; do
  case "$1" in
    --plugin) [ $# -ge 2 ] || { echo "error: --plugin needs a value" >&2; exit 2; }
              plugin="$2"; shift 2 ;;
    --sha)    [ $# -ge 2 ] || { echo "error: --sha needs a value" >&2; exit 2; }
              sha="$2"; shift 2 ;;
    --push)   push=1; shift ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done
case "$plugin" in
  agent-squad) dir=claude ;;
  lore)        dir=lore ;;
  *) echo "usage: $0 --plugin agent-squad|lore [--sha <ref>] [--push]" >&2; exit 2 ;;
esac

manifest="$dir/.claude-plugin/plugin.json"
version="$(git show "$sha:$manifest" 2>/dev/null | jq -r '.version // empty')"
case "$version" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "error: no valid version in $manifest at $sha: '$version'" >&2; exit 10 ;;
esac
case "$version" in *[!0-9.]*) echo "error: malformed version: $version" >&2; exit 10 ;; esac

tag="$plugin--v$version"
echo "TAG=$tag"; echo "VERSION=$version"
if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
  target="$(git rev-parse "$sha^{commit}")"; have="$(git rev-parse "$tag^{commit}")"
  [ "$target" = "$have" ] || echo "warning: $tag exists at $have, not at $target; left in place" >&2
  echo "CHANGED=no"; echo "OUTCOME=unchanged"; exit 0
fi
git tag -a "$tag" -m "$plugin $version" "$sha" || exit 20
if [ "$push" = 1 ]; then git push origin "refs/tags/$tag" || exit 20; fi
echo "CHANGED=yes"; echo "OUTCOME=applied"
