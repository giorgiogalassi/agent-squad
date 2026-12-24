#!/usr/bin/env bash
# squad-lint.sh — parity and contract lint for the claude/ and codex/ trees.
#
# Turns the exhortation in CLAUDE.md ("grep both trees before declaring
# done") into a gate. Twenty-six checks, each independent and each able to fail
# the run on its own:
#
#   1. path-resolution protocol presence in every skill and agent
#   2. claude/codex file-set parity, plus a narrow semantic-drift check,
#      both checked against the PLATFORM_DIFFERENCES.md allowlist
#   3. chisel-config.json field cross-references (a field read somewhere
#      must be written somewhere)
#   4. dangling documentation pointers (referenced files must exist)
#   5. delegation tool: a SKILL.md whose body delegates to an agent must list
#      `Agent` in allowed-tools, and no skill may use the legacy `Task` name
#   6. gh write ban: every `gh <sub>` in claude/skills and claude/agents must
#      be a read form, carry <!-- lint:gh-ok -->, or match an entry in
#      scripts/lint-allowlist-1b.txt (each entry must name its retiring batch)
#   7. label-doc/test tie: every LABEL_STATE_MACHINE.md row whose "Performed
#      by" cell names squad-labels.sh has a test in scripts/test-squad-labels.sh
#      whose name starts with its id (L<n> , or D- for the id "D"), and every
#      such test id has a script-performed row; a row that is not script-performed
#      may name its test file with `tested in scripts/<file>` and then needs a
#      `check "<id> ..."` line there (no row uses this form today)
#   8. hook refs exist: every ${CLAUDE_PLUGIN_ROOT}/{hooks,core/hooks}/<x> referenced
#      in claude/skills/**, claude/agents/*.md or claude/modules/** must exist as
#      claude/{hooks,core/hooks}/<x> (a module may name its own hooks/ too), and no
#      copy-install ~/.claude/hooks/ reference may remain
#   9. plugin layout: plugin.json has name/version/description, every script
#      claude/hooks/hooks.json registers exists, and no agent sets a
#      frontmatter key plugin subagents ignore (hooks, mcpServers,
#      permissionMode, initialPrompt)
#  10. description drift: reven.md must keep the mandatory `## Description
#      drift` section in its output template, with the `none:` form, and
#      ralph/SKILL.md must apply it through squad-pr-desc.sh
#  11. safe test tmp root: scripts/test-*.sh must not run `$(mktemp ...)`
#      outside a `$TMPROOT`/`$TMP`/`$tmp` parent, and must not install a raw
#      `trap 'rm -rf ...'`; they source scripts/lib/test-tmp.sh instead (an
#      empty mktemp result otherwise turns the EXIT trap into rm -rf of the
#      working directory). Escape: `# lint:tmp-ok` on the same line.
#  12. state dir literal: no vault-side script in claude/hooks may spell the
#      per-project state directory (a literal `.squad` on a non-comment line);
#      state paths come from STATE_DIR / path-resolve.sh --state-name. Exempt:
#      path-resolve.sh (owns the fallback). Escape for in-repo paths that are
#      not the vault: `lint:state-dir-ok` on the same line.
#  13. single vault committer (#422): only lore/hooks/lore may call
#      squad_vault_commit or run `git commit`/`git push`; squad-common.sh (the
#      library that owns squad_vault_commit) is exempt. Transitional exceptions
#      are listed in COMMITTER_ALLOWLIST below (basenames), which the
#      issues converting those writers empty. Escape:
#      `lint:committer-ok` on the same line.
#  14. first contact through lore map (#429): claude/skills/seed/SKILL.md must
#      not call `lore-map.sh set` (it calls `lore map`).
#  15. one definition of the interface-level categories (#483): they live in
#      claude/modules/readiness/agents/reader.md; claude/modules/readiness/skills/chisel/SKILL.md refers to it and
#      must not name two or more of their distinctive labels (`public API shape`,
#      `new dependency`, `behaviour between units`).
#
#  16. module boundary (ADR-0006, #530): a file under claude/modules/<name>/
#      (every extension, *.md included) references only claude/core/ and its own
#      directory. Counted: ${CLAUDE_PLUGIN_ROOT}/... , claude/... and ../ paths
#      (resolved from the file's directory). claude/evals/ is not a caller.
#  17. no ~/.claude/hooks (#530): no file under claude/, scripts/ or
#      .github/workflows/ spells ~/.claude/hooks or $HOME/.claude/hooks; the
#      plugin root is the only install. *.md files are exempt. Escape:
#      `lint:claude-hooks-ok` on the same line.
#  18. tracker reads only through verbs (ADR-0002, #538): no skill or agent file under
#      claude/modules/*/skills or claude/modules/*/agents runs `gh`, `curl`, `wget`, a
#      Jira CLI (`jira`, `acli`), or names an `mcp__` tool; the
#      core/hooks verbs are the only way to a tracker. Escape: `lint:tracker-ok` on the
#      same line. Path-qualified calls count too (`/usr/bin/gh issue`, `./curl -s`,
#      `~/bin/wget url`, `$(which gh)`, `command -v curl`), also when quoted or prefixed with a
#      variable (`"/usr/bin/gh" issue`, `"$HOME/bin/gh" issue`, `$HOME/bin/gh issue`). Prose rule: the CLI name
#      followed by a space and a word (`the gh option`) IS flagged, as it always was;
#      reword it or add the escape. A path that merely contains the name
#      (`docs/gh-notes.md`, `hooks/curl.sh`) is not a call and passes.
#  19. web tools in module agents (#562): a claude/modules/*/agents/*.md whose `tools:`
#      frontmatter (inline or list form) names WebFetch or WebSearch must carry
#      `<!-- lint:web-ok <reason> -->` (a reason with at least one letter or digit) anywhere
#      in the file.
#  20. no live reference to a moved path (#565): no tracked file spells
#      claude/skills/{forge,archy,challenge,chisel}, claude/agents/{reader,challenge}.md
#      or claude/hooks/<file that now lives in claude/core/hooks>. Scanned: claude/,
#      scripts/, docs/, .github/ and the root *.md. Excluded on purpose: JOURNAL.md and
#      CHANGELOG* (history describing the old layout is not a live reference) and this
#      script. Escape: `lint:moved-path-ok` on the same line (tests that seed a stale ref).
#  21. no reference to the removed /ready skill (#587): no file spells skills/ready,
#      ready-build.py or measure-build.py. Same scan and exclusions as check 20.
#      Escape: `lint:removed-ready-ok` on the same line (tests that seed a stale ref).
#  22. Lore is its own library (#590): no file under lore/ sources or runs a file
#      outside lore/ (a `source`/`.` or `bash` whose target names core/hooks, ../../ or a
#      squad-*.sh / worktree.sh script). Allowed: the `lore_squad_optional` calls (they do
#      nothing when the squad script is absent). Escape: `lint:lore-own-ok` on the same line.
#  23. squad prose and scripts call Lore through squad-lore (#595): no file under claude/
#      outside lore/ names a file under lore/ (`lore/hooks/`), `path-resolve.sh`,
#      `lore-core` or `squad-progress.sh`. Allowed: claude/hooks/hooks.json (the hook
#      registrations) and the worktree-orient eval, which runs the registered
#      SessionStart hook. Escape: `lint:lore-call-ok` on the same line.
#  26. legacy vault index name (#657): the upper-case spelling of the vault index file name
#      appears only in the fallback helper, the migration, CHANGELOG.md, JOURNAL.md, this
#      script and tests; everything else says index.md.
#  27. the chisel.areas fixture matches claude/core/schemas/areas.schema.json (#867).
#
# Exit code is non-zero if any check reports a violation. No external
# dependency beyond bash, grep, find, and diff — all already required by
# the rest of this repo's tooling.
#
# Usage: scripts/squad-lint.sh [--repo-root <path>]

