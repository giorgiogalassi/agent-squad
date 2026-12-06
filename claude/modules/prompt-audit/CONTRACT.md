# Prompt-audit module contract

Schema version: 0 (unstable). The module and the rest of the plugin meet only through this contract and
through `claude/core/` (ADR-0006). A module references only `claude/core/` and its own directory;
`scripts/squad-lint.sh` enforces it.

## Consumes

- `plugin.json` of the plugin under audit, and the frontmatter and body of its skill and agent files.
- `claude/core/prompt-budget.json`: listing cap, characters per token, budgets.
- `claude/core/hooks/ste-lint.py --profile prompt` and `claude/core/prompt-glossary.md`.

## Produces

- Load classes and token estimates per prompt file (`hooks/prompt-audit.py load`).
- Near-duplicate sentence pairs (`hooks/prompt-audit.py dups`).
- One Markdown report (`hooks/prompt-audit.py report --plugin-root <dir> --scope <path|--all> --out <file>`).
  Sections: Summary, Files, Duplicates, STE, Proposed issues. Stdout: `REPORT`, `SUMMARY_FILES`,
  `SUMMARY_ALWAYS_LOADED`, `SUMMARY_WASTE`, `SUMMARY_DRIFT`, `SUMMARY_FINDINGS`, `SUMMARY_WARNINGS`,
  `SUMMARY_SAVINGS`. Exit 0 ok, 2 usage, 20 a script failed (`REASON=`, nothing written).
  The `/prompt-audit audit` skill writes it to `<SQUAD_DIR>/prompt-audit/audit-<YYYYMMDD-HHMM>.md`
  through `squad-lore root` and, in a PR-mode vault, `squad-lore commit`. It writes nothing else.

## Layout

- `skills/prompt-audit/SKILL.md`: the `audit` command (`fix` comes later). `agents/instruction-judge.md`: opus, Read only; judges whether a rewrite kept each instruction.
- `hooks/prompt-audit.py`: one script with verbs (`load`, `dups`, `report`, `instr`, `protect`,
  `judge-parse` now; `fix-gate`, `budget` later).
- `protected-patterns.txt`: regexes of lines a rewrite must keep, seeded from `squad-lint.sh` greps, kept by hand.
- `load-classes.json`: class weights, Ralph multipliers, hook entries, near-duplicate threshold.
- `fixtures/hook-text/`: committed text of what each hook injects. A hook with `text` `runtime` is not measured.
- `tests/expected-self-summary.txt`: the `SUMMARY_*` lines of `report --scope` on this directory (self-test).
