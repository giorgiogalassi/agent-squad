# Prompt glossary

Terms the squad's own prompts use. Lint with
`ste-lint.py --profile prompt --glossary claude/core/prompt-glossary.md`.
Each term appears once. This file is not merged with a project glossary.

- issue: a tracker ticket that describes one unit of work | avoid: ticket, work item
- PR: a pull request on the forge | avoid: merge request
- worktree: a git working directory linked to the same repository | avoid: working copy, checkout copy
- vault: the second-brain directory that holds squad state outside the repo | avoid: second brain folder, notes folder
- session worktree: the worktree a single agent session runs in | avoid: session checkout
- draft: a PR or document not yet ready for review | avoid: work-in-progress PR
- batch: a set of issues that Ralph works in one run | avoid: bundle, issue group
- verb: a subcommand of a script, such as `ste.sh lint` | avoid: subcommand word, action word
- shim: a thin wrapper script that forwards to the real script | avoid: wrapper script, proxy script
- module: an optional plugin part with its own skills, agents and hooks | avoid: add-on, extension
- unit: one named part of the code that a change touches | avoid: component part, code piece
