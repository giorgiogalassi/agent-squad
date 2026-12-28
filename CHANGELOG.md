# Changelog

What changed in the agent-squad plugin, release by release, for the people who use it.
The reasons behind each change are in [JOURNAL.md](JOURNAL.md) and the ADRs.

## 1.56.3 — 2026-12-28

### Fixed

- [#765] Emit the run-state event before the state file changes (#927; closes #765)

## 1.56.2 — 2026-12-28

### Fixed

- [#767] Lore: declare state-dir files and keep local-only ones out of the fold (#925; closes #767)

## 1.56.1 — 2026-12-24

### Fixed

- Review notes: an issue only for a risk that happened; known limits documented (#920; closes #742, #759, #760, #763, #766, #783, #796, #798)

## 1.56.0 — 2026-12-22

### Added

- [#888] Group issues with one shared cause in area runs (#890; closes #888)

## 1.55.0 — 2026-12-22

### Added

- [#887] Add ralph --area: select one area's open issues (#889; closes #887)

## 1.54.0 — 2026-12-22

### Added

- [#871] Ralph risk follow-ups inherit source area labels (#874; closes #871)

## 1.53.0 — 2026-12-22

### Added

- [#870] Wire areas into Chisel: Area line, checks, labels (#877; closes #870)

## 1.52.0 — 2026-12-22

### Added

- [#869] Add check-drafts: validate Area lines, derive labels (#876; closes #869)

## 1.51.0 — 2026-12-22

### Added

- [#867] Add the chisel.areas config block and check-config (#875; closes #867)

## 1.50.0 — 2026-12-22

### Added

- [#868] Pass area labels to core create-ticket and ensure (#873; closes #868)

## 1.49.0 — 2026-12-20

### Added

- [#820] lore decide prints its target and refuses an unknown project (#838; closes #820)

## 1.48.1 — 2026-12-11

### Fixed

- [#805] migrate okf: quote description so lore check accepts it (#808; closes #805)

## 1.48.0 — 2026-12-11

### Added

- [#657] Rename the vault index to index.md with bundle metadata (#793; closes #657)

## 1.47.2 — 2026-12-11

### Fixed

- [#776] squad-suite: cover lore/scripts tests (#780; closes #776)

## 1.47.1 — 2026-12-10

### Fixed

- Hotfix: lore dependency ^1 and anchored version sed (#757)

## 1.47.0 — 2026-12-10

### Added

- [#596] Create the lore plugin and agent-squad dependency (#744; closes #596)

## 1.46.4 — 2026-12-10

### Fixed

- [#622] Settle the squad-lore and squad-run contract before step 2 (#741; closes #622)

## 1.46.3 — 2026-12-09

### Fixed

- [#713] Lore: safer carry-over (recovery on conflict, no reset --hard, untracked files) (#733; closes #713)

## 1.46.2 — 2026-12-09

### Fixed

- [#710] Lore: _lore_glob_path restores set -f; linear ** matching (#728; closes #710)

## 1.46.1 — 2026-12-09

### Fixed

- [#712] Lore: a refused --result must not commit INDEX.md (#731; closes #712)

## 1.46.0 — 2026-12-09

### Added

- [#726] Sort Reven's non-blocking notes: small fixed, risk filed, other dropped (#727; closes #726)

## 1.45.1 — 2026-12-09

### Fixed

- [#709] Lore: bound auto-merge by one SQUAD_FETCH_TIMEOUT; document LORE_NO_POST_PUSH (#724; closes #709)

## 1.45.0 — 2026-12-09

### Added

- [#647] CI: wire unwired test scripts, lint check for unwired tests (#714; closes #647, #719)

### Changed

- **The Lore vault lock is now a file, not a directory.** Lore takes `<git-dir>/lore.lock`
  with an atomic exclusive create (`noclobber`) instead of `mkdir`, which was not exclusive
  with the uutils `mkdir` of Ubuntu 26.04: two concurrent vault commits could both hold the
  lock and one write was lost. A lock directory left by an older plugin is still honoured.
  (#719, #714)
- **Update every session that writes to the same vault.** A plugin older than 1.45.0 reads
  the new lock file as an owner-less lock and can break it after 10 s while it is still
  held. Do not mix plugin versions on one vault; update all machines and sessions to 1.45.0
  or later. (#720)

## 1.44.1 — 2026-12-09

### Fixed

- [#705] Lore: auto-merge strands vault writes in landed or empty session worktrees (#706; closes #705)

## 1.44.0 — 2026-12-09

### Added

- [#700] Lore: record a result on a Next item (lore-checkpoint --result) (#702; closes #700)

## 1.43.0 — 2026-12-09

### Added

- [#685] Warn on leftover wikilinks in vault-check (#701; closes #685)

## 1.42.0 — 2026-12-08

### Added

- [#679] Push after each state-only vault commit (#695; closes #679)

## 1.41.0 — 2026-12-08

### Added

- [#678] Auto-merge state-only vault PRs in lore push (#692; closes #678)

## 1.40.0 — 2026-12-08

### Added

- [#683] Add lore migrate links converter (#691; closes #683)

## 1.39.0 — 2026-12-08

### Added

- [#682] Lore: read and write CommonMark INDEX links in vault-check (#690; closes #682)

## 1.38.2 — 2026-12-08

### Fixed

- [#681] Lore: read CommonMark links in Context refs (#688; closes #681)

## 1.38.1 — 2026-12-08

### Fixed

- [#676] Never reuse a dropped vault session branch name (#686; closes #676)

## 1.38.0 — 2026-12-07

### Added

- [#656] Add lore migrate okf for existing vault files (#664; closes #656)

## 1.37.0 — 2026-12-07

### Added

- [#655] Validate frontmatter in lore check (#663; closes #655)

## 1.36.0 — 2026-12-07

### Added

- [#654] Replace the Last updated line with generated (#661; closes #654)

## 1.35.0 — 2026-12-07

### Added

- [#653] Rebuild status.md body only and stamp it (#660; closes #653)

## 1.34.0 — 2026-12-07

### Added

- [#652] Write OKF frontmatter from every Lore writer and Seed (#659; closes #652)

## 1.33.1 — 2026-12-07

### Fixed

- [#624] Fix stale Lore paths in prose (#645; closes #624)

## 1.33.0 — 2026-12-07

### Added

- [#619] Add the always-loaded token budget check to CI (#632; closes #619)

## 1.32.0 — 2026-12-07

### Added

- [#618] Add the /prompt-audit fix command (#631; closes #618)

## 1.31.0 — 2026-12-07

### Added

- [#617] Add the instruction check: instr, protect, judge (#630; closes #617)

## 1.30.0 — 2026-12-07

### Added

- [#615] Add the dups verb to find repeated prompt text (#628; closes #615)

## 1.29.0 — 2026-12-07

### Added

- [#614] Add the prompt-audit module and the load verb (#627; closes #614)

## 1.28.0 — 2026-12-07

### Added

- [#613] Add prompt profile to ste-lint and a prompt glossary (#626; closes #613)

## 1.27.2 — 2026-12-06

### Fixed

- [#592] Add squad-lore wrapper that fails loudly without Lore (#607; closes #592)

## 1.27.1 — 2026-12-04

### Fixed

- [#586] lore commit: accept a session worktree as --vault; correct exit-10 mode message (#603; closes #586)

## 1.27.0 — 2026-12-04

### Added

- Remove /ready; keep readiness as the Chisel gate (#601; closes #587)

## 1.26.1 — 2026-12-03

### Fixed

- [#580] Accept scope notes and several targets in Supersedes markers (#582; closes #580)

## 1.26.0 — 2026-12-03

### Added

- [#579] Bump labels from Chisel and a CHANGELOG entry with each plugin bump (#581; closes #579)

## 1.25.0 — 2026-12-03

The first module ships: **Readiness**, which checks whether a ticket can be built as
written before anyone builds it. The plugin is still one install (ADR-0006): shared
scripts now live in `claude/core/`, and Readiness lives in `claude/modules/readiness/`.
Skill and command names are the same as before.

### Added

- **`/ready <key>`** reads an existing GitHub or Jira ticket and returns a typed verdict,
  `ready` or `blocked`. It also returns a patch that proposes the clarifications the ticket
  needs. It never writes to the tracker: the patch is a file, and you decide what happens
  to it. Add `--challenge` to get a Challenge review of the ticket as well. (#538)
- **`/ready --init`** sets up a repo with no vault. It writes `.squad/config.json` (tracker,
  `apply: false`, glossary) and an empty `glossary.md`. Use `--tracker jira --site <url>`
  for Jira. (#532, #538)
- **`/ready --measure <key>`** runs the Reader three times on the raw ticket and three
  times on the patched ticket, and reports the median and range of each. This shows
  whether the patch really makes the ticket clearer. (#540)
- **Opt-in apply.** `apply-readiness --result <file>` writes a readiness patch back to the
  ticket. It runs only when `apply` is on in the config. It refuses if the ticket changed
  since it was read, and it reads the ticket back afterwards to check the write.
  `--dry-run` lists the operations without writing. (#539)
- **Ticket reading through scripts.** `read-ticket` reads GitHub issues (with sub-issues,
  paginated) and Jira tickets. Agents never call a tracker directly, and lint check 18
  enforces this. Jira refuses `http://` sites (except localhost) and credentials that
  contain line breaks. (#536, #537, #560, #561, #562)
- **Plain-English linter.** `ste-lint.py` checks sentences against five ASD-STE100 rules
  and the project glossary. Only the sentences that fail are rewritten. (#535)
- **Typed Reader results.** Reader now returns counts (guesses, inferred, blockers) and a
  readiness result that is validated against a schema. (#534)
- **Contract schemas.** Version 0 JSON schemas for tickets (issue shape), drafts and readiness results,
  checked by `squad-validate.py`. An unsupported schema type exits 20 with
  `REASON=unsupported-schema` and no Python traceback. (#533, #566)
- **ADR stubs from Archy.** Archy writes one `Status: Proposed` ADR stub per architectural
  decision in its PRD to `<SQUAD_DIR>/adr/`. (#543)
- **`blocked` and `unblocked` label verbs** in `squad-labels.sh`, so every label change
  goes through a script. (#531)
- **Lint check 20** fails when a tracked file still points at a path that moved to
  `core/` or `modules/`. (#565)

### Changed

- **Forge, Archy, Challenge, Chisel and the Reader agent moved** into the Readiness
  module. You call them the same way as before. (#541, #542)
- **Chisel drafts first, then creates.** Chisel writes issue drafts as local files.
  Issues are then created by the `create-ticket` verb, which can resume after a failure
  and takes the blocked label with `--blocked-label`. (#542, #564)
- **Repo-mode memory.** A repo with `.squad/config.json` and `memory: repo` keeps its
  state in the repo, with no vault needed. `SQUAD_ALLOW_UNMAPPED` is documented in
  PATH_RESOLUTION.md. (#532, #565)
- **`claude/core/` works on its own.** Without the rest of the plugin, incident recording
  becomes a no-op, and paths that need `lore` exit 10 with `REASON=lore-missing`. (#564)
- **Quieter hooks.** `lore-orient.sh` and `lore-checkpoint.sh` print at most one line in a
  repo that is not mapped to a vault. (#565)
- **The code graph sees module units.** Skills, agents and hooks under `core/` and
  `modules/<module>/` are graph units again, one per skill and one per agent. (#574)

### Fixed

- **`worktree.sh` works without a vault again.** Since #532 it failed in any repo on a
  machine with no vault and no mapping. (#576)
- **`/ready` writes clarifications only.** It no longer rewrites the Reader output, and it
  cleans up its temp files on failure. (#563)

## Earlier releases

Versions 1.0.0 to 1.24.0 have no changelog. See [JOURNAL.md](JOURNAL.md) and the merged
pull requests.