set -uo pipefail

REPO_ROOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo-root)
      REPO_ROOT="$2"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [ -z "$REPO_ROOT" ]; then
  REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
cd "$REPO_ROOT" || { echo "Cannot cd to repo root: $REPO_ROOT" >&2; exit 2; }

VIOLATIONS=0
CHECK_NAME=""

section() {
  CHECK_NAME="$1"
  printf '\n== %s ==\n' "$1"
}

fail() {
  VIOLATIONS=$((VIOLATIONS + 1))
  printf '[FAIL] [%s] %s\n' "$CHECK_NAME" "$1"
}

ok() {
  printf '[ok] %s\n' "$1"
}

# ---------------------------------------------------------------------
# Check 1: path-resolution env fallback present (full protocol block forbidden)
# ---------------------------------------------------------------------
check_path_resolution_protocol() {
  section "1. path-resolution protocol"

  target_files=""
  if [ -d claude/skills ]; then
    target_files="$target_files $(find claude/skills -name SKILL.md)"
  fi
  if [ -d codex/skills ]; then
    target_files="$target_files $(find codex/skills -name SKILL.md)"
  fi
  if [ -d claude/agents ]; then
    target_files="$target_files $(find claude/agents -name '*.md')"
  fi
  # Module skills and agents (ADR-0006) are checked like the plugin-level ones.
  if [ -d claude/modules ]; then
    target_files="$target_files $(find claude/modules -path '*/skills/*' -name SKILL.md) $(find claude/modules -path '*/agents/*' -name '*.md')"
  fi
  if [ -d codex/agents ]; then
    target_files="$target_files $(find codex/agents -name '*.toml')"
  fi

  # A skill that is a pure delegating wrapper -- it forwards straight to
  # an agent and performs no actions of its own -- cannot run
  # path-resolve.sh and does not need to: the agent it hands off to owns
  # path resolution instead. This is detected structurally, not by
  # filename: both claude/skills/lore/SKILL.md and codex/skills/lore/SKILL.md
  # say, verbatim, that the skill "does no work itself" -- the same
  # marker phrase is what lets Ralph's own delegation notes describe it.
  # A skill that does real work (e.g. codex/skills/reven/SKILL.md, which
  # reads the diff and vault files itself, not via a Task/sub-agent
  # handoff) never carries this marker and is still checked normally.
  # This is deliberately not keyed on the claude-only `allowed-tools`
  # frontmatter field, since codex skills never declare that field at
  # all -- keying on it would silence every codex skill, not just the
  # delegating ones.
  # Stateless agents/skills (never touch the vault) opt out explicitly with
  # the marker "squad-lint: stateless" (put it in an HTML comment). A bare
  # mention of path-resolve.sh no longer passes: the file must contain an
  # actual invocation, "bash <path>/path-resolve.sh".
  hits=0
  for f in $target_files; do
    hits=$((hits + 1))
    if grep -q "squad-lint: stateless" "$f"; then
      ok "$f: explicit stateless opt-out (squad-lint: stateless) — never touches the vault, skipping"
      continue
    fi
    if grep -qi "does no work itself" "$f"; then
      ok "$f: pure delegating wrapper (explicitly does no work itself) — path resolution belongs to the agent it hands off to, skipping"
      continue
    fi
    # The protocol block moved into core/hooks/squad-env.sh (SessionStart exports
    # SQUAD_* once). A file may no longer carry the full block (run the script,
    # read the five keys from its output) and must carry the env fallback:
    # $SQUAD_PROJECT_ROOT plus "bash <path>/path-resolve.sh" for sessions
    # started without the hook (claude -p, evals).
    if grep -Eq 'Path resolution protocol|path-resolve\.sh`? ?(and read|; read)|from the `path-resolve\.sh` output' "$f"; then
      fail "$f: carries the full path-resolution protocol block — replace it with the SQUAD_* env fallback line"
    elif ! grep -q 'SQUAD_PROJECT_ROOT' "$f" || ! grep -Eq "bash [^ ]*(path-resolve\.sh|squad-lore resolve)" "$f"; then
      fail "$f: no env fallback (\$SQUAD_PROJECT_ROOT plus 'bash .../squad-lore resolve') and no 'squad-lint: stateless' marker — the path-resolution fallback line is missing"
    fi
  done

  if [ "$hits" -eq 0 ]; then
    fail "no skill or agent files found under claude/ or codex/ — check the repo layout, this check should never see zero targets"
  fi
}

# ---------------------------------------------------------------------
# Check 2: claude/codex file-set parity + semantic-drift allowlist
# ---------------------------------------------------------------------

# Reads PLATFORM_DIFFERENCES.md's "## Parity Allowlist" section and
# returns 0 (found) if the given "<kind>: <path>" pair is present.
# kind is one of: claude-only, codex-only, semantic-diff.
is_allowlisted() {
  kind="$1"
  path="$2"
  [ -f PLATFORM_DIFFERENCES.md ] || return 1
  grep -Eq "^- \`?${kind}: ${path//\//\\/}\`?( |$|\`)" PLATFORM_DIFFERENCES.md
}

check_parity() {
  section "2. claude/codex file-set parity and semantic drift"

  if [ ! -d claude ] || [ ! -d codex ]; then
    ok "one of claude/ or codex/ does not exist — parity check has no subject, skipping (see issue #118 note on dropping a distribution)"
    return
  fi

  claude_raw="$(find claude -type f | sed 's#^claude/##' | sort)"
  codex_raw="$(find codex -type f | sed 's#^codex/##' | sort)"

  # Normalize agent file extensions: agents/<name>.md and agents/<name>.toml
  # are the documented structural difference (PLATFORM_DIFFERENCES.md
  # "Agent Format" table), not a per-file allowlist matter.
  claude_norm="$(printf '%s\n' "$claude_raw" | sed -E 's#^(agents/[^/]+)\.md$#\1#')"
  codex_norm="$(printf '%s\n' "$codex_raw" | sed -E 's#^(agents/[^/]+)\.toml$#\1#')"

  only_claude="$(comm -23 <(printf '%s\n' "$claude_norm") <(printf '%s\n' "$codex_norm"))"
  only_codex="$(comm -13 <(printf '%s\n' "$claude_norm") <(printf '%s\n' "$codex_norm"))"

  if [ -n "$only_claude" ]; then
    while IFS= read -r p; do
      [ -z "$p" ] && continue
      if is_allowlisted "claude-only" "$p"; then
        ok "claude/$p has no codex counterpart (allowlisted in PLATFORM_DIFFERENCES.md)"
      else
        fail "claude/$p has no codex counterpart and is not in PLATFORM_DIFFERENCES.md's Parity Allowlist — add a codex twin or add 'claude-only: $p' to the allowlist"
      fi
    done <<EOF
$only_claude
EOF
  fi

  if [ -n "$only_codex" ]; then
    while IFS= read -r p; do
      [ -z "$p" ] && continue
      if is_allowlisted "codex-only" "$p"; then
        ok "codex/$p has no claude counterpart (allowlisted in PLATFORM_DIFFERENCES.md)"
      else
        fail "codex/$p has no claude counterpart and is not in PLATFORM_DIFFERENCES.md's Parity Allowlist — add a claude twin or add 'codex-only: $p' to the allowlist"
      fi
    done <<EOF
$only_codex
EOF
  fi
}

