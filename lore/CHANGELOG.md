# Changelog

What changed in the lore plugin, release by release, for the people who use it.
The reasons behind each change are in [JOURNAL.md](../JOURNAL.md) and the ADRs.

## 1.12.0 — 2026-12-28

### Added

- [#865] Lore: redact client and local-only names in every writer (#924; closes #865)

## 1.11.8 — 2026-12-28

### Fixed

- [#922] Lore: commit changed vault root files before the session-start update (#931; closes #922)

## 1.11.7 — 2026-12-28

### Fixed

- [#767] Lore: declare state-dir files and keep local-only ones out of the fold (#925; closes #767)

## 1.11.6 — 2026-12-26

### Fixed

- [#666] lore fold: name the stamp failure when only the stamp fails (#928; closes #666)

## 1.11.5 — 2026-12-26

### Fixed

- [#810] check --fix: report the committed scopes on a partial commit failure (#930; closes #810)

## 1.11.4 — 2026-12-26

### Fixed

- [#775] lore-checkpoint: measure staleness from the last successful rebuild (#929; closes #775)

## 1.11.3 — 2026-12-25

### Fixed

- [#662] Lore: report a vault commit as applied only when one was made (#926; closes #662)

## 1.11.2 — 2026-12-25

### Fixed

- [#872] Lore: commit deletions and renames from a PR-mode vault (#923; closes #872)

## 1.11.1 — 2026-12-24

### Fixed

- [#897] Lore: report a stale architecture snapshot on Linux (#914; closes #897)

## 1.11.0 — 2026-12-21

### Added

- [#826] lore brief: ranked start-of-session brief (#854; closes #826)

## 1.10.0 — 2026-12-20

### Added

- [#814] lore next: Next across the vault (#853; closes #814)

## 1.9.0 — 2026-12-20

### Added

- [#849] Lore: configurable status word budget and Next ACTION cap (#855; closes #849)

## 1.8.1 — 2026-12-20

### Fixed

- [#842] lore view: index freshness by content signature (#852; closes #842)

## 1.8.0 — 2026-12-20

### Added

- [#825] lore check: vault-wide from the vault root, OKF rules on every note (#850; closes #825)

## 1.7.2 — 2026-12-20

### Fixed

- [#841] Lore link scan/extract/table: batch awk through xargs -0 (#851; closes #841)

## 1.7.1 — 2026-12-20

### Fixed

- [#824] lore: one generated key after repeated writes; check --fix repairs a duplicate (#848; closes #824)

## 1.7.0 — 2026-12-20

### Added

- [#821] lore view: link graph page, links/near/find, lore check --links (#840; closes #821)

## 1.6.0 — 2026-12-20

### Added

- [#820] lore decide prints its target and refuses an unknown project (#838; closes #820)

## 1.5.0 — 2026-12-20

### Added

- [#822] lore notes and lore read: read the vault in layers (#837; closes #822)

## 1.4.0 — 2026-12-20

### Added

- [#817] Lore: /lore break, save everything and leave a resume point (#830; closes #817)

## 1.3.0 — 2026-12-20

### Added

- [#816] Lore: /lore tidy, cleanup without a checkpoint (#823; closes #816)

## 1.2.3 — 2026-12-11

### Fixed

- [#806] lore check --fix commits each fix in its own scope (#809; closes #806)

## 1.2.2 — 2026-12-11

### Fixed

- [#804] lore check: pass the check verb to vault-check.sh (#807; closes #804)

## 1.2.1 — 2026-12-11

### Fixed

- [#805] migrate okf: quote description so lore check accepts it (#808; closes #805)

## 1.2.0 — 2026-12-11

### Added

- [#657] Rename the vault index to index.md with bundle metadata (#793; closes #657)

## 1.1.2 — 2026-12-11

### Fixed

- [#734] Lore: reader and writer pick the same kept worktree (#792; closes #734)

## 1.1.1 — 2026-12-11

### Fixed

- [#725] Lore: commit after an auto-merged squash (#791; closes #725)

## 1.1.0 — 2026-12-11

### Added

- [#717] Lore decisions: restate on partial supersession, archive on supersession, lint markers (#786; closes #717)

## 1.0.1 — 2026-12-11

### Fixed

- [#720] Lore lock: no-overwrite restore in the stale-break path (#785; closes #720)

## 1.0.0 — 2026-12-10

### Added

- [#596] Create the lore plugin (lore split, step 1)
- [#598] Once-per-firing guard for the Lore session hooks: two registered copies of the SessionStart, Stop or SessionEnd hook with the same input run the action once; the other exits silent. The guard key includes the action name, so `lore-env.sh` and `lore-orient.sh`, which share the SessionStart payload, each still run once. Guard dirs live in `${TMPDIR:-/tmp}/lore-guard` and are removed after 24 hours. The `lore checkpoint --note` command is not guarded. A mixed install (an older agent-squad that still registers its own orient, nudge and checkpoint hooks without the guard) is covered for the Lore copies only: the older copies are not guarded.
