---
name: prompt-audit
description: >
  Use this skill to measure the prose of the plugin's own prompts. Triggers:
  /prompt-audit audit, /prompt-audit audit <path>, /prompt-audit fix <path>,
  "audit the prompts". Do NOT trigger on feature planning or code review.
allowed-tools: Read, Edit, Bash, Agent
---

# Prompt audit

Measure the cost of the plugin's prompt files and write one report. `audit` never edits a prompt file. `fix` edits one file. It does not commit.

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

## Command: fix <path> --evals-dir <dir> --lint <command>

The caller passes the repo's evals directory and lint command. Without `--evals-dir`, print no eval reminder. Do not run `fix` on agent-squad prose before Lore split step 1 (#591 to #595) merges.

1. Copy `<path>` to `$TMPDIR/fix-original.md`. Edit no other file.
2. Run `python3 -I ${CLAUDE_PLUGIN_ROOT}/core/hooks/ste-lint.py --profile prompt --glossary ${CLAUDE_PLUGIN_ROOT}/core/prompt-glossary.md --file <path>`. Take only the sentences of its `FINDING=` and `WARN=` lines. With no flagged sentence, print that and stop.
3. Run `python3 -I ${CLAUDE_PLUGIN_ROOT}/modules/prompt-audit/hooks/prompt-audit.py load --plugin-root ${CLAUDE_PLUGIN_ROOT}` and keep the `FILE=` tokens of `<path>`.
4. Rewrite only the flagged sentences with Edit. Leave every other sentence as it is.
5. Run `python3 -I ${CLAUDE_PLUGIN_ROOT}/modules/prompt-audit/hooks/prompt-audit.py protect --before $TMPDIR/fix-original.md --after <path>`. On exit 10, restore the copy over `<path>`, print the `PROTECTED_TOUCH=` lines and stop. Do not call the judge.
6. Run `prompt-audit.py instr --file $TMPDIR/fix-original.md --prefix B` and `prompt-audit.py instr --file <path> --prefix A`. Call the `instruction-judge` agent twice, each time with both INSTR outputs as the brief. Save each answer, unchanged, to `$TMPDIR/judge1.txt` and `$TMPDIR/judge2.txt`.
7. Run `prompt-audit.py fix-gate --original $TMPDIR/fix-original.md --rewritten <path> --judge1 $TMPDIR/judge1.txt --judge2 $TMPDIR/judge2.txt`. On exit 10 (malformed judge output), restore the copy, print the `REASON` line and stop. On `GATE=block`, restore the copy, print the `REASON` line and stop.
8. On `GATE=pass`, run the `--lint` command. On failure, show the output and keep the change for the user to inspect.
9. Show `git diff -- <path>` and the token delta: the estimate of `<path>` from step 3 and from a second `load` run now.
10. When `<case>/prompt.md` under `--evals-dir` names the `name:` of `<path>`, print: run `claude plugin eval` locally on the PR branch before merge. Skip this when no case names it.
11. Print the line `UNCOMMITTED=<path>`.

`fix` does not commit and does not run `report`. A duplicate is not flagged for `fix`, so a duplicate never causes an edit.

## Report

The report has five sections in this order: Summary, Files, Duplicates, STE, Proposed issues. Rows are sorted by weighted savings, highest first.

- The first report is a baseline. Read it as a measurement, not as a to-do list.
- Repeated duplicate pairs appear once, so one repeated sentence gives one proposed issue.
- Write nothing except the report.
