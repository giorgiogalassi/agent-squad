---
name: prompt-audit
description: >
  Use this skill to measure the prose of the plugin's own prompts. Triggers:
  /prompt-audit audit, /prompt-audit audit <path>, "audit the prompts". Do NOT
  trigger on feature planning, code review, or edits to a prompt.
allowed-tools: Read, Bash
---

# Prompt audit

Measure the cost of the plugin's prompt files and write one report. The skill never edits a prompt file.

<!-- squad-lint: stateless -->

## Command: audit [path|--all]

Without an argument, treat the command as `audit --all`.

1. Resolve the plugin root: `${CLAUDE_PLUGIN_ROOT}`.
2. Run `bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore root`. On exit 10, print the reason and stop. Write nothing.
3. Read `SQUAD_DIR` and `ROOT` from the output.
4. Build the report path: `<SQUAD_DIR>/prompt-audit/audit-<YYYYMMDD-HHMM>.md`, with the local time now.
5. Run the report builder:

   ```bash
   python3 -I ${CLAUDE_PLUGIN_ROOT}/modules/prompt-audit/hooks/prompt-audit.py report \
     --plugin-root ${CLAUDE_PLUGIN_ROOT} --scope <path|--all> --out <report path>
   ```

   On exit 20, print the `REASON` line and stop. The builder writes nothing then.
6. When `ROOT` is a session worktree of the vault (a PR-mode vault), run `bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore commit --paths <report path relative to ROOT>`. In a direct-mode vault, skip this step.
7. Print the `SUMMARY_*` lines and the report path.

`audit <path>` reports only that file or directory. The load class of each file still comes from the whole plugin.

## Report

The report has five sections in this order: Summary, Files, Duplicates, STE, Proposed issues. Rows are sorted by weighted savings, highest first.

- The first report is a baseline. Read it as a measurement, not as a to-do list.
- Repeated duplicate pairs appear once, so one repeated sentence gives one proposed issue.
- Write nothing except the report.
