# Prompt-audit module contract

Schema version: 0 (unstable). The module and the rest of the plugin meet only through this contract and
through `claude/core/` (ADR-0006). A module references only `claude/core/` and its own directory;
`scripts/squad-lint.sh` enforces it.

## Consumes

- `plugin.json` of the plugin under audit, and the frontmatter and body of its skill and agent files.
- `claude/core/prompt-budget.json`: listing cap, characters per token, budgets.

## Produces

- Load classes and token estimates per prompt file (`hooks/prompt-audit.py load`).

## Layout

- `skills/`, `agents/`: owned by later issues; empty here.
- `hooks/prompt-audit.py`: one script with verbs (`load` now; `dups`, `report`, `instr`, `protect`,
  `judge-parse`, `fix-gate`, `budget` later).
- `load-classes.json`: class weights, Ralph multipliers, hook entries, near-duplicate threshold.
- `fixtures/hook-text/`: committed text of what each hook injects. A hook with `text` `runtime` is not measured.
