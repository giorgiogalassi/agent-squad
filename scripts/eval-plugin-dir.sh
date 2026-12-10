#!/usr/bin/env bash
# eval-plugin-dir.sh: prints the path of a temporary agent-squad plugin dir for
# `claude plugin eval` (README "Evals (tier 2)"). Plain bash 3.2, needs jq.
#
# `claude plugin eval <dir>` loads <dir> as an inline plugin, and an inline plugin cannot
# resolve the `dependencies` entry (lore ^1) of claude/.claude-plugin/plugin.json: agent-squad
# then does not load at all. The dir printed here is a real copy of claude/ (symlinks out of the
# plugin dir are rejected as path-traversal, and evals/ may not be a link) whose plugin.json has
# no `dependencies`. Its evals/.repo-root names the checkout, so the scaffold still finds
# scripts/ and lore/. Lore is provided to the session by the eval scaffold
# (claude/evals/lib/scaffold-common.sh). The dir lives under ${TMPDIR:-/tmp}, never in the
# repo; the checkout is not modified.
set -eu
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
src="$repo/claude"
command -v jq >/dev/null 2>&1 || { echo "eval-plugin-dir: jq is required" >&2; exit 1; }
dest="$(mktemp -d "${TMPDIR:-/tmp}/agent-squad-eval.XXXXXX")"
cp -R "$src/." "$dest/"
printf '%s\n' "$repo" > "$dest/evals/.repo-root"
jq 'del(.dependencies)' "$src/.claude-plugin/plugin.json" > "$dest/.claude-plugin/plugin.json"
printf '%s\n' "$dest"
