# Readiness module contract

Schema version: 0 (unstable). The module and the rest of the plugin meet only through this contract and
through `claude/core/` (ADR-0006). A module references only `claude/core/` and its own directory;
`scripts/squad-lint.sh` enforces it.

## Consumes

- A raw ticket: the title and body of one issue, read through the tracker's `read-ticket` verb.

## Produces

- A readiness result: the Reader's typed counts and the `## Issue <key>` block with its `### Blockers`.
- A patch: the `## Readiness` section and the marker line that `hooks/squad-readiness.sh apply` writes
  into an issue body. The patch reaches a tracker only when `apply` is on.

## Layout

- `skills/`: skills the module owns. `agents/`: agent files the module owns (listed in `plugin.json`).
- `hooks/`: scripts the module owns. They source shared code from `claude/core/hooks/`.
- Skill `ready` (`skills/ready/SKILL.md`) and agents `reader`, `challenge` (`agents/`). Their steps that need
  no judgement are verbs of `hooks/ready.sh`; tracker access goes only through `core/hooks/read-ticket`.