# ---------------------------------------------------------------------
# Check 3: chisel-config.json field cross-references
# ---------------------------------------------------------------------
check_config_field_cross_references() {
  section "3. config field cross-references"

  fields="review_label state_labels tracker"
  chisel_skill_files=""
  [ -f claude/modules/readiness/skills/chisel/SKILL.md ] && chisel_skill_files="$chisel_skill_files claude/modules/readiness/skills/chisel/SKILL.md"
  [ -f codex/skills/chisel/SKILL.md ] && chisel_skill_files="$chisel_skill_files codex/skills/chisel/SKILL.md"

  if [ -z "$chisel_skill_files" ]; then
    fail "neither claude/modules/readiness/skills/chisel/SKILL.md nor codex/skills/chisel/SKILL.md found — cannot determine which chisel-config.json fields are written"
    return
  fi

  for field in $fields; do
    written=0
    for f in $chisel_skill_files; do
      if grep -qE "\"${field}\":" "$f"; then
        written=1
      fi
    done

    # Selector-style reads: `field: value` in backticks, e.g. `tracker: github`.
    # This deliberately does not match the bare English word (e.g. "your
    # tracker manually") because it requires the literal "field:" form.
    reads="$(grep -rnE "\`${field}: " claude codex 2>/dev/null || true)"
    [ -z "$reads" ] && continue

    if [ "$written" -eq 1 ]; then
      continue
    fi

    while IFS= read -r hit; do
      [ -z "$hit" ] && continue
      loc="${hit%%:*}"
      rest="${hit#*:}"
      lineno="${rest%%:*}"
      fail "$loc:$lineno: reads config field \`${field}\` as a selector but no chisel-config.json schema in claude/modules/readiness/skills/chisel/SKILL.md or codex/skills/chisel/SKILL.md writes \`${field}\` — either the schema is missing the field or this reference should be removed"
    done <<EOF
$reads
EOF
  done
}

# ---------------------------------------------------------------------
# Check 4: dangling documentation pointers
# ---------------------------------------------------------------------
check_dangling_doc_pointers() {
  section "4. dangling documentation pointers"

  # JOURNAL.md is an append-only historical log: it narrates past states,
  # including files that were deliberately removed (e.g. the
  # claude/CLAUDE.md.example example-file removal at Iteration ~19-ish).
  # Referencing a since-removed file there in past tense is correct
  # history, not a dangling pointer — see the issue's own warning about
  # not flagging correct post-removal rationale as residue.
  scan_files="README.md PLATFORM_DIFFERENCES.md PATH_RESOLUTION.md CLAUDE.md"
  for d in claude codex; do
    [ -d "$d" ] || continue
    scan_files="$scan_files $(find "$d" -type f \( -name '*.md' -o -name '*.toml' -o -name '*.py' -o -name '*.sh' \))"
  done

  for f in $scan_files; do
    [ -f "$f" ] || continue

    # Pattern A: backtick-quoted repo-relative paths under claude/ or codex/.
    matches="$(grep -noE '\`(claude|codex)/[A-Za-z0-9_./-]+\`' "$f" || true)"
    if [ -n "$matches" ]; then
      while IFS= read -r m; do
        [ -z "$m" ] && continue
        lineno="${m%%:*}"
        raw="${m#*:}"
        path="$(printf '%s' "$raw" | tr -d '`')"
        if [ ! -e "$path" ]; then
          fail "$f:$lineno: references \`$path\`, which does not exist in this repo"
        fi
      done <<EOF
$matches
EOF
    fi

    # Pattern B: bare docs/*.md references not scoped to the vault
    # (i.e. not preceded by "<vault>/"). This repo has no docs/
    # directory, so any bare "docs/foo.md" pointer is dangling by
    # construction; "<vault>/docs/foo.md" is a vault-relative path
    # Seed/Lore create on demand and is out of scope here.
    docmatches="$(grep -noE '[^`[:space:]]*docs/[A-Za-z0-9_.-]+\.md' "$f" || true)"
    if [ -n "$docmatches" ]; then
      while IFS= read -r m; do
        [ -z "$m" ] && continue
        lineno="${m%%:*}"
        raw="${m#*:}"
        case "$raw" in
          *'<vault>'*) continue ;;
        esac
        path="$(printf '%s' "$raw" | sed -E 's#^.*(^|/)(docs/)#\2#')"
        if [ ! -e "$path" ]; then
          fail "$f:$lineno: references \"$path\", which does not exist in this repo (not vault-scoped, no <vault>/ prefix)"
        fi
      done <<EOF
$docmatches
EOF
    fi
  done
}

