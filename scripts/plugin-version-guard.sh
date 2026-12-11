#!/usr/bin/env bash
# Report a hand edit of "version" in a plugin manifest (#293, per plugin #600),
# or check that the latest release tag and the manifest agree (#600).
# Used by .github/workflows/plugin-version-guard.yml. Needs a git checkout with
# enough history to find the merge-base.
#
# Usage: scripts/plugin-version-guard.sh --base <ref> [--head <ref>] [--head-branch <name>] [--plugin <name>]
#        scripts/plugin-version-guard.sh --check-tag --plugin <name> [--tag <tag>] [--marketplace <file>]
#
# --plugin agent-squad (default) reads claude/.claude-plugin/plugin.json, --plugin lore
# reads lore/.claude-plugin/plugin.json. Creating the lore manifest (absent at the
# merge-base) is allowed; later hand edits of its version are refused, as for agent-squad.
#
# --check-tag (post-merge, on main after the tag job): the latest `<plugin>--v*` tag
# (highest version; or --tag to name one) must equal the manifest version in the working
# tree, and the marketplace (default .claude-plugin/marketplace.json) must list an entry
# named <plugin> with its source (./claude, ./lore). The marketplace entry has no
# version. Mismatch: OUTCOME=fail, exit 1, TAG_VERSION and MANIFEST_VERSION both named.
#   OUTCOME=pass|fail  REASON=<text>  TAG=<tag or empty>  TAG_VERSION=  MANIFEST_VERSION=
#
# The "before" version is read at `git merge-base <base> <head>`, not at the
# base tip, so a bump that landed on the base after the PR branched is not
# mistaken for an edit by the PR.
#
# Stdout (SCRIPT_CONTRACT.md): KEY=value lines
#   OUTCOME=pass|skip|fail
#   REASON=<short text>
#   BEFORE=<version at merge-base>   AFTER=<version at head>   (when read)
# Exit: 0 pass or skip, 2 usage error, 10 version edited (OUTCOME=fail),
#       20 git failure (no merge-base, unreadable ref),
#       1 tag check failed (--check-tag only).
set -u
base="" head="HEAD" head_branch="" plugin="agent-squad" check_tag=0 tag="" marketplace=".claude-plugin/marketplace.json"
while [ $# -gt 0 ]; do
  case "$1" in
    --base)        [ $# -ge 2 ] || { echo "error: --base needs a value" >&2; exit 2; }
                   base="$2"; shift 2 ;;
    --head)        [ $# -ge 2 ] || { echo "error: --head needs a value" >&2; exit 2; }
                   head="$2"; shift 2 ;;
    --head-branch) [ $# -ge 2 ] || { echo "error: --head-branch needs a value" >&2; exit 2; }
                   head_branch="$2"; shift 2 ;;
    --plugin)      [ $# -ge 2 ] || { echo "error: --plugin needs a value" >&2; exit 2; }
                   plugin="$2"; shift 2 ;;
    --tag)         [ $# -ge 2 ] || { echo "error: --tag needs a value" >&2; exit 2; }
                   tag="$2"; shift 2 ;;
    --marketplace) [ $# -ge 2 ] || { echo "error: --marketplace needs a value" >&2; exit 2; }
                   marketplace="$2"; shift 2 ;;
    --check-tag)   check_tag=1; shift ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done
case "$plugin" in
  agent-squad) dir=claude ;;
  lore)        dir=lore ;;
  *) echo "error: unknown plugin: $plugin (agent-squad or lore)" >&2; exit 2 ;;
esac
manifest="$dir/.claude-plugin/plugin.json"

if [ "$check_tag" = 1 ]; then
  if [ -z "$tag" ]; then
    tag="$(git tag -l "$plugin--v*" --sort=-v:refname 2>/dev/null | head -n 1)" || exit 20
  fi
  tag_version="${tag#"$plugin"--v}"
  [ -f "$manifest" ] || { echo "error: $manifest not found" >&2; exit 20; }
  mver="$(jq -r '.version // empty' "$manifest")" || exit 20
  echo "TAG=$tag"; echo "TAG_VERSION=$tag_version"; echo "MANIFEST_VERSION=$mver"
  if [ -z "$tag" ]; then
    echo "OUTCOME=fail"; echo "REASON=no $plugin--v* tag (manifest says $mver)"; exit 1
  fi
  if [ "$tag_version" != "$mver" ]; then
    echo "OUTCOME=fail"; echo "REASON=tag $tag ($tag_version) and $manifest ($mver) disagree"; exit 1
  fi
  [ -f "$marketplace" ] || { echo "error: $marketplace not found" >&2; exit 20; }
  if ! jq -e --arg n "$plugin" --arg s "./$dir" '.plugins[]? | select(.name == $n and .source == $s)' "$marketplace" >/dev/null 2>&1; then
    echo "OUTCOME=fail"; echo "REASON=marketplace has no entry $plugin with source ./$dir"; exit 1
  fi
  echo "OUTCOME=pass"; echo "REASON=tag, manifest and marketplace agree"; exit 0
fi

[ -n "$base" ] || { echo "usage: $0 --base <ref> [--head <ref>] [--head-branch <name>]" >&2; exit 2; }

case "$head_branch" in
  chore/plugin-v*) echo "OUTCOME=skip"; echo "REASON=bump branch"; exit 0 ;;
esac

mb="$(git merge-base "$base" "$head" 2>/dev/null)" || { echo "error: no merge-base for $base and $head (shallow clone?)" >&2; exit 20; }

if ! git cat-file -e "$mb:$manifest" 2>/dev/null; then
  echo "OUTCOME=skip"; echo "REASON=manifest absent at merge-base"; exit 0
fi
before="$(git show "$mb:$manifest" | jq -r '.version // empty')" || exit 20
if [ -z "$before" ]; then
  echo "OUTCOME=skip"; echo "REASON=no version at merge-base"; exit 0
fi
after="$(git show "$head:$manifest" 2>/dev/null | jq -r '.version // empty')" || exit 20
echo "BEFORE=$before"; echo "AFTER=$after"
if [ "$before" != "$after" ]; then
  echo "OUTCOME=fail"; echo "REASON=version changed"; exit 10
fi
echo "OUTCOME=pass"; echo "REASON=version untouched"
