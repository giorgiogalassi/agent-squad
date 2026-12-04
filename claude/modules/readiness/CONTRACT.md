# Readiness module contract

Schema version: 0 (unstable). The module and the rest of the plugin meet only through this contract and
through `claude/core/` (ADR-0006). A module references only `claude/core/` and its own directory;
`scripts/squad-lint.sh` enforces it.

## Consumes

- A Chisel draft: the title and body of one issue before it exists in the tracker.

## Produces

- A readiness result: the Reader's typed counts and the `## Issue <key>` block with its `### Blockers`.
- The `## Readiness` section and the marker line that `hooks/squad-readiness.sh apply` writes
  into an issue body (Chisel, before the issue is created).

## Layout

- `skills/`: skills the module owns. `agents/`: agent files the module owns (listed in `plugin.json`).
- `hooks/`: scripts the module owns. They source shared code from `claude/core/hooks/`.
- Agents `reader`, `challenge` (`agents/`). `hooks/ste.sh lint` is the STE lint Archy runs on ADR stubs.
  Tracker access goes only through `core/hooks` verbs.
