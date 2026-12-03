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

## Measure and blind-rating protocol

`/ready --measure <key>` records how much a patch changes what the Reader has to guess. It needs the
result of an earlier `/ready <key>`. It runs the Reader 3 times on the raw ticket and 3 times on the
patched ticket and writes `<STATE_DIR>/readiness/measure-<key>-<YYYYMMDD>.json` (`schema_version` 0,
`ticket_key`, `date`, `runs`, `median` and `range` per variant for `guesses`, `blockers` and `total`).
It writes nothing to the tracker. Reader varies between runs and partly grades its own patch, so the
counts are not the final proof; the blind rating below is.

Protocol (one developer, 5 tickets):

1. Pick 5 tickets that were not yet built. Run `/ready <key>` on each, then `/ready --measure <key>`.
2. For each ticket, a helper (a script or a second person) saves the raw and the patched text under
   neutral names (`A.md`, `B.md`) and keeps the mapping out of sight. The order is random per ticket.
3. The developer reads both texts of a ticket and, for each, writes down how many decisions they would
   have to guess before building, and which text they would rather build from.
4. Only after all 5 tickets are rated, reveal the mapping and compare it with the medians.
5. Record the ratings, the mapping and the measure files locally (not in the tracker, not in a PR).
   The patch is judged useful when the developer prefers the patched text on most tickets and the
   patched median total is lower than the raw one.

