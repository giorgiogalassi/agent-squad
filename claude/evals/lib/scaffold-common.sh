#!/usr/bin/env bash
# Shared scaffold for the tier-2 eval cases (sourced by each case's
# scaffold.sh). Runs as the invoking user with HOME set to the run's temp
# home and cwd = the run's workspace ($HOME/cwd), limit 120 s. Bash 3.2.
#
# Usage (from a case scaffold.sh):  . lib/scaffold-common.sh; squad_scaffold <make-fixture args>
#
# Result in the workspace (cwd):
#   project/    symlink to the fixture repo (main + local bare origin)
#   worktree/   symlink to the fixture worktree (only with --worktree)
#   lore-plugin symlink to the repo's lore/ plugin dir (not loaded by the eval)
#   bin/gh      copy of scripts/gh-shim/gh (belt and braces; the real PATH
#               prefix comes from the launcher: PATH="$PWD/scripts/gh-shim:$PATH")
# and under $HOME: .local/share/lore/bin/lore (Lore shim -> repo lore/), second-brain/ (lore-config.json
# mapping project/worktree/workspace to "fixture", plus the fixture's
# chisel-config.json). The vault lives under HOME because the eval sandbox
# allows Bash writes there (verified; see README "Evals (tier 2)").
set -eu

# Sandbox guard (#392). These scaffolds write $HOME/second-brain/lore-config.json
# and projects/; run against a real HOME they destroy the user's vault. They
# proceed only when provably in the eval sandbox: the run's cwd is physically
# $HOME/cwd (how `claude plugin eval` lays out its temp HOME), or the caller
# opted in explicitly with SQUAD_EVAL_SANDBOX=1 (used by the tests).
squad_in_sandbox() {
  local here home
  [ "${SQUAD_EVAL_SANDBOX:-}" = "1" ] && return 0
  [ -n "${HOME:-}" ] && [ -d "$HOME/cwd" ] || return 1
  here="$(pwd -P)"; home="$(cd "$HOME/cwd" && pwd -P)"
  [ "$here" = "$home" ]
}

# Succeeds when <file> is absent or maps only "fixture" (an earlier scaffold
# run); fails when it maps any other project name.
squad_config_is_fixture_only() {
  [ -f "$1" ] || return 0
  ! sed 's/"[^"]*" *: *"fixture"//g' "$1" | grep -q '"[^"]*" *: *"[^"]'
}

squad_scaffold() {
  local self repo out key val
  if ! squad_in_sandbox; then
    echo "scaffold: refusing to run outside the eval sandbox: it would overwrite \$HOME/second-brain (lore-config.json, projects/). Case scaffolds are for 'claude plugin eval' only; set SQUAD_EVAL_SANDBOX=1 with a throwaway HOME to override." >&2
    exit 1
  fi
  if ! squad_config_is_fixture_only "$HOME/second-brain/lore-config.json"; then
    echo "scaffold: refusing to overwrite $HOME/second-brain/lore-config.json: it maps non-fixture projects" >&2
    exit 1
  fi
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  repo="$(cd "$self/../../.." && pwd)"
  # Run from the temporary copy built by scripts/eval-plugin-dir.sh: evals/.repo-root names the checkout.
  [ ! -f "$self/../.repo-root" ] || repo="$(cat "$self/../.repo-root")"
  WORKSPACE="$(pwd -P)"

  # Hooks are not copied: the eval loads claude/ as a plugin, so
  # ${CLAUDE_PLUGIN_ROOT}/hooks/ resolves to the checkout.
  mkdir -p "$WORKSPACE/bin"
  cp "$repo/scripts/gh-shim/gh" "$WORKSPACE/bin/gh"
  chmod +x "$WORKSPACE/bin/gh"

  # Lore is its own plugin (./lore) and `claude plugin eval claude/` loads only
  # agent-squad, so the session cannot reach Lore on its own. Install the Lore shim
  # under the sandbox HOME (where `squad-lore` looks, see claude/core/hooks/squad-lore)
  # pointing at the checkout's lore/, reusing the test shim writer, and expose lore/ as
  # $WORKSPACE/lore-plugin so prompts can name a concrete path. The guard above ran
  # first, so this only ever writes under the sandbox HOME.
  . "$repo/scripts/lib/lore-shim.sh"
  test_lore_shim "$repo/lore" "$HOME/.local/share"
  ln -sfn "$repo/lore" "$WORKSPACE/lore-plugin"

  # The fixture is built INSIDE the workspace (TMPDIR points at it).
  out="$(TMPDIR="$WORKSPACE" bash "$repo/scripts/fixtures/make-fixture.sh" "$@")"
  PROJECT=""; WORKTREE=""; VAULT=""
  while IFS='=' read -r key val; do
    case "$key" in
      PROJECT) PROJECT="$val" ;;
      WORKTREE) WORKTREE="$val" ;;
      VAULT) VAULT="$val" ;;
    esac
  done <<EOT
$out
EOT
  [ -n "$PROJECT" ] && [ -n "$VAULT" ] || { echo "scaffold: make-fixture.sh gave no PROJECT/VAULT" >&2; exit 1; }

  mkdir -p "$HOME/second-brain/projects"
  rm -rf "$HOME/second-brain/projects/fixture"
  cp -R "$VAULT/projects/fixture" "$HOME/second-brain/projects/fixture"
  {
    printf '{"projects":{"%s":"fixture","%s":"fixture"' "$PROJECT" "$WORKSPACE"
    [ -z "$WORKTREE" ] || printf ',"%s":"fixture"' "$WORKTREE"
    printf '}}\n'
  } > "$HOME/second-brain/lore-config.json"

  ln -s "$PROJECT" "$WORKSPACE/project"
  [ -z "$WORKTREE" ] || ln -s "$WORKTREE" "$WORKSPACE/worktree"
}