# Check 5: a skill that delegates must pre-approve the Agent tool (renamed
# from Task in Claude Code 2.1.63); without it the delegation prompts.
check_delegation_tool() {
  local f tools body before="$VIOLATIONS"
  section "5. delegation tool in allowed-tools"
  for f in claude/skills/*/SKILL.md claude/modules/*/skills/*/SKILL.md; do
    [ -f "$f" ] || continue
    tools="$(grep -m1 '^allowed-tools:' "$f" || true)"
    body="$(awk '/^---$/{n++; next} n>=2' "$f")"
    if grep -qE '(:|,) *Task *(,|$)' <<< "$tools"; then
      fail "$f: allowed-tools uses legacy name \"Task\"; use \"Agent\""
    fi
    if grep -qE 'Agent tool|Task tool|\(Task\)|\(Agent\)|`Task`|`Agent`|subagent|[Ss]pawn(s|ed|ing)? (Cody|Ralph)' <<< "$body"; then
      if ! grep -qE '(:|,) *Agent *(,|$)' <<< "$tools"; then
        fail "$f: body delegates to an agent but allowed-tools does not list \"Agent\""
      fi
    fi
  done
  [ "$VIOLATIONS" -eq "$before" ] && ok "delegating skills declare Agent"
}

# ---------------------------------------------------------------------
# Check 6: label (and other tracker) writes live in scripts, not prose.
# Every `gh <subcommand>` token in skill and agent prose must be a read
# form, carry <!-- lint:gh-ok --> on the same line, or match an entry in
# scripts/lint-allowlist-1b.txt. Allowlist line format:
#   <file>|<regex matched against "gh <rest of line>">|retires: <batch>|<YYYY-MM-DD>
# The regex field must not contain '|'. A line lacking the retires tag or
# the date is itself a violation. Tokens whose first word is not lowercase
# ("gh CLI", "gh is") are prose, not commands, and are ignored.
# ---------------------------------------------------------------------
GH_READ_RE='^(issue (view|list)|pr (view|list|checks|diff)|project view|repo view|auth status|stack init|--version)([^[:alnum:]-]|$)'
GH_CMD_RE='^(issue|pr|project|repo|label|api|auth|stack|release|run|workflow|secret|variable|gist|search|ruleset|cache|codespace|extension|alias|config|browse|status|--[a-z]+)([^[:alnum:]-]|$)'
GH_TOKEN_RE='(^|[^[:alnum:]_/.-])gh +([a-z-].*)'

check_gh_write_ban() {
  local before="$VIOLATIONS" allow=scripts/lint-allowlist-1b.txt
  local f line n rest cmd hit afile are a_rest i start hasmut infence
  local lines=() mut=() a_files=() a_res=()
  section "6. gh write ban in skills and agents"

  if [ -f "$allow" ]; then
    n=0
    while IFS= read -r line || [ -n "$line" ]; do
      n=$((n + 1))
      case "$line" in ''|'#'*) continue ;; esac
      afile="${line%%|*}"; a_rest="${line#*|}"
      are="${a_rest%%|*}"; a_rest="${a_rest#*|}"
      if [ "$a_rest" = "$line" ] || ! grep -Eq '^retires: *[A-Za-z0-9][A-Za-z0-9._-]*\|[0-9]{4}-[0-9]{2}-[0-9]{2}$' <<< "$a_rest"; then
        fail "$allow:$n: entry lacks 'retires: <batch>' tag and/or date -- want <file>|<regex>|retires: <batch>|<YYYY-MM-DD>"
        continue
      fi
      a_files[${#a_files[@]}]="$afile"
      a_res[${#a_res[@]}]="$are"
    done < "$allow"
  fi

  local targets
  targets="$( { find claude/skills claude/modules -path '*/skills/*' -type f -name '*.md' 2>/dev/null; find claude/agents claude/modules/*/agents -maxdepth 1 -type f -name '*.md' 2>/dev/null; } | sort)"
  for f in $targets; do
    lines=(); mut=()
    while IFS= read -r line || [ -n "$line" ]; do lines[${#lines[@]}]="$line"; done < "$f"
    # Flag every line of a fenced block that contains the word "mutation".
    infence=0; start=0; hasmut=0
    for ((i = 0; i < ${#lines[@]}; i++)); do
      mut[$i]=0
      case "${lines[$i]}" in
        *'```'*)
          if [ "$infence" -eq 0 ]; then
            infence=1; start=$i; hasmut=0
          else
            infence=0
            if [ "$hasmut" -eq 1 ]; then
              for ((n = start; n <= i; n++)); do mut[$n]=1; done
            fi
          fi ;;
        *mutation*) [ "$infence" -eq 1 ] && hasmut=1 ;;
      esac
    done
    for ((i = 0; i < ${#lines[@]}; i++)); do
      line="${lines[$i]}"
      case "$line" in *'<!-- lint:gh-ok -->'*) continue ;; esac
      rest="$line"
      while [[ "$rest" =~ $GH_TOKEN_RE ]]; do
        rest="${BASH_REMATCH[2]}"
        [[ "$rest" =~ $GH_CMD_RE ]] || continue   # prose ("gh and", "gh preflight")
        if [[ "$rest" =~ $GH_READ_RE ]]; then continue; fi
        case "$rest" in
          'api graphql'*)
            case "$line" in
              *mutation*) ;;
              *) [ "${mut[$i]}" -eq 0 ] && continue ;;
            esac ;;
          api*'-X GET'*) continue ;;
        esac
        hit=0
        for ((n = 0; n < ${#a_files[@]}; n++)); do
          [ "${a_files[$n]}" = "$f" ] || continue
          if grep -Eq -- "${a_res[$n]}" <<< "gh $rest"; then hit=1; break; fi
        done
        [ "$hit" -eq 1 ] && continue
        cmd="$(printf '%s' "$rest" | cut -c1-50)"
        fail "$f:$((i + 1)): 'gh $cmd' is not a read form, not in $allow, and the line lacks <!-- lint:gh-ok --> -- route writes through a script"
      done
    done
  done
  [ "$VIOLATIONS" -eq "$before" ] && ok "every gh token in skills/agents is a read, lint:gh-ok, or allowlisted"
}

# ---------------------------------------------------------------------
# Check 7: LABEL_STATE_MACHINE.md rows <-> scripts/test-squad-labels.sh.
# Table rows start "| <id> |" (id = L<n> or D); the "Performed by" cell is $5 (the 4th
# visible cell, because of the leading empty field). Tests are `check "<id> ..."` / `check "D-..."` lines.
# ---------------------------------------------------------------------
check_label_doc_tests() {
  local before="$VIOLATIONS" doc=LABEL_STATE_MACHINE.md tf=scripts/test-squad-labels.sh
  local row id by rows tests t
  section "7. label doc rows tied to tests"
  if [ ! -f "$doc" ] || [ ! -f "$tf" ]; then
    fail "$doc or $tf missing -- cannot tie label rows to tests"
    return
  fi
  rows="$(awk -F'|' '/^\| *(L[0-9]+|D) *\|/ {
    id=$2; by=$5; gsub(/^ +| +$/, "", id)
    if (by ~ /squad-labels\.sh/) print id }' "$doc")"
  tests="$(grep -oE 'check "(L[0-9]+ |D-)' "$tf" | sed -E 's/^check "//; s/ $//; s/^D-$/D/' | sort -u)"
  for id in $rows; do
    grep -qx "$id" <<< "$tests" \
      || fail "$doc: script-performed row $id has no test named \"$id ...\" (or \"D-...\") in $tf"
  done
  for t in $tests; do
    grep -qx "$t" <<< "$rows" \
      || fail "$tf: test id $t has no script-performed row in $doc"
  done
  # Rows that are not script-performed but name their test file: `tested in scripts/<file>`.
  while read -r id t; do
    [ -n "$id" ] || continue
    if [ ! -f "$t" ] || ! grep -q "check \"$id " "$t"; then
      fail "$doc: row $id names $t but it has no test named \"$id ...\""
    fi
  done < <(awk -F'|' '/^\| *L[0-9]+ *\|/ {
    id=$2; by=$5; gsub(/^ +| +$/, "", id)
    if (match(by, /tested in `scripts\/[A-Za-z0-9_.-]+`/)) {
      f=substr(by, RSTART+11, RLENGTH-12); print id, f } }' "$doc")
  [ "$VIOLATIONS" -eq "$before" ] && ok "every script-performed label row has tests and vice versa"
}

# ---------------------------------------------------------------------
# Check 8: every ${CLAUDE_PLUGIN_ROOT}/hooks/<x>.sh referenced by a skill or
# agent ships as claude/hooks/<x>.sh; the copy-install path is gone.
# ---------------------------------------------------------------------
check_hook_refs_exist() {
  local before="$VIOLATIONS" f ref rel
  section "8. referenced hooks exist"
  while IFS= read -r f; do
    for ref in $(grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/(core/|modules/[a-z]+/)?hooks/[A-Za-z0-9_.-]+\.(sh|py)' "$f" | sort -u); do
      rel="${ref#\$\{CLAUDE_PLUGIN_ROOT\}/}"
      [ -f "claude/$rel" ] || fail "$f references $ref but claude/$rel does not exist"
    done
    if grep -qE '~/\.claude/hooks/' "$f"; then
      fail "$f references ~/.claude/hooks/; use \${CLAUDE_PLUGIN_ROOT}/hooks/ (the plugin root)"
    fi
  done < <(find claude/skills claude/modules -type f -name '*.md' 2>/dev/null; find claude/agents -maxdepth 1 -type f -name '*.md' 2>/dev/null)
  [ "$VIOLATIONS" -eq "$before" ] && ok "every referenced hook script ships under claude/"
}

# ---------------------------------------------------------------------
# Check 9: plugin layout. The manifest names the plugin, hooks.json only
# registers scripts that ship, and no agent uses frontmatter keys that plugin
# subagents silently ignore.
# ---------------------------------------------------------------------
check_plugin_layout() {
  local before="$VIOLATIONS" f key cmd script
  section "9. plugin layout"
  if [ ! -f claude/.claude-plugin/plugin.json ]; then
    fail "claude/.claude-plugin/plugin.json is missing"
  else
    for key in name version description; do
      grep -qE "\"$key\"[[:space:]]*:[[:space:]]*\"[^\"]+\"" claude/.claude-plugin/plugin.json \
        || fail "claude/.claude-plugin/plugin.json has no \"$key\" string"
    done
  fi
  if [ ! -f claude/hooks/hooks.json ]; then
    fail "claude/hooks/hooks.json is missing"
  else
    for script in $(grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/(core/)?hooks/[A-Za-z0-9_.-]+' claude/hooks/hooks.json | sort -u); do
      [ -f "claude/${script#\$\{CLAUDE_PLUGIN_ROOT\}/}" ] || fail "claude/hooks/hooks.json registers $script but claude/${script#\$\{CLAUDE_PLUGIN_ROOT\}/} does not exist"
    done
    # Lore is its own plugin (#596): agent-squad registers no Lore hook; lore/hooks/hooks.json does.
    grep -q 'lore-' claude/hooks/hooks.json && fail "claude/hooks/hooks.json registers a Lore hook; lore/hooks/hooks.json owns them (#596)"
    grep -q 'cody-checkpoint.sh' claude/hooks/hooks.json || fail "claude/hooks/hooks.json does not register cody-checkpoint.sh"
  fi
  # The lore plugin (#596): manifest, marketplace entries, dependency and hook registrations.
  if [ ! -f lore/.claude-plugin/plugin.json ]; then
    fail "lore/.claude-plugin/plugin.json is missing"
  else
    for key in name version description; do
      grep -qE "\"$key\"[[:space:]]*:[[:space:]]*\"[^\"]+\"" lore/.claude-plugin/plugin.json \
        || fail "lore/.claude-plugin/plugin.json has no \"$key\" string"
    done
  fi
  if [ ! -f lore/hooks/hooks.json ]; then
    fail "lore/hooks/hooks.json is missing"
  else
    for script in $(grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/hooks/[A-Za-z0-9_.-]+' lore/hooks/hooks.json | sort -u); do
      [ -f "lore/${script#\$\{CLAUDE_PLUGIN_ROOT\}/}" ] || fail "lore/hooks/hooks.json registers $script but lore/${script#\$\{CLAUDE_PLUGIN_ROOT\}/} does not exist"
    done
    for script in lore-orient.sh lore-nudge.sh lore-checkpoint.sh; do
      grep -q "$script" lore/hooks/hooks.json || fail "lore/hooks/hooks.json does not register $script"
    done
  fi
  if [ -f .claude-plugin/marketplace.json ]; then
    grep -q '"source"[[:space:]]*:[[:space:]]*"./claude"' .claude-plugin/marketplace.json || fail ".claude-plugin/marketplace.json does not list agent-squad (source ./claude)"
    grep -q '"source"[[:space:]]*:[[:space:]]*"./lore"' .claude-plugin/marketplace.json || fail ".claude-plugin/marketplace.json does not list lore (source ./lore)"
  fi
  grep -qE '"name"[[:space:]]*:[[:space:]]*"lore"[^}]*"version"[[:space:]]*:[[:space:]]*"\^1"' claude/.claude-plugin/plugin.json \
    || fail "claude/.claude-plugin/plugin.json does not declare the dependency {\"name\": \"lore\", \"version\": \"^1\"}"
  while IFS= read -r f; do
    # Frontmatter only: lines between the first two '---'.
    for key in hooks mcpServers permissionMode initialPrompt; do
      if awk -v k="$key" 'NR==1&&$0!="---"{exit} /^---$/{n++; if(n==2)exit; next} n==1 && $0 ~ "^"k":"{found=1} END{exit !found}' "$f"; then
        fail "$f sets frontmatter key '$key', which plugin subagents ignore"
      fi
    done
  done < <(find claude/agents claude/modules/*/agents -maxdepth 1 -type f -name '*.md' 2>/dev/null)
  [ "$VIOLATIONS" -eq "$before" ] && ok "plugin manifest, hooks.json and agent frontmatter are consistent"
}

# ---------------------------------------------------------------------
# Check 10: Reven's description-drift block is mandatory and Ralph applies it
# ---------------------------------------------------------------------
check_description_drift() {
  local before="$VIOLATIONS" r=claude/agents/reven.md k=claude/skills/ralph/SKILL.md
  section "10. description drift section"
  if [ ! -f "$r" ]; then
    fail "$r is missing"
  else
    grep -q '^## Description drift$' "$r" || fail "$r has no '## Description drift' section"
    # Present in the output template (a fenced line) and in the grammar section.
    [ "$(grep -c '^## Description drift' "$r")" -ge 2 ] || fail "$r must carry the section in both its output template and its grammar"
    grep -q -- '- none: ' "$r" || fail "$r does not define the '- none: <reason>' form"
    grep -q -- '- line: ' "$r" && grep -q -- '- add: ' "$r" || fail "$r does not define the line/to and add items"
  fi
  if [ ! -f "$k" ]; then
    fail "$k is missing"
  else
    grep -q 'hooks/squad-pr-desc.sh' "$k" || fail "$k does not apply the block through squad-pr-desc.sh"
  fi
  [ "$VIOLATIONS" -eq "$before" ] && ok "Reven requires the description-drift section; Ralph applies it via squad-pr-desc.sh"
}

# ---------------------------------------------------------------------
# Check 11: test scripts create their scratch root through the safe helper
# ---------------------------------------------------------------------
check_safe_test_tmproot() {
  local before="$VIOLATIONS" f n line
  section "11. safe test tmp root"
  if [ ! -f scripts/lib/test-tmp.sh ]; then
    fail "scripts/lib/test-tmp.sh is missing"
  fi
  for f in scripts/test-*.sh lore/scripts/test-*.sh; do
    [ -f "$f" ] || continue
    while IFS= read -r n; do
      line="$(sed -n "${n}p" "$f")"
      case "$line" in *"lint:tmp-ok"*) continue ;; esac
      fail "$f:$n creates a temp dir outside scripts/lib/test-tmp.sh (use test_tmp_init): $line"
    done < <(grep -nE '^[^#]*(\$\(|`)[[:space:]]*mktemp([[:space:]]|\))' "$f" | grep -vE 'mktemp[^)]*"\$\{?(TMPROOT|TMP|tmp)\}?/' | cut -d: -f1)
    while IFS= read -r n; do
      line="$(sed -n "${n}p" "$f")"
      case "$line" in *"lint:tmp-ok"*) continue ;; esac
      fail "$f:$n installs a raw rm -rf trap (use test_tmp_init, whose trap is guarded): $line"
    done < <(grep -nE "^[^#]*trap '[^']*rm -rf" "$f" | cut -d: -f1)
  done
  [ "$VIOLATIONS" -eq "$before" ] && ok "every test script uses the guarded temp root helper"
}

check_state_dir_literal() {
  local before="$VIOLATIONS" f hit
  section "12. no literal state directory in vault-side scripts"
  while IFS= read -r f; do
    [ "${f##*/}" = path-resolve.sh ] && continue
    hit="$(grep -nF '.squad' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -vF 'lint:state-dir-ok')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: literal .squad; build the path from STATE_DIR (${line#*:})"
    done <<EOF2
$hit
EOF2
  done < <(find claude/hooks claude/core/hooks -maxdepth 1 -type f \( -name '*.sh' -o -name '*.py' \) 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "no vault-side script spells the state directory"
}

# Empty since #424: every writer commits through lore/hooks/lore.
COMMITTER_ALLOWLIST=""

check_single_committer() {
  local before="$VIOLATIONS" f base hit line allow
  section "13. single vault committer"
  allow="$(printf '%s\n' $COMMITTER_ALLOWLIST)"
  while IFS= read -r f; do
    base="${f##*/}"
    case "$base" in lore|lore-core|squad-common.sh) continue ;; esac
    grep -qxF "$base" <<< "$allow" && continue
    hit="$(grep -nE 'squad_vault_commit|(^|[^[:alnum:]_-])git([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?)*[[:space:]]+(commit|push)([[:space:]]|$)' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -vF 'lint:committer-ok')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: commits to the vault outside lore/hooks/lore (use lore commit) (${line#*:})"
    done <<EOF2
$hit
EOF2
  done < <(find claude/hooks claude/core/hooks claude/modules -type f 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "only lore/hooks/lore and lore/hooks/lore-core commit to the vault"
}

check_seed_uses_lore_map() {
  local before="$VIOLATIONS"
  section "14. seed maps through lore map"
  if grep -n 'lore-map\.sh set' claude/skills/seed/SKILL.md >/dev/null 2>&1; then
    fail "claude/skills/seed/SKILL.md calls lore-map.sh set (call lore map)"
  fi
  [ "$VIOLATIONS" -eq "$before" ] && ok "seed has no lore-map.sh set call"
}

check_chisel_categories() {
  local before="$VIOLATIONS" f=claude/modules/readiness/skills/chisel/SKILL.md n=0 p
  section "15. interface-level categories defined once"
  if [ -f "$f" ]; then
    for p in 'public API shape' 'new dependency' 'behaviour between units'; do
      grep -qi "$p" "$f" && n=$((n+1))
    done
    [ "$n" -ge 2 ] && fail "$f restates the interface-level categories; refer to claude/modules/readiness/agents/reader.md instead"
  fi
  [ "$VIOLATIONS" -eq "$before" ] && ok "chisel refers to reader.md for the categories"
}

# ---------------------------------------------------------------------
# Check 16: module boundary (ADR-0006). Files under every claude/modules/<name>/
# reference only claude/core/ and the module's own directory.
# ---------------------------------------------------------------------
# normpath <path>: collapse . and .. segments (the path is relative to the repo root).
normpath() {
  printf '%s\n' "$1" | awk -F/ '{
    n = 0
    for (i = 1; i <= NF; i++) {
      if ($i == "" || $i == ".") continue
      if ($i == "..") { if (n > 0) n--; else out[++n] = ".."; continue }
      out[++n] = $i
    }
    r = ""; for (i = 1; i <= n; i++) r = r (i > 1 ? "/" : "") out[i]
    print r }'
}

check_module_boundary() {
  local before="$VIOLATIONS" mod f dir ref rel target
  section "16. module boundary"
  MODULE_DIRS="$(find claude/modules -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tr '\n' ' ')"
  for mod in $MODULE_DIRS; do
    [ -d "$mod" ] || continue
    while IFS= read -r f; do
      grep -qI . "$f" 2>/dev/null || continue
      dir="${f%/*}"
      # ${CLAUDE_PLUGIN_ROOT}/<path>: relative to claude/.
      for ref in $(grep -oE '\$\{?CLAUDE_PLUGIN_ROOT\}?/[A-Za-z0-9_][A-Za-z0-9_./-]*' "$f" | sort -u); do
        target="claude/${ref#*CLAUDE_PLUGIN_ROOT*/}"
        case "$target/" in claude/core/*|"$mod"/*) ;; *) fail "$f references $ref, outside claude/core/ and $mod/" ;; esac
      done
      # claude/<path> (repo path), not part of a longer path or a dot-directory.
      for ref in $(grep -oE '(^|[^A-Za-z0-9_.~/$-])claude/[A-Za-z0-9_][A-Za-z0-9_./-]*' "$f" | sed -E 's/^[^c]*//' | sort -u); do
        target="${ref%/}"
        case "$target/" in claude/core/*|"$mod"/*) ;; *) fail "$f references $ref, outside claude/core/ and $mod/" ;; esac
      done
      # ../ references, resolved from the file's directory.
      for ref in $(grep -oE '(\.\./)+[A-Za-z0-9_][A-Za-z0-9_./-]*' "$f" | sort -u); do
        target="$(normpath "$dir/$ref")"
        case "$target/" in claude/core/*|"$mod"/*) ;; *) fail "$f references $ref ($target), outside claude/core/ and $mod/" ;; esac
      done
    done < <(find "$mod" -type f 2>/dev/null | sort)
  done
  [ "$VIOLATIONS" -eq "$before" ] && ok "modules reference only claude/core/ and themselves"
}

# ---------------------------------------------------------------------
# Check 17: no ~/.claude/hooks or $HOME/.claude/hooks outside *.md.
# ---------------------------------------------------------------------
check_no_home_hooks() {
  local before="$VIOLATIONS" f hit line
  section "17. no ~/.claude/hooks reference"
  while IFS= read -r f; do
    [ "$f" = scripts/squad-lint.sh ] && continue
    hit="$(grep -nE '(~|\$HOME|\$\{HOME\})/\.claude/hooks' "$f" 2>/dev/null | grep -vF 'lint:claude-hooks-ok')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: references ~/.claude/hooks; use the plugin root (\${CLAUDE_PLUGIN_ROOT}/core/hooks/) or the script's own directory"
    done <<EOF2
$hit
EOF2
  done < <(find claude scripts .github/workflows -type f ! -name '*.md' 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "no script references ~/.claude/hooks"
}

# ---------------------------------------------------------------------
# Check 18: tracker reads only through verbs (ADR-0002). Stricter than check 6: not
# even a read form of gh is allowed in module skills and agents.
# ---------------------------------------------------------------------
# gh, curl and wget anywhere; a Jira CLI only at a command position (prose says `--tracker jira --site`).
TRACKER_CMD_RE='(^|[^[:alnum:]_/.-])(gh|curl|wget) +[A-Za-z-]|(^|[[:space:]`;|&(=])((/|~/|\./|\.\./)[[:alnum:]_./-]*/|\./)?(gh|curl|wget) +[A-Za-z-]|(which|command +-v|type) +(gh|curl|wget)([^[:alnum:]_.-]|$)|(^|[`;|&(]|\$\() *(jira|acli) +[A-Za-z-]'
# Quoted or variable-prefixed paths (#563): `"/usr/bin/gh" issue`, `"$HOME/bin/gh" issue`, `$HOME/bin/gh issue`.
TRACKER_Q='["'"'"']'
TRACKER_PATH_RE="(^|[[:space:]\`;|&(=])${TRACKER_Q}?(\\$\\{?[A-Za-z_][A-Za-z_0-9]*\\}?|~)?(/[[:alnum:]_.-]+)*/(gh|curl|wget)${TRACKER_Q}? +[A-Za-z-]"
TRACKER_CMD_RE="$TRACKER_CMD_RE|$TRACKER_PATH_RE"
check_tracker_verbs_only() {
  local before="$VIOLATIONS" f hit line
  section "18. tracker access only through core/hooks verbs"
  while IFS= read -r f; do
    hit="$(grep -nE "$TRACKER_CMD_RE|mcp__" "$f" 2>/dev/null | grep -vF 'lint:tracker-ok')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: names a tracker CLI or MCP tool (gh, curl, wget, jira, acli, mcp__); tracker access goes only through the claude/core/hooks verbs"
    done <<EOF3
$hit
EOF3
  done < <({ find claude/modules -path '*/skills/*' -type f -name '*.md'; find claude/modules -path '*/agents/*' -type f -name '*.md'; } 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "module skills and agents reach a tracker only through core/hooks verbs"
}

# ---------------------------------------------------------------------
# Check 19: web tools in module agents need an explicit, reasoned marker.
# ---------------------------------------------------------------------
check_module_agent_web_tools() {
  local before="$VIOLATIONS" f tools
  section "19. module agents: web tools need lint:web-ok"
  while IFS= read -r f; do
    # the `tools:` value (inline, or the following `- item` lines) inside the frontmatter
    tools="$(awk '
      NR==1 && $0!="---" {exit}
      NR>1 && $0=="---" {exit}
      /^tools:/ {t=1; print; next}
      t && /^[[:space:]]*-/ {print; next}
      {t=0}' "$f")"
    grep -qE 'WebFetch|WebSearch' <<< "$tools" || continue
    grep -qE '<!-- *lint:web-ok +[^>]*[[:alnum:]][^>]*-->' "$f" && continue
    fail "$f: tools: lists WebFetch or WebSearch without <!-- lint:web-ok <reason> --> (a reason is required)"
  done < <(find claude/modules -path '*/agents/*' -type f -name '*.md' 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "module agents list web tools only with a lint:web-ok reason"
}

# ---------------------------------------------------------------------
# Check 20: no live reference to a path the module split moved (#565).
# The moved hook names are derived: a file in claude/core/hooks that claude/hooks no
# longer has. JOURNAL.md and CHANGELOG* describe the old layout as history: excluded.
# ---------------------------------------------------------------------
check_no_moved_path_refs() {
  local before="$VIOLATIONS" f hit line moved lmoved re
  section "20. no live reference to a moved path"
  moved="$(for f in claude/core/hooks/*; do b="${f##*/}"; [ -e "claude/hooks/$b" ] || printf '%s|' "$b"; done)"
  # #590: names Lore took into lore/hooks that claude/hooks no longer has (the `lore` dispatcher name stays: it is also the shim name).
  moved="${moved%|}"
  lmoved="$(for f in lore/hooks/*; do b="${f##*/}"; [ -f "$f" ] && [ "$b" != lore ] && [ ! -e "claude/hooks/$b" ] && printf '%s|' "$b"; done)"
  lmoved="${lmoved%|}"
  re='(^|[^[:alnum:]_.-])claude/(skills/(forge|archy|challenge|chisel)|agents/(reader|challenge)\.md)'
  [ -n "$moved" ] && re="$re|(^|[^[:alnum:]_.-])claude/hooks/($moved)([^[:alnum:]_.-]|\$)"
  [ -n "$lmoved" ] && re="$re|(^|[^[:alnum:]_.-])(claude/hooks|\\\$\{?CLAUDE_PLUGIN_ROOT\}?/hooks|<plugin root>/hooks)/($lmoved)([^[:alnum:]_.-]|\$)"
  while IFS= read -r f; do
    case "$f" in scripts/squad-lint.sh|JOURNAL.md|CHANGELOG*|./JOURNAL.md|./CHANGELOG*) continue ;; esac
    hit="$(grep -nE "$re" "$f" 2>/dev/null | grep -vF 'lint:moved-path-ok')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: references a path moved by the module split (#529); use claude/modules/readiness/... or claude/core/hooks/..."
    done <<EOF4
$hit
EOF4
  done < <({ find claude scripts docs .github -type f 2>/dev/null; find . -maxdepth 1 -type f -name '*.md' 2>/dev/null | sed 's#^\./##'; } | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "no file references a moved path"
}

# ---------------------------------------------------------------------
# Check 21: no reference to the removed /ready skill and its builders (#587).
# ---------------------------------------------------------------------
check_no_removed_ready_refs() {
  local before="$VIOLATIONS" f hit line re
  section "21. no reference to the removed /ready skill"
  re='(^|[^[:alnum:]_.-])(skills/ready([^[:alnum:]_.-]|$)|ready-build\.py|measure-build\.py)'
  while IFS= read -r f; do
    case "$f" in scripts/squad-lint.sh|JOURNAL.md|CHANGELOG*|./JOURNAL.md|./CHANGELOG*) continue ;; esac
    hit="$(grep -nE "$re" "$f" 2>/dev/null | grep -vF 'lint:removed-ready-ok')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: references the removed /ready skill (#587): skills/ready, ready-build.py or measure-build.py"
    done <<EOF5
$hit
EOF5
  done < <({ find claude scripts docs .github -type f 2>/dev/null; find . -maxdepth 1 -type f -name '*.md' 2>/dev/null | sed 's#^\./##'; } | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "no file references the removed /ready skill"
}

# ---------------------------------------------------------------------
# Check 22: lore/ sources or runs nothing outside lore/ (#590).
# ---------------------------------------------------------------------
check_lore_own_library() {
  local before="$VIOLATIONS" f hit re line
  section "22. Lore does not depend on squad files"
  re='(^|[;&|(`[:space:]])(source|\.|bash|sh|exec)[[:space:]]+[^#]*(core/hooks|\.\./\.\./|squad-[a-z-]+\.sh|worktree\.sh)'
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    hit="$(grep -nE "$re" "$f" 2>/dev/null | grep -v 'lore_squad_optional' | grep -vF 'lint:lore-own-ok' | grep -vE '^[0-9]+:[[:space:]]*#')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: Lore file sources or runs a file outside lore/ (#590)"
    done <<EOF6
$hit
EOF6
  done < <(find lore -type f -not -path "lore/scripts/*" 2>/dev/null | sort) # tests under lore/scripts/ are repo tooling, not shipped Lore code
  [ "$VIOLATIONS" -eq "$before" ] && ok "no lore file depends on a file outside lore"
}

# ---------------------------------------------------------------------
# Check 23: squad files reach Lore only through squad-lore (#595).
# ---------------------------------------------------------------------
check_lore_through_squad_lore() {
  local before="$VIOLATIONS" f hit line
  section "23. squad files call Lore through squad-lore"
  while IFS= read -r f; do
    case "$f" in
      lore/*|claude/hooks/hooks.json|claude/evals/worktree-orient/*) continue ;;
    esac
    [ -f "$f" ] || continue
    hit="$(grep -nE 'lore/hooks/|path-resolve\.sh|lore-core|squad-progress\.sh' "$f" 2>/dev/null | grep -vF 'lint:lore-call-ok')"
    [ -n "$hit" ] && while IFS= read -r line; do
      fail "$f:${line%%:*}: names a Lore file or a removed forwarder (#595): call squad-lore / squad-run.sh instead"
    done <<EOF7
$hit
EOF7
  done < <(find claude -type f 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "no claude file outside lore names a Lore file"
}


# ---------------------------------------------------------------------
# Check 24: every scripts/test-*.sh runs in a workflow (#647).
# A test script no workflow step runs gives no CI protection, and one that runs twice
# wastes time (#893). Either wire it
# (hook-tests.yml / squad-lint.yml, or a shard of scripts/ci-shards.txt) or list it in
# scripts/lint-allowlist-unwired-tests.txt as `<script> <reason>`.
# Skipped when the tree has no .github/workflows (lint fixtures).
# ---------------------------------------------------------------------
check_tests_wired() {
  local before="$VIOLATIONS" f b esc in_shard in_step allow="scripts/lint-allowlist-unwired-tests.txt"
  local shards="scripts/ci-shards.txt" n
  section "24. every scripts/test-*.sh is run by a workflow step or allowlisted"
  if [ ! -d .github/workflows ]; then
    ok "no .github/workflows in this tree; check skipped"
    return 0
  fi
  # Sharded CI (#737): scripts/ci-shards.txt lists `<shard> <path>`; a script
  # must be on exactly one shard, and a listed path must exist.
  if [ -f "$shards" ]; then
    while IFS= read -r f; do
      n="$(grep -vE '^[[:space:]]*(#|$)' "$shards" | awk -v p="$f" '$2 == p' | wc -l | tr -d ' ')"
      [ "$n" -gt 1 ] && fail "$f: listed $n times in $shards (must be on exactly one shard)"
    done < <(grep -vE '^[[:space:]]*(#|$)' "$shards" | awk '{print $2}' | sort -u)
    while IFS= read -r f; do
      [ -f "$f" ] || fail "$f: listed in $shards but the file does not exist"
    done < <(grep -vE '^[[:space:]]*(#|$)' "$shards" | awk '{print $2}' | sort -u)
  fi
  while IFS= read -r f; do
    b="${f##*/}"; in_shard=0; in_step=0
    if [ -f "$shards" ] && grep -vE '^[[:space:]]*(#|$)' "$shards" | awk -v p="$f" '$2 == p {found=1} END {exit !found}'; then in_shard=1; fi
    esc="$(printf '%s' "$b" | sed 's/[][\.*^$+?(){}|/]/\\&/g')"
    # Run, not mention: a comment line or a bare `paths:` list entry does not count.
    grep -rhE -- "scripts/$esc([^A-Za-z0-9_.-]|$)" .github/workflows 2>/dev/null \
      | grep -vE '^[[:space:]]*(-[[:space:]]+)?#|^[[:space:]]*-[[:space:]]+["'"'"']?(lore/)?scripts/' \
      | grep . >/dev/null && in_step=1
    [ "$in_shard$in_step" = 11 ] && fail "$f: on a shard of $shards and also run by a workflow step (it must run once)"
    [ "$in_shard$in_step" = 00 ] || continue
    if [ -f "$allow" ] && grep -qE "^$esc[[:space:]]+[^[:space:]#]" "$allow"; then continue; fi
    fail "$f: named in no workflow and not in $allow (wire it in hook-tests.yml/squad-lint.yml, or allowlist it with a reason)"
  done < <(find scripts lore/scripts -maxdepth 1 -type f -name 'test-*.sh' 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "every scripts/test-*.sh is wired or allowlisted"
}

# ---------------------------------------------------------------------
# Check 25: lore/hooks names no agent-squad concept (#740).
# Lore is a separate plugin; its hooks carry no squad file or agent names.
# ---------------------------------------------------------------------
check_lore_hooks_ban_list() {
  local before="$VIOLATIONS" f hit
  section "25. lore/hooks names no ralph-run, cody, forge, chisel, archy, squad-incidents or squad-session"
  while IFS= read -r f; do
    hit="$(grep -inE 'ralph-run|cody|forge|chisel|archy|squad-incidents|squad-session' "$f" 2>/dev/null | head -n 1)"
    [ -n "$hit" ] && fail "$f: names a squad concept (${hit%%:*}: move it to agent-squad or use a generic term)"
  done < <(find lore/hooks -type f 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "no file under lore/hooks names a squad concept"
}


# 26. The legacy upper-case vault index name stays inside the fallback helper, the migration, the
# changelog/journal, the lint itself and tests (#657): everything else says index.md.
check_legacy_index_literal() {
  local before="$VIOLATIONS" f lit
  lit="INDEX"".md"
  section "26. no legacy $lit literal outside the fallback helper, the migration, CHANGELOG.md and tests"
  while IFS= read -r f; do
    f="${f#./}"
    case "$f" in
      lore/hooks/lore-common.sh|lore/hooks/lore|CHANGELOG.md|JOURNAL.md|scripts/squad-lint.sh) continue ;;
      lore/scripts/test-*|scripts/test-*) continue ;;
    esac
    fail "$f: holds the legacy $lit literal (use index.md, or lore_index_path for the fallback)"
  done < <(grep -rIlF --exclude-dir=.git --exclude-dir=.claude --exclude-dir=node_modules -e "$lit" . 2>/dev/null | sort)
  [ "$VIOLATIONS" -eq "$before" ] && ok "no legacy $lit literal outside the allowlist"
}

# 27. The areas fixture config matches claude/core/schemas/areas.schema.json (#867).
check_areas_fixture_schema() {
  local before="$VIOLATIONS" fx="scripts/fixtures/areas/config-13.json" sc="claude/core/schemas/areas.schema.json" t
  section "27. the chisel.areas fixture config matches areas.schema.json"
  if [ ! -f "$fx" ]; then
    ok "no areas fixture in this tree; check skipped"
    return 0
  elif [ ! -f "$sc" ]; then
    fail "$sc: missing (the fixture $fx exists)"
  else
    t="$(mktemp)" || { fail "mktemp failed"; return 0; }
    if python3 -I -c 'import json,sys; json.dump(json.load(open(sys.argv[1]))["chisel"]["areas"], open(sys.argv[2],"w"))' "$fx" "$t" 2>/dev/null; then
      python3 -I claude/core/hooks/squad-validate.py --schema areas --file "$t" >/dev/null 2>&1 \
        || fail "$fx: chisel.areas does not match $sc"
    else
      fail "$fx: no chisel.areas block to validate"
    fi
    rm -f "$t"
  fi
  [ "$VIOLATIONS" -eq "$before" ] && ok "the areas fixture matches areas.schema.json"
}

check_path_resolution_protocol
check_parity
check_config_field_cross_references
check_dangling_doc_pointers
check_delegation_tool
check_gh_write_ban
check_label_doc_tests
check_hook_refs_exist
check_plugin_layout
check_description_drift
check_safe_test_tmproot
check_state_dir_literal
check_single_committer
check_seed_uses_lore_map
check_chisel_categories
check_module_boundary
check_no_home_hooks
check_tracker_verbs_only
check_module_agent_web_tools
check_no_moved_path_refs
check_no_removed_ready_refs
check_lore_own_library
check_lore_through_squad_lore
check_tests_wired
check_lore_hooks_ban_list
check_legacy_index_literal
check_areas_fixture_schema

printf '\n== summary ==\n'
if [ "$VIOLATIONS" -gt 0 ]; then
  printf '%d violation(s) found.\n' "$VIOLATIONS"
  exit 1
fi
printf 'No violations found.\n'
exit 0
