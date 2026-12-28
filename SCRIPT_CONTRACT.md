# Script contract

Every scripted squad verb (the label and branch scripts shipped in the plugin's
`core/hooks/` directory) follows this contract. Shared
code lives in `claude/core/hooks/squad-common.sh`, which scripts source.

## Stdout

Only lines matching `^[A-Z_]+=`. One `KEY=value` per line. Nothing else.

Value encoding: single line; `\` is escaped as `\\`; `=` after the first
`=` is literal and not escaped; newlines are forbidden (`squad_emit`
rejects them).

Every verb emits:

- `OUTCOME=applied|recorded-local|unchanged`
- `CHANGED=yes|no`

`applied` = performed on the tracker (connected). `recorded-local` =
written to the handoff file (detached). `unchanged` = already in the
requested state; `CHANGED=no`.

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | Success in either mode, including `recorded-local` and idempotent `unchanged` |
| 2 | Usage error |
| 10 | Precondition failed |
| 20 | Error: gh, git or network failure, or a refused write in detached mode |

Degraded success: exit 0 with a stderr notice when an optional tool is missing
(`vault-pr.sh finish` without `gh` pushes the branch and names the manual PR step).

gh and git exit codes are never passed through (gh's own 4 means auth
required; it surfaces as 20). Stderr carries one human-readable reason
line.

## `squad-labels.sh ensure --labels` (area labels)

`squad-labels.sh ensure [--labels <tsv> [--sync]]`. `--labels` names a file of
`label<TAB>color<TAB>description` lines (blank lines ignored; the module that owns
the taxonomy writes it, core opens no module config, ADR-0006). `ensure` creates
each listed label that is missing, with its color and description; an existing
label is never changed or deleted. `--sync` (only with `--labels`) also updates the
color and description of listed labels that exist. Labels not in the file are never
touched. The state/review-label step runs as without the flag. Besides `OUTCOME` and
`CHANGED` it emits `LABELS_CREATED` and `LABELS_UPDATED`: comma-separated label
names, empty when none. Exit 2 (nothing created): an unreadable file, a line that
is not 3 tab-separated fields or has an empty label name (stderr names the line),
`--sync` without `--labels`. Detached mode makes no tracker call
(`OUTCOME=unchanged`); there the file is still validated (exit 2 on a bad file) but
`LABELS_CREATED` and `LABELS_UPDATED` are absent, not empty. Without `--labels` the verb is unchanged.

## `chisel-areas.py check-config` and `check-drafts`

`python3 claude/modules/readiness/hooks/chisel-areas.py check-config --config <file>` validates
the `chisel.areas` block. Stdout: `OUTCOME=unchanged`, `CHANGED=no`, `AREAS=<n>`,
`MAX_PER_ISSUE=<n>`. Exit 0 valid (absent block or `items: []` means off, `AREAS=0`), 10 refused
(stderr: one line per refusal naming the field and value), 2 usage, 20 the config cannot be read.

`chisel-areas.py check-drafts --config <file> --batch-dir <dir> [--out <dir>]` runs the same
checks, then validates the `Area:` line right after `Kind:` in every `D*.json` draft that
`created.json` does not list. Every draft is validated before any file is written. It writes
`<Dn>.areas` (one label per line, empty for `Area: none`) and `labels.tsv` (`label<TAB>color<TAB>description`)
to `--out` (default: the batch dir). Stdout: `OUTCOME=applied|unchanged`, `CHANGED=yes|no`,
`DRAFTS_CHECKED`, `DRAFTS_NONE`, `LABELS` (counts). Areas off: exit 0, `OUTCOME=unchanged`, nothing
written. Exit 2 usage, 10 refused (stderr: one `<draft key>: <reason>` line per refusal; no file
written), 20 environment (config or drafts unreadable).

## `ralph-select.sh` (#887)

`claude/hooks/ralph-select.sh --area <name>|area:<name>`: the open issues of one area label, for
`/ralph --area`. It reads with `gh` and takes the state and review label names from
`chisel-config.json`; it writes nothing (`OUTCOME=unchanged`, `CHANGED=no`). Keys: `AREA` (the label
as the tracker spells it), `BATCH_IDS` (comma list, ascending; absent when the batch is empty) and
`SKIPPED_CONTAINER`, `SKIPPED_SPIKE`, `SKIPPED_BLOCKED`, `SKIPPED_REVIEW`, `SKIPPED_ACTIVE`,
`SKIPPED_OPEN_BLOCKER` (comma lists, empty when none). An issue is listed under the first reason that
applies, in that order. `SKIPPED_OPEN_BLOCKER` means an open blocker that is not in the batch; the
rule repeats until nothing changes. It reads at most 200 issues and warns on stderr at 200. Exit 0
done, 2 usage, 10 with `REASON=detached` (no `gh` call), `unknown-area` or `empty-batch` (`AREA` and
the `SKIPPED_*` keys are still printed), 20 `gh` or `jq` failure, or `chisel-config.json` or a
required `state_labels` key missing or unreadable.

## `squad-group-parse.sh` (#888)

`claude/hooks/squad-group-parse.sh --from <file> --issues <n,n,...> --lead <n> [--body <file>]`: read-only
parser of Cody's `## Group evidence` block (heading to the next `## ` heading or end of file).
Blank lines and lines holding only a code fence are ignored; every other line is `#<n>: proven | <evidence>` or
`#<n>: unproven | <reason>`, one per issue of `--issues`. Keys: `OUTCOME=unchanged`,
`CHANGED=no`, `PROVEN`, `UNPROVEN` (comma lists), `LEAD_PROVEN=yes|no` and one
`REASON=<n> <text>` line per unproven issue (repeated key). `--body` is the PR body: its exact
`Closes #<n>` lines must equal `PROVEN` and its exact `Refs #<n>` lines `UNPROVEN`; no other line
may hold closing text (the rule under `squad-pr-desc.sh`, without `refs`); and the body's own
evidence block must parse. Else exit 10 with each difference on stderr, prefixed `body:`. Exit 0 ok, 2 usage (including a
`--lead` outside `--issues` or a missing file; no stdout), 10 missing block, malformed line, or
a missing, repeated or unknown issue, or a `--body` difference (keys printed best effort,
stderr names each problem).

## `squad-pr-desc.sh apply`: refused drift items (#888)

`claude/hooks/squad-pr-desc.sh` never changes, adds or removes a `Closes` or `Refs` line. It
refuses a `line:`/`to:` pair (either side) or an `add:` item that holds one of `close`, `closes`,
`closed`, `fix`, `fixes`, `fixed`, `resolve`, `resolves`, `resolved` or `refs` (whole word, any
case), then optional spaces, `**` and `:`, then `#<number>`, `<owner>/<repo>#<number>`,
`GH-<number>` or a full GitHub issue or PR URL (`SQUAD_CLOSE_WORDS`, `SQUAD_ISSUE_TAIL` in
`squad-common.sh`). A refused
item is not applied or recorded, is counted in `MISSED` and is named on stderr. `MISSED` is
emitted in both modes.

`squad-pr-desc.sh unclose --pr <n>` turns every body line that is exactly `Closes #<n>` into
`Refs #<n>`, so a group PR that ends without approval closes nothing. Keys: `OUTCOME`
(`applied`, or `unchanged` with no such line), `CHANGED`, `REPLACED`. Exit codes as for `apply`:
0 ok, 2 usage, 10 detached mode, 20 `gh` or I/O failure.

## Exception: `squad-incidents.sh record`

`record` writes nothing to stdout and always exits 0, even on its own I/O
errors, so failure paths in other scripts can call it safely. It is
best-effort capture, not a verb whose result callers act on. The other
verbs (`summary`, `resolve`) follow the contract above.

## The `lore` dispatcher

`lore/hooks/lore <verb>` follows the contract above.

**Redaction** (#425, #865; owner `lore/hooks/lore-redact.sh`). Terms are the names of the local-only
projects (git-ignored folders of `projects/`) plus `clients` and `redact` (a string or a list of strings)
of `lore-config.local.json`. A `redact` key in `lore-config.json` is ignored with a stderr warning. A match
is literal, ASCII case-insensitive and on word boundaries (no letter or digit touches it) and is written
as `client-project`.

A tracked project (not git-ignored; a folder of `projects/` or a name `lore-config.json` maps) keeps its
structure: its name is not a match in files under its own folder, in a `projects/<name>/` path or link
(or the link label equal to the name), on its `index.md` row or `Name:` line, or in `lore-config.json`.
Aliases and other names are still matched there. A local-only project has no such exemption outside its
own folder, whose files stay unredacted.

Writers redact only what they add: `fold` (so `event` and `checkpoint --note`), `checkpoint --result` (the
line; the match is tried as given, then redacted), the SessionEnd checkpoint lines, the status rebuild
(lines the old file does not hold; link targets and URLs the old file holds stay), `decide` (the new entry;
`--supersedes` matches on the redacted heading and the marker names the older heading as written),
`progress append`, `status-seed --goal`, the text of the `index.md` Next section and the descriptions and
proposals `notes` prints. Older lines are never rewritten.

Every Lore commit (`commit`, `fold`) redacts its message and first checks what it would add (added lines,
new and renamed paths, local-only folders excluded). It checks a throwaway index of HEAD plus the worktree
state of the files the paths select (in HEAD, in the index, force-added ones too, or new and not ignored)
and commits that index, not the paths, so a line written after the check stays uncommitted. An entry the
checkout's index flags skip-worktree (sparse checkout, `update-index --skip-worktree`) is never changed: HEAD's
version stays, and a call that names only such files has nothing to commit. A commit whose parent is not
the checked HEAD is undone and fails; if the index cannot be updated after a commit, the commit stands and
stderr names the `git reset` that repairs it. Not counted as added: a line the same commit removes
from the same folder (a move, including the archive move of an entry), a link target or URL HEAD already
holds in that folder, and in a decisions file the anchors, `decisions.md#d-...` fragments and `[date] title`
references of entries HEAD already holds (also the anchor `lint` derives from such an entry). A match, or a
failure of any step of the check, of building the term list (`git check-ignore` and `jq` included; a local
config that is not JSON only warns) or of redacting the
message, refuses the commit. The first check runs before any file
moves. In PR mode the commit in the session worktree is checked again: a registered root file
refused there keeps its content in the checkout, other files of the call can be left uncommitted in the
worktree. Stderr lists `REDACT_BLOCKED=<path>:<line>` (line 0: the path; the path is printed redacted;
`(check failed):0` when the check itself failed; if the commit could not be built, stderr also gives git's
reason), `commit` exits 10, `fold` exits 20 with its events kept,
and the next SessionStart says so once. Not checked: binary files, commits made with plain `git`
(including the index rename of `migrate okf`).

`check` with `--all` or `--vault-wide` reports `REDACT_LEAK=<path>:<line>` for files tracked on HEAD, with
the tracked-project exemptions above, and `REDACT_UNCHECKED=<reason>` when `lore-config.local.json` cannot
be used in full (not valid JSON, not an object, a key of the wrong type, no `jq`): those terms are not
applied, the folder names are, and writers print the same reason on stderr.

Verbs so far:

- `commit [--vault <dir>] [--project <name>] [--message <msg>] --paths <p>...`:
  the only code that commits to the vault (lint check 13). Runs under one lock
  shared by every checkout of the vault. Emits `OUTCOME=applied|unchanged` and
  `CHANGED=yes|no`. A deleted path is committed as a deletion, and both paths of
  a rename in one call make one rename. In a PR-mode vault a deletion in the
  checkout is carried to the session worktree like an edit; an untouched checkout
  copy never brings back a file the session branch lacks. `OUTCOME=applied` means
  this call's own `git commit` succeeded. A path the call did not commit (unknown,
  ignored, or left pending in a checkout) is named on stderr with where it was
  looked for; the other paths are still committed. Exit 0 done, or nothing to
  commit because every path already is (a local-only project is never committed
  and also exits 0), 2 usage, 10 refused
  (stderr says why: a redaction term in the change, see "Redaction" below; vault checkout off its default branch; a path deleted on one
  side (checkout or session worktree) with work on the other that the deletion
  would drop, in which case no path of the call is touched; uncommitted work of a
  landed session worktree that conflicts with the current one, both named; in a
  PR-mode vault with a session worktree of the project, none of `--paths` has a
  change to commit, or in any vault nothing was committed and a path is not
  already committed: these cases alone also print the stdout key `COMMIT=none`, no
  `OUTCOME`, so a caller tells it from every other exit 10 by that key, never by
  the message text; the writers that call `lore commit` (`lore decide`,
  `journal-pointer`, `map`, `check --fix`) treat `COMMIT=none` as unchanged:
  `OUTCOME=unchanged`, `CHANGED=no` where they emit it, exit 0, and fail on any
  other exit 10 as before), 20 not a git repository, `git add` or `git commit` failed,
  the session-start fetch timed out, lock wait timed out
  (`LORE_LOCK_WAIT` seconds, default 60) or commit failed. Exit 20 also covers a file
  that could not be held or copied, when the call committed nothing else. That case never
  prints `COMMIT=none`. A stale lock (dead
  pid, or older than 10 minutes) is broken with a stderr notice. Uncommitted
  changes in a landed session worktree are carried to the new session worktree
  and the old worktree is dropped (`squad: carried uncommitted changes from <old>
  to <new>`). The patch is applied (`git apply --cached --3way`) to a private index
  first; the new worktree is touched only when that succeeded, only on the patched
  paths (which must be clean there), and a failed write restores just those paths;
  there is no `reset --hard` on the new worktree. Carried: tracked changes and
  untracked files under `projects/` or matching the `vault_auto_merge` patterns;
  other untracked files stay, the old worktree stays, and stderr names each with the
  `mv` command and the `git worktree remove` to run afterwards. A conflict prints the
  conflicting paths and the recovery steps, and is recorded for `carry --abort`.
- `carry --abort [--vault <dir>] [--project <name>]` (#713): gives up on a conflicting
  carry-over. The old worktree (whose uncommitted work could not be applied) stays the
  session worktree while it holds that work, so `lore root` works again; the new
  worktree is removed only when it is clean and still at its recorded start commit,
  else left as it is. Neither worktree's files are touched. Emits
  `OUTCOME=applied|unchanged` (`unchanged`: no conflicting carry recorded) and
  `CHANGED=yes|no`, plus `ROOT=<kept worktree>` when applied. Exit 0 done or nothing
  to abort, 2 usage (no `--abort`, unknown flag), 10 no project, 20 not a git
  repository or lock wait timed out. Test hook `LORE_TEST_CARRY_FAIL` (any non-empty
  value) makes the real write of a carry fail after its first path, to test the rollback.
- `event --project <p> --source <s> --kind log|checkpoint|progress|note --line <text> [--key <k>] [--vault <dir>]`:
  writes one event file `<state>/inbox/<id>.ev` through a dot-prefixed temp file
  and `mv`. Emits `OUTCOME=applied`, `CHANGED=yes`, `ID=<id>`. Exit 0 written, 2
  usage (also an unknown kind), 10 no vault or unmapped project (nothing
  written), 20 write failure. The vault is `--vault` or `SECOND_BRAIN_PATH`.
- `fold [--project <p>] [--vault <dir>]`: claims the inbox events (`mv` to
  `inbox/.claimed-<pid>/`), takes the same lock as `commit`, applies them,
  snapshots the state directory by glob (see "State-dir files" below) with
  `status.md` and commits once through the same committer internal. Without
  `--project` every project with an inbox is folded. Claims of dead pids are
  adopted by one atomic rename; recovery goes by event ID (an `applied`
  ledger written right after each effect), so no event is lost and none is applied
  twice except after a crash in the instant between an effect and its ledger
  line. Identical lines from distinct events are all kept. Emits
  `OUTCOME=applied|unchanged`, `CHANGED`, `APPLIED=<n>`, `QUARANTINED=<n>`,
  `CAPPED=<n>`, `REDACTED=<n>` (secret-pattern matches; names are not counted).
  Exit 0 done or nothing to do, 2 usage, 10 no vault or unmapped project, 20 not
  a git repository, lock wait timed out or commit failed (claimed events stay
  for the next fold). Hook callers set a short `LORE_LOCK_WAIT`.
  After a fold that changed `status.md`, `fold` runs `lore stamp --context
  headless` (no `--actor`) once per project, before the commit. When that stamp
  fails the fold keeps its writes and still commits, prints `OUTCOME=applied`,
  `CHANGED=yes` and `STAMP=failed`, writes the stamp's stderr line to stderr and
  exits 20; the events are not re-applied.

  Event file: `KEY=value` lines, one per line, `V=1`, `ID`, `SOURCE`,
  `KIND` (`log|checkpoint|progress|note`), optional `KEY`, `TS`
  (`YYYY-MM-DD HH:MM:SS`), `LINE`. Events apply in id order; within one fold the
  newest event per SOURCE+KIND+KEY wins. `log` appends `[TS] [SOURCE] LINE` to
  `session.log`; `progress` appends `LINE` to `progress.txt`; `checkpoint` adds
  `[TS] [SOURCE] LINE` to `status.md` `## Last checkpoint` (3 kept, newest
  first); `note` keeps one line per SOURCE+KEY, at most 10 per SOURCE, under
  `## Other sources`. Unparsable events and unknown kinds move to
  `inbox/quarantine/` with a `.why` file and are never committed. `inbox/` is
  listed in the vault's `.git/info/exclude`, with the rest of the local-only state
  (see "Local-only vault state" in PATH_RESOLUTION.md).

  State-dir files (for plugin authors): `fold` commits **every** regular file at
  the top level of `STATE_DIR`, whoever wrote it. A file that must stay local
  has a dotted name, or matches a pattern of `SQUAD_LOCAL_ONLY_PATTERNS`
  (`lore/hooks/lore-common.sh`; a new pattern is a change to Lore). `fold` also
  skips `*.tmp.*`, `*.err.*` and `*.stamp-err.*`. Each needs the dot on both
  sides: `x.tmp` is committed. It skips git-ignored paths and does not enter
  subdirectories. That does not make a subdirectory local: another commit can
  take its files. Remove a transient dotted file after use: an untracked one
  makes the non-forced removal of a session worktree refuse.
- `push [--vault <dir>] [--no-drop]`: pushes each `lore/*` session branch of the vault and
  opens or updates its PR (wraps `lore_vault_finish`); with `vault_auto_merge`, a
  state-only branch's PR is squash-merged too. `--no-drop` (the post-commit push
  started by `lore commit`) never drops a landed worktree. Only one push runs per
  vault (`<git-common-dir>/lore-push.lock`): a push that finds it held exits 0 with
  `OUTCOME=unchanged` and `CHANGED=no`, prints `lore: push already running; skipped`
  on stderr and writes no `lore-push-status`. Started detached by
  SessionEnd and retried by SessionStart; never run it where a wait matters.
  The vault lock is held only around the local worktree-drop step, never across
  the network. Emits `OUTCOME=applied|unchanged|failed` and `CHANGED=yes|no`.
  `unchanged` also for a local-only vault (`"vault_main": "local-only"`, or no
  `origin`), which never calls gh. Exit 0 done or nothing to push, 2 usage, 20
  not a git repository or a push or PR failure (`OUTCOME=failed`). Every run
  writes `<git-common-dir>/lore-push-status` with the keys `AT=<epoch>`,
  `OUTCOME=applied|unchanged|failed` and `REASON=<one line, empty unless failed>`;
  the next SessionStart orientation shows a `failed` status and retries.
  The auto-merge retry (every 2 s) is bounded together with the fetch by one
  `SQUAD_FETCH_TIMEOUT` (default 8 s), counted from the start of the merge step.
  Environment `LORE_NO_POST_PUSH` (any non-empty value): `lore commit` skips the
  detached `lore push --no-drop` it starts after a state-only commit; the commit is
  unchanged and the next SessionEnd/SessionStart push does the work. Set it in tests
  and for offline work.
- `map [--root <dir>] [--name <n>] [--local] [--create-vault] [--adopt]`: first contact; never
  prompts. Resolves vault and root, creates `projects/<name>/` and records the mapping
  through `lore-map.sh set` (committed through `commit`). Emits `OUTCOME=applied|unchanged`,
  `CHANGED`, `NAME`, `TARGET=tracked|local`, `ROOT` (and `TRACKED_FILES`). Exit 0 done,
  2 usage or the root is the vault, 10 a human must decide (`NEED=vault|name|migrate|jq`,
  `SUGGESTED=<name>-2` with `name`; nothing written) or the commit was refused (vault off its
  default branch), 20 resolution or I/O failure. `--create-vault` creates the vault with
  `"state_dir": ".lore"`. Every `NEED` check runs before anything is created, so an exit 10
  leaves the vault untouched. `--adopt --name <existing>` re-attaches an existing
  `projects/<name>/` (moved checkout). A mapping whose root no longer exists on disk is stale and
  is replaced (`REPLACED=<old root>`); when the old root still exists, exit 10 `NEED=owner` +
  `OWNER=<root>`, nothing written. Exit 2 when the folder does not exist.
- `project [--root <dir>]`: read-only lookup for clients that must not do first contact. Same
  resolution as `map`; writes nothing and creates no worktree. Emits `NAME`, `ROOT`. Exit 0 mapped,
  2 usage or the folder does not exist, 10 not mapped (`NEED=map`; run `/lore start`), 20 resolution failure.
- `stamp --file <path> --context in-session|headless [--actor <scheme:id>]`: the only writer of `type`,
  `generated` and `verified` in the four Lore-owned file kinds (`projects/*/status.md` -> `Project Status`,
  `projects/*/decisions.md` -> `Decision Log`, `projects/*/golden.md` -> `Golden Set`, `preferences/*.md`
  -> `Preferences`; one table in `lore-common.sh`). Non-provenance keys come byte-identical from the
  `HEAD` copy when the file is tracked (else from the file); `generated: {by: "lore/<v>", at: <RFC 3339>}`
  moves only when the body or those keys differ from `HEAD` (always outside a git repository); `verified`
  holds one event per actor: `in-session` adds `human:<id>` from the `human` key of `lore-config.json`
  (none without the key), `headless --actor <scheme:id>` adds that actor. Surviving `generated` and
  `verified` come from the file on disk, falling back to the `HEAD` copy. A file with no block gets one.
  Emits `OUTCOME=applied|unchanged`, `CHANGED=yes|no`, `GENERATED_MOVED=yes|no`. Exit 0 ok, 2 usage
  (`--actor` with `in-session`, a path outside the four patterns), 10 file missing, 20 the base
  frontmatter is not a block of `key: value` lines (nothing written) or the write failed. The helper
  `lore_generated_at <file>` (lore-common.sh) prints `generated.at`, else the body line
  `Last updated: YYYY-MM-DD HH:MM` as RFC 3339 with the local offset, else nothing.
- `version`: emits `VERSION=<plugin version>` (`unknown` when not found), exit 0.
- `resolve`: prints the `path-resolve.sh` lines unchanged (`VAULT_PATH`, `PROJECT_ROOT`,
  `DISPLAY_NAME`, `SQUAD_DIR`, `TRACKER_MODE`, `STATE_DIR`). Takes no flags (exit 2 on any argument).
- `progress append --issue <ID> --line <text>`, `progress log --source <name> --line <text>`,
  `progress where --file progress|log`: the progress.txt and session.log writes
  (`lore/hooks/lore-progress.sh`). Emits `OUTCOME=applied|unchanged` and `CHANGED=yes|no`
  (`where`: `FILE=<path>`). Exit 0 ok, 2 usage (no sub-verb, unknown sub-verb, `where --file` other
  than `progress|log`), 10 no project mapped or the vault is off its default branch in direct mode,
  20 resolution or I/O failure.
- `migrate links [--apply] [--vault <dir>]` (#683): one-time, dry-run-first move of `[[p]]` / `[[p|t]]`
  wikilinks to root-relative `[t](/p.md)`. Targets resolve relative to the file, then the vault root,
  then a unique case-insensitive basename; anchors, non-`.md` targets, spaced paths, embeds, code and
  ambiguous or unresolved links stay as they are. Stdout: `OUTCOME=dry-run|applied|unchanged`,
  `CHANGED`, the counts `CONVERTED UNRESOLVED AMBIGUOUS EMBEDS SKIPPED_CODE ANCHORED NONMD SPACED`,
  then `REPORT=<KEY> <file>:<line> <raw link>` per link not converted. Exit: 0, 2 usage, 10 no vault
  or (with `--apply`) another `lore/*` worktree or open `lore/*` vault PR exists (`BLOCKER=` lines),
  20 I/O, commit or `gh` failure. `--apply` makes one `[lore] migrate links` commit.
- `migrate okf [--apply] [--vault <dir>]` (#656): one-time migration of the existing Lore-owned files
  (the four `stamp` path patterns, every project) to the OKF frontmatter; never run by a hook. Per file:
  adds `type` (the `stamp` table) and `generated: {by: "lore/<v>", at}` (`at` from status.md's `Last
  updated: <date time>` line, else the file's last commit time, else its mtime, RFC 3339 with the local
  offset), renames `project` to `x-lore-project` (both present: `project` is dropped), drops status.md's
  `Last updated` line, creates a block for a file without one; an existing `type`, `generated` or
  `x-lore-project` is never overwritten and `verified` is never written. Without `--apply` nothing is
  written. Stdout: one `PLAN=<path>|<change>` line per change (`add-frontmatter`, `add-type <value>`,
  `add-generated <at>`, `rename-key project`, `drop-key project`, `drop-line Last updated`, or `skip
  malformed-frontmatter` for a file `lore check` reports as `FRONTMATTER_INVALID`, which is left
  byte-identical and named on stderr), then `OUTCOME=applied|unchanged`, `CHANGED=yes|no`. `--apply` plans
  every file before it writes, then commits through `lore commit --project <n>` per project and
  `--vault-level` for `preferences/`. Exit 0 ok (also with skipped files), 2 usage (target other than
  `okf`), 10 no vault or not a git repository, 20 a write or commit failed (written files on stderr).
- `checkpoint --note <line>`: records one checkpoint event, the same as the SessionEnd hook's `--note`
  (folded into `status.md` later). Exit 2 without `--note <line>`.
- `checkpoint --result "<match>" "<line>"` (#700): records a result on one `## Next` item of the current
  project's `status.md`. `<match>` is a fixed string that must be found in exactly one `ACTION:` line. It
  writes `RESULT: [YYYY-MM-DD] <line>` as one line directly under that `ACTION:` line, after any `RESULT:`
  lines already there (before a `CONTEXT:` line), then `lore stamp` and a commit through `lore commit`.
  Stdout is empty. Exit 0 written and committed, 2 empty or missing `<match>`/`<line>`, 10 refused with
  one stderr line and nothing written (zero or several matches, with the count; no vault, mapping or
  `status.md`; vault checkout off its default branch), 20 written but the stamp or commit failed.
- `checkpoint --rebuilt <epoch>` (#775): records `<epoch>` as the current project's last status rebuild.
  `lore recover` calls it only after its commit exits 0, or when the vault has no repo. `<epoch>` is read before the evidence.
  Stdout is empty. Exit 0 written. Exit 2 missing, non-numeric or future `<epoch>`. Exit 10 no vault
  or mapping. Exit 20 write failed. Only exit 0 writes.
- `tidy [--vault <dir>] [--merge [<repo>#]<n>]...` (#816): cleanup without a checkpoint; runs `lore-tidy.sh`.
  Writes nothing to `status.md`, `decisions.md` or `session.log`. Stdout: `TIDY_PR=`, `TIDY_MERGED=`,
  `TIDY_WT=`, `TIDY_BRANCH=`, `TIDY_UNCOMMITTED=`, `TIDY_NEEDS=`, `TIDY_NOTE=` detail lines and one
  `TIDY_ROW=<repo>|ready|waiting|removed|uncommitted|needs` per repo, then `OUTCOME=applied|unchanged`
  and `CHANGED=yes|no`. Removes worktrees and deletes branches only when the PR is merged or closed
  (by tip) and the worktree is clean; merges only a named, approved, green, mergeable PR. Exit 0, 2 usage,
  20 vault resolution failed.
- `break [--vault <dir>] [--timeout <s>] [--close] [--resume <project>=<text>]... [--merge [<repo>#]<n>]...` (#817):
  the user is leaving; runs `lore-break.sh`. Asks every worker session (through the runner interface,
  `lore-runner.sh list|ask|stop`, tmux until #815) to save and answer within `--timeout` (default 60 s);
  an unanswered or attached session is `unknown` and never closed. Runs `lore tidy` (settled state only),
  writes one `checkpoint` event `break <YYYY-MM-DD HH:MM>: <text>` per `--resume` project (none when that
  minute's line exists), folds and pushes. With `--close` (end of day) a worker that answered SAVED is
  stopped. Stdout: `BREAK_WORKER=<session>|saved|unsaved|unknown|<detail>|open|closed`,
  `BREAK_CHECKPOINT=<project>|written|skipped|failed|<reason>`, the `TIDY_*` lines, `BREAK_VAULT=<uncommitted
  files>|<unpushed commits>`, `BREAK_NEEDS=<what is left>`, `BREAK_SAFE=yes|no`, then `OUTCOME=applied|unchanged`
  and `CHANGED=yes|no`. `BREAK_SAFE=yes` only when the vault (checkout and worktrees) has no uncommitted file,
  no commit on a local branch that no remote has, and no worker is unsaved or unknown. A direct-mode vault's
  default branch is not pushed by Lore, so its commits show as unpushed. Exit 0, 2 usage, 20 vault resolution failed.
  `lore-runner.sh` is not a public verb: only Lore scripts call it, and it is the only Lore file that runs tmux.
  `lore-checkpoint.sh` with any argument other than `--note`, `--result` or `--rebuilt` exits 2 and writes nothing (a
  probe such as `--help` must not run the SessionEnd hook).
  Staleness (#775): the SessionEnd hook measures commits and checkpoint lines against the last successful
  rebuild, `<vault>/projects/<name>/<state>/last-rebuild` (epoch seconds; per machine, git-ignored). Only a
  rebuild whose `status.md` is committed writes it, with the time read before the evidence. A committed
  `lore recover` writes it too, through `checkpoint --rebuilt`. A missing file
  falls back to `generated.at`; a value that is not a past time forces one more rebuild.
- `notes [<project>] [--all] [--propose] [--vault <dir>]` and `read <file>[#<anchor>] [--rules] [--vault <dir>]`
  (#822): read the vault in layers; run `lore-notes.sh`. Both only read. `notes <project>` prints one
  `NOTE=<path>|<description>|<links out>|<links in>` line per note (no note text), then
  `NOTES_TOTAL=<shown>|<cold hidden>`; `notes` alone prints `NOTE_PROJECT=<project>|<shown>|<cold hidden>|<description>`
  per project; `notes --propose` prints `NOTE_PROPOSE=<path>|<text>` per hot note that needs a
  description and has none, and writes nothing. The cold tier (digests, briefs, `archive/`, decision
  archives, `.squad/prd/archive`, `.squad/adr`) is decided by `lore_note_is_cold` in `lore-common.sh`, the one filter
  for every verb that lists notes; `--all` includes it. `notes` and `read` emit no `OUTCOME` or `CHANGED`
  (they change nothing). Exception for `read`: stdout is the text of the note section (or of the active
  `[rule]` entries with `--rules`), not KEY=value lines. An unknown anchor exits 2 and prints
  `ANCHOR=<id>|<level>|<heading>` lines on stdout, one per anchor that exists. Exit 0, 2 usage or unknown
  anchor, 10 no such file, 20 vault resolution failed. `vault-check.sh check` adds the warning
  `NOTE_DESCRIPTION_MISSING=<n> <first file>` with `--all` or `--descriptions`; it never changes the exit code.
- `view [--cold] [--no-open] [--out <file>]`, `links <file>`, `near <file> [--depth <n>]`, `find <text>` (all with
  `[--cold] [--all] [--vault <dir>]`, #821) run `lore-view.sh`. The index (tab-separated, in
  `$LORE_VIEW_DIR` or `~/.cache/lore/view/<hash>`, never in the vault) is built from `lore_link_table`
  (`lore-links.sh`: code-aware extraction plus `lore_link_resolve`, the same table `lore check --links`
  and `lore notes` read) and `lore_note_is_cold`. `view` prints `VIEW_PAGE=`, `VIEW_NODES=`, `VIEW_EDGES=`,
  `VIEW_BROKEN=`, `VIEW_OPENED=yes|no`. The queries print one line per result: `LINK_OUT=<path>|<title>`,
  `LINK_IN=<path>|<title>`, `LINK_BROKEN=<target>|<line>`, `NEAR=<distance>|<path>|<title>`,
  `FOUND=<path>|<title>|<type>`; at most 50 unless `--all` (the rest is counted on stderr); cold notes only
  with `--cold`. They rebuild the index when a note is newer than it or the note count changed. Exit 0, 2 usage,
  10 not a note of the vault, 20 vault or python3 failed. `vault-check.sh check` adds the warning
  `BROKEN_LINK=<file>:<line> <target>` with `--all` or `--links` (a CommonMark link to a `.md` note that does not
  resolve, outside code); it never changes the exit code.
- `next [--all] [--human] [--vault <dir>]` (#814) runs `lore-next.sh`: the open ACTION and RESULT lines of the
  `## Next` section of every active project's `status.md`, read-only. Prints `NEXT_PROJECT=<project>|<lines>`
  per project, `NEXT=<project>|<ACTION|RESULT>|<owner|agent|->|<date>|<text>` per line (text last, may hold `|`;
  date is the leading `[YYYY-MM-DD]` or empty; `owner` = an ACTION starting with a name from the `owner` key of
  `lore-config.json`, a string or a list, default `Owner`; `agent` = any other ACTION; `-` for a RESULT) and
  `NEXT_TOTAL=<projects>|<lines>`; no `OUTCOME` or `CHANGED`. Skips projects tagged archived or paused, projects
  named in the `clients` list of `lore-config.local.json` (else `lore-config.json`), local-only projects, and `ACTION: None...` lines, unless
  `--all`. `--human` prints the grouped view instead (text, not under this contract). Exit 0, 2 usage, 20 vault
  resolution failed. The generated `## Next across the vault` section of `index.md` is the same collection in
  plain text (`index_set_next`, sourced by `vault-check.sh` and `lore-checkpoint.sh`), written wherever the index
  rows are, byte-identical when nothing changed. The SessionStart orientation adds one `Vault focus` line when
  `brief.critical_path` of `lore-config.json` names a vault note.
- `brief [--vault <dir>] [--today YYYY-MM-DD] [--no-gh]` and `brief --check <file>` (#826) run `lore-brief.sh`, read-only,
  built on `lore next`: the inputs of the start-of-session brief. Prints `BRIEF_MAX_LINES=<n>`, `BRIEF_WINDOW_DAYS=<n>`,
  `BRIEF_TODAY=<date>`, then `BRIEF_CRITICAL_PATH=<note>` with `BRIEF_CP_ITEM=<text>` and
  `BRIEF_CP_OWNER=<project>|<date>|<text>` (only when `brief.critical_path` names a note of the vault),
  `BRIEF_DUE=<project>|<ACTION|RESULT>|<owner|agent|->|<date>|<text>` (dated, due by today + window, overdue
  included), `BRIEF_OVER_BUDGET=<project>|<words>`, `BRIEF_WORKTREE=<repo>|<branch>|<MERGED|CLOSED>` (never removed
  here; `lore tidy` does that) and `BRIEF_TOTAL=<cp owner actions>|<due>|<housekeeping>`. Config keys under `brief` in
  `lore-config.json` (all optional): `critical_path`, `exclude` (list), `window_days` (21), `max_lines` (15). Archived,
  paused, client, local-only and excluded projects are left out. `--check <file>` prints `BRIEF_LINES=<n>|<max>` and
  exits 10 when the file has more than `max_lines` non-blank lines. Exit 0, 2 usage, 10 over budget (`--check`), 20
  vault resolution failed.
- `index-path [--vault <dir>]` prints `INDEX_PATH=` (`index.md`, else a legacy upper-case index, #657).
- `pr commit "<message>" <path>...` (`vault-pr.sh commit`): commits for one project, whatever the
  cwd. A write in the checkout goes to the project the paths name, else to the cwd's. Another
  project's session worktree is then left alone.
  When the checkout holds no write, the named project's worktree wins, then the cwd's. Else the one
  other project whose worktree holds the write gets the commit. When several others hold it, nothing
  is committed.
  `OUTCOME=applied` `CHANGED=yes`: this call made a commit and no path is left. Else
  `OUTCOME=unchanged`, and stderr names each path left and where it was looked for.
  `unchanged` with `CHANGED=yes` means "some paths were committed, stderr names the rest".
  `unchanged` with `CHANGED=no`: nothing was committed.
  A path written only in other worktrees counts as left. An edit of a path that this call commits,
  in another project's worktree, does not.
  Exit 0, 2 usage, 10 no project, 20 refused or failed commit.
- `decide`, `check`, `status-seed`, `journal-pointer`, `pr`: run `lore-decide.sh`, `vault-check.sh`,
  `lore-status-seed.sh`, `lore-journal-pointer.sh` and `vault-pr.sh` with every argument passed
  through verbatim; stdout keys and exit codes (0/2/10/20) are those of the wrapped script.
  `check` run from the vault root with no `--project` is vault-wide (#825); its OKF findings cover every
  note outside the ignore list, and `--fix` writes only notes that are git-tracked, not ignored and free of uncommitted changes (fail closed: an untracked, dirty or ignored note, or a vault with no git, is report-only).
  `check --fix` commits one scope at a time (each project, then `_vault` for vault-level files). When a
  commit is refused or fails (#810), the other scopes are still committed. Stdout then holds only their
  fix results (`FIXED_*`, `INDEX_ROW_HEALED`, `DECISIONS_APPLIED_INVERSE`). It also holds one
  `COMMIT=<project|_vault>` per commit made. It holds no findings, `VAULT_SCOPE`, `OUTCOME` or
  `CHANGED`. Stderr names each failed scope and where its fixes are left uncommitted. The exit is 10
  or 20 (the first failure's). A non-zero exit is never a full result.
  `decide` (#820) prints the target before it writes: `TARGET=projects/<slug>/decisions.md`,
  `TARGET_SOURCE=flag|mapped-cwd` and, when `--project` names another project than the one the cwd
  maps to, `NOTE=cwd maps to <A>`. Exit 2 (nothing written, nothing committed): `--project` names no
  known project (`lore: unknown project: <slug>` plus the closest known slugs on stderr), or no
  `--project` was given and the cwd maps to no project (the vault root); `--project second-brain` is
  always accepted. A caller that runs from the vault root passes `--project`.

These verbs are the only squad-to-Lore interface: squad code calls `lore <verb>` (through the
shim), never a file under `lore/hooks/` by path. `lore --help` and an unknown verb (exit 2)
print the usage line listing them.

### The shim and the client calling convention

The lore plugin owns the shim: its SessionStart hook (`lore/hooks/lore-env.sh`, #597) writes
`${XDG_DATA_HOME:-$HOME/.local/share}/lore/bin/lore`, a few lines carrying `LORE_OWNER=lore`,
`LORE_VERSION=99.0.0` (a sentinel above every agent-squad version, so the 1.26.x installer never
replaces it), `LORE_REAL_VERSION=<lore version>` and `LORE_PLUGIN_DIR=` before an `exec` of the
plugin's `hooks/lore`. Replacement rule: a shim without `LORE_OWNER=lore` is replaced whatever
its version; between Lore-owned shims the higher `LORE_REAL_VERSION` wins (equal refreshes; a
missing one counts as 0). It is written to a temp file and `mv`d. Nothing is added to PATH;
`lore-env.sh` exports `LORE_BIN` (the shim path) through `CLAUDE_ENV_FILE`, and
`claude/core/hooks/squad-env.sh` exports `LORE_BIN` and `LORE_STATE_DIR` from the same fixed path
but never writes the shim. On a first session the two plugins' SessionStart hooks run in
parallel: `squad-env.sh` retries `squad-lore resolve` for up to 5 seconds while the shim is
missing; still missing, it exports nothing and prints the fix message as SessionStart context
(no late export; the skills' fallback line runs `squad-lore resolve` on the next Bash call).
`SQUAD_ENV_SHIM_WAIT` (integer seconds, default 5; anything else falls back to 5) is a test-only override of that wait.

If the plugin directory the shim points at is gone, `lore event` still exits 0
silently (the client contract); every other verb prints `lore: plugin not found
at <dir>` to stderr and exits 20. Between two Lore checkouts, the higher `LORE_REAL_VERSION` wins and the same version replaces. `LORE_BIN` is not exported
when neither `XDG_DATA_HOME` nor `HOME` is set.

Clients (other plugins' hooks, headless runs) call it as below. A missing shim
means do nothing: exit 0, write nothing.

```bash
LORE="${LORE_BIN:-$HOME/.local/share/lore/bin/lore}"
[ -x "$LORE" ] || exit 0
"$LORE" <verb> ...
```

### `squad-lore` and `squad_lore`

`claude/core/hooks/squad-lore <verb> [args]` (and the `squad_lore` function in
`squad-common.sh`, which calls it) is the one way squad code calls Lore. It runs the shim at
`${XDG_DATA_HOME:-$HOME/.local/share}/lore/bin/lore` with the arguments; stdout, stderr and the
exit code pass through unchanged. Before running it, it reads the shim's `LORE_PLUGIN_DIR` line
(quoted or bare). One rule (#622): the shim file is the only source. `squad-lore` does not read
`LORE_BIN` (that variable is for third-party clients, which call the shim directly) and no
`LORE_PLUGIN_DIR` environment variable overrides the line in the file; a shim that keeps a
`LORE_PLUGIN_DIR=` line, as the step-2 shim does, keeps this behaviour. When the shim file is missing, or that directory has no executable
`hooks/lore`, it exits 20 with one stderr line: `lore plugin not installed or not enabled:
install or enable the lore plugin, then run /lore start`. This holds for every verb, `event`
included, so a squad write is never dropped silently; third-party clients that call the shim
directly keep the `event` no-op.

## `squad-graph.py` without Lore (#622)

Every verb that resolves paths (`extract`, `diff`, `check`, `event`, `render`) exits 20 when Lore
is missing, with the `squad-lore` fix message on stderr. This is intended, read-only verbs
included: the graph cache and output live in the vault, so there is nothing to read or write
without it. Only when the session env already names the project (`SQUAD_PROJECT_ROOT`,
`SQUAD_DIR`, `SQUAD_VAULT_PATH`) and no vault session worktree exists is Lore not called, and the
verb runs.  `extract`, `diff`, `check` and `event` call the resolution once, after parsing
and validating their flags and before they read any flag's path. `render` calls it only when it
needs the vault: with neither `--graph` nor `--diff` it resolves the default graph and page
locations, and with either flag it does not call the resolution at all.

## Exception: `squad-stats.py report`

A `gh` failure while reading PR outcomes does not exit 20: the report is
written without its GitHub section, `QUALITY=gh-error` is emitted and the
exit code is 0. The report is still useful without that section. `collect`
and every other failure follow the contract above.

## Exception: `ste-lint.py`

`claude/core/hooks/ste-lint.py --file <path> [--glossary <file>] [--banned <file>]
[--procedure-headings <a,b>] [--profile prompt]` (standard library only) lints a Markdown document
against the ASD-STE100 rules code can check: `procedure-length`,
`description-length`, `passive-procedure`, `banned-word`, `glossary-synonym`.
It emits `FINDING=<rule>|<line>|<sentence>|<suggestion>` per finding, then
`FINDINGS=<n>`, `GLOSSARY=<path|none>` and `OUTCOME=clean|findings`. It does not
emit `CHANGED`: it writes nothing. Exit 0 clean, 10 findings, 2 usage, 20
unreadable input. It never resolves paths: callers pass `--glossary`; without
it, or when the file is missing, `GLOSSARY=none` and only `glossary-synonym` is
off. The default banned list is `claude/core/hooks/ste-banned.txt`. The STE
dictionary is not shipped.

`--profile prompt` lints agent prompt prose; without `--profile` the stdout and
exit codes are unchanged. Findings (exit 10): `glossary-synonym` (needs
`--glossary`, normally `claude/core/prompt-glossary.md`), `banned-word`,
`non-imperative-step` (replaces `passive-procedure`). Warnings never change the
exit code: `procedure-length`, `description-length`, `multi-instruction`, printed
as `WARN=<rule>|<line>|<sentence>|<suggestion>` after the findings, with
`WARNINGS=<n>` after `FINDINGS=<n>`. `FINDINGS=` and `OUTCOME=` ignore warnings.
A sentence with because, so, so that or since is exempt from the warnings. Modal
words are never findings. A step list is any numbered list under any heading plus
bulleted lists under the procedure headings. A glossary that defines a term twice
exits 2 with the term on stderr; an unknown `--profile` value exits 2.

## Exception: `prompt-audit.py`

`claude/modules/prompt-audit/hooks/prompt-audit.py <verb>` (standard library only) is one script with
verbs. The verbs `load`, `dups`, `report`, `budget`, `instr`, `protect`, `judge-parse` and `fix-gate` exist. `load --plugin-root <dir> [--config <load-classes.json>]
[--budget <prompt-budget.json>]` reads `plugin.json` and the skill and agent frontmatter, and estimates
tokens as `ceil(characters / chars_per_token)` with no network. Stdout: `FILE=<path>|<class>|<est_tokens>|<weight>|<weighted>`
(class `always`, `preloaded`, `invocation` or `ralph`), `CTX=<context>|<path>`, `CLASS_TOTAL=<class>|<tokens>|<weighted>`,
`ALWAYS_LOADED=<tokens>`, `RALPH_WEIGHTED=<weighted>`, `UNMEASURED=<hook script>` per runtime hook, then
`OUTCOME=ok`. It writes nothing, so it emits no `CHANGED`. Exit 0 ok, 2 usage, 20 unreadable
`plugin.json`, config or budget; exit 10 is not used.

`dups --plugin-root <dir> [--config <load-classes.json>] [--budget <prompt-budget.json>]` runs `load`
as a subprocess, reads its `CTX=` lines and compares the sentences of each prompt file (frontmatter,
fenced code and headings skipped) by Jaccard similarity of word shingles, with `near_duplicate_jaccard`
and `shingle_size` from the config. Stdout: `DUP=<waste|drift|intentional>|<path:line>|<path:line>|<similarity>`
(two decimals; `waste` when the two files share a load context, else `drift`; `intentional` when either
sentence follows `<!-- prompt-audit:repeat-ok <reason> -->`), `IGNORED_ANNOTATION=<path:line>` for an
annotation without a reason, `DUPS=<n>` (all DUP lines) and `OUTCOME=ok`. It never edits a file and
emits no `CHANGED`. Exit 0 ok, 2 usage, 20 unreadable input or `load` exit 20.

`instr --file <path> [--prefix B|A]` lists each behaviour-bearing sentence, list item or table row
(frontmatter, fenced code and headings skipped). Stdout: `INSTR=<prefix><n>|<line>|<form>|<text>` in file
order (default prefix `I`; `|` in the text becomes `/`), `INSTRS=<n>`. A unit has one form label; when
several forms match the most specific wins, in this order: `table-rule` (row of a table whose header names
a rule, step, verb, key, exit or action), `contract` (`KEY=` token, exit code or backtick command),
`output`, `quantity`, `condition`, `modal`, `imperative` (first word is a known verb). Exit 0, 2, 20.

`protect --before <file> --after <file> [--patterns <file>]` compares protected spans (kinds `code`,
`path`, `command`, `tool-name`, `template`, `quoted`, `frontmatter`, `lint-pattern`, `modal`) as multisets;
a span removed, changed or added counts. Lines that match a regex of `protected-patterns.txt` (module root,
kept by hand from the `squad-lint.sh` greps) are `lint-pattern` spans. Stdout:
`PROTECTED_TOUCH=<line>|<kind>` per touched span, `TOUCHED=<n>`. Exit 0 nothing touched, 10 a span
touched (run it before the judge; on 10 the judge is not called), 2 usage, 20 unreadable.

`judge-parse --before <instr file> --after <instr file> --judge <file>` checks the output of the
`instruction-judge` agent: every before-id exactly once with `same`, `weakened` or `dropped`; an
after-id at most once, only with `added`; no other line. Stdout `VERDICT=pass|block`, `BLOCKED=<n>`
(every result that is not `same`); a block is exit 0. Exit 10 with `REASON=<text>` for malformed output
(missing before-id, duplicate, unknown id or value, `added` on a before-id, other value on an after-id),
2 usage, 20 unreadable. Tests: `scripts/test-prompt-audit-instr.sh`.

`fix-gate --original <file> --rewritten <file> --judge1 <file> --judge2 <file>` is the deterministic gate of
`/prompt-audit fix`. It runs the `protect` check first (a touch gives `GATE=block`, `REASON=protected`, and
no judge file is read), then `judge-parse` logic on both judge files over the `instr` sets of the two
files, and compares the two runs. Stdout `GATE=pass|block`; on block one `REASON=` in this order:
`protected`, `disagreement` (the runs differ), `weakened`, `dropped`, `added`. A block is exit 0. Exit 10
with `REASON=<text>` for malformed judge output, 2 usage, 20 unreadable. Tests: `scripts/test-prompt-audit-fix.sh`.

`budget --plugin-root <dir> [--budget <prompt-budget.json>] [--config <load-classes.json>]` runs `load` as a
subprocess and compares `ALWAYS_LOADED` with `always_loaded_budget_tokens` in `prompt-budget.json`. Stdout:
`ALWAYS_LOADED=<tokens>`, `BUDGET=<tokens>`, the `CLASS_TOTAL=` lines of `load`, `RALPH_WEIGHTED=<tokens>`,
`WARN=ralph-weighted|<value>|<limit>` only when `ralph_weighted_warn` is set (null means none) and the
weighted total is above it (a warning never fails), then `OUTCOME=within|over`. Exit 0 within, 10 over
with `REASON=over-budget`, 2 usage, 20 unreadable input or `load` exit 20. CI runs it on every pull request
(`.github/workflows/ci.yml`, no path filter); raising the budget is an explicit commit to
`claude/core/prompt-budget.json`. Tests: `scripts/test-prompt-audit-budget.sh`.

## The `ste.sh` verb

`claude/modules/readiness/hooks/ste.sh lint --file <path>` runs `ste-lint.py` on
`<path>` with `--glossary` set to the `glossary` key of `<SQUAD_DIR>/config.json`
(relative to `SQUAD_DIR`; default `glossary.md`); the flag is left out when the
file is missing. Its stdout and exit code (0 clean, 10 findings, 2 usage, 20
failure) pass through. A project that does not resolve: exit 10,
`REASON=not-configured`, the hint on stderr. It writes nothing and never reaches
a tracker. Archy calls it for ADR stubs. It replaces `ready.sh lint` (#587).
Tests: `scripts/test-ste-sh.sh`. Lint check 18 keeps module skills and agents off
tracker CLIs and MCP tools, including quoted and variable-prefixed paths
(`"$HOME/bin/gh" issue`); check 19 needs a `lint:web-ok` reason with a letter or digit:
`scripts/test-squad-lint-tracker.sh`.

## The `create-ticket` verb

`claude/core/hooks/create-ticket --draft <file> --batch-dir <dir> [--config <file>] [--blocked-label <label>] [--extra-labels <file>]` creates one
ticket from a draft (#542; ADR-0002, ADR-0003). Chisel writes drafts and calls it per draft in
topological order; Chisel itself runs no tracker CLI. The tracker comes from the config
(`--config`, else `<SQUAD_DIR>/config.json`, default `github`) and selects
`trackers/<tracker>/create-ticket.sh`.

- Input: a draft (`draft` schema; a bad file exits 2) and `<batch-dir>/created.json`
  (`{"batch_id": ..., "created": {"<draft_key>": {"key": ..., "url": ...}}}`; missing means empty,
  `batch_id` the directory name). The readiness result is read from the file next to the draft,
  `<draft dir>/<draft basename without .json>.readiness.json`.
- Guards, in order, the first failing one stops the run with nothing created: the draft key is
  already in `created.json` (`OUTCOME=exists`, exit 0, no call, nothing resolved); `apply` is on
  (exit 10 `apply-off`); the mode is connected (exit 10
  `not-connected`); the tracker has a create verb (exit 10 `no-create-verb`; Jira has none in this
  cut); `meta.parent` and each `meta.blocked_by` draft key is in `created.json` (exit 10
  `dependency-not-created`).
- Labels at creation: `meta.labels`, `meta.review_label` (unless empty or `none`) and, when the
  readiness verdict is `blocked`, the blocked state label (`--blocked-label`, else `blocked`; Chisel passes
  `state_labels.blocked` from its config, core opens no module config, ADR-0006). The issue does
  not exist yet, so `squad-labels.sh` cannot apply it. File missing or invalid: no label,
  `READINESS=missing`. `--extra-labels <file>` (one label per line, blank lines ignored) adds
  every listed label to the others, deduplicated; without the flag nothing changes. A missing or
  unreadable file exits 2 and creates nothing.
- GitHub: `gh issue create --title --body [--parent <n>] [--blocked-by <n>,...] [--label <l>]...`
  (`--repo` only when the config sets `github.repo`), then `gh project item-add <number> --owner
  <owner> --url <url>` when `meta.project` (`<owner>/<number>`) is set. Writes go through
  `squad_gh_write_out` / `squad_gh_write`. A failed item-add prints `PROJECT_ADD=failed` and a
  warning but exits 0: the issue exists and stays recorded.
- `created.json` is rewritten (temp file, then rename) after each created ticket, so a partial run
  leaves it consistent and a re-run skips the created drafts.
- Stdout: `KEY`, `URL`, `READINESS=ready|blocked|missing`, `PROJECT_ADD=added|failed|skipped`,
  `OUTCOME=created|exists`; `REASON=` on a refusal or failure. Exit 0, 2, 10, 20.
- `create-ticket --preflight --batch-dir <dir> [--config <file>]` runs the same apply, mode and verb
  guards, then `trackers/<tracker>/preflight.sh` (GitHub: gh installed and logged in, version
  >= 2.95.0, `project` token scope and each draft's project reachable; reads only). `OUTCOME=ready`
  exit 0; 10 refused; 20 a check failed (`REASON=`).

Tests: `scripts/test-create-ticket.sh`. The gh shim accepts `issue create` and `project item-add`
only with `GH_SHIM_CREATE=1` and `GH_SHIM_COUNTER=<file>` (see its header); otherwise it is the
write-failing shim.

## Contract schemas v0

`claude/core/schemas/` holds the JSON documents Readiness exchanges
(`issue-shape`, `readiness-result`, `draft`), each with `$id`
`<name>/v0` and `additionalProperties: false` at every level except
`issue-shape.fields`, a string-to-string map
(`"additionalProperties": {"type": "string"}`). Version 0 is unstable until 10
real tickets have used it. Issue shape and draft carry no `schema_version`;
their version is in `$id`.

`claude/core/hooks/squad-validate.py --schema <name> --file <path>` (standard
library only) emits `OUTCOME=valid|invalid` and, when invalid, `ERROR_PATH=`
in `$.a[0].b` form: the path of the offending value, or of the missing or
unexpected key. Exit 0 valid, 10 invalid, 2 usage, 20 unreadable.

`snapshot_sha256` (readiness result) is the SHA-256 of the issue-shape JSON
serialized with `json.dumps(sort_keys=True, separators=(',', ':'),
ensure_ascii=False)`, encoded UTF-8, as lowercase hex. The helper
`snapshot_sha256(path)` in `claude/core/hooks/squad_pylib.py` computes it.

## Idempotency

Re-running an applied transition exits 0 with `OUTCOME=unchanged`.
Re-recording an existing checklist line exits 0 with `unchanged` and adds
no duplicate.

## Mode and `--handoff`

Scripts resolve mode by running `squad-lore resolve` (`TRACKER_MODE`), never
by re-parsing config. In detached mode scripts make zero `gh` calls,
reads included, and `squad_gh_write` refuses with 20. `--handoff <path>`
is required in detached mode and ignored in connected mode.

## Library

Function return codes (the header of `squad-common.sh` is authoritative):

| Function | Returns |
|---|---|
| `squad_resolve` | 0 / 20 |
| `squad_gh_write` | 0 / 20 (gh stdout is redirected to stderr) |
| `squad_gh_write_out` | 0 / 20 (gh stdout goes to the file named first) |
| `squad_apply_on` | 0 with `true`/`false` on stdout / 1 invalid config |
| `squad_record_local` | 0 changed / 1 unchanged / 20 I/O error |
| `squad_emit` | 0 / 2 |

`squad_fail <code> <reason>` writes the reason to stderr and exits.

The 1 from `squad_record_local` is library-only and is never a script exit
code; the script exit codes remain 0/2/10/20 above. Callers under `set -e`
must guard it, because a return of 1 aborts them:
`squad_record_local ... || rc=$?`.

### `squad-run.sh` (#593)

`claude/core/hooks/squad-run.sh run-write|run-row|run-rename|run-status|env-write|where`: the
`ralph-run.md` and `cody-checkpoint.env` state. Reaches the vault only through `squad_lore`
(`lore root`, `lore progress append`, `lore event`) and sources nothing under `lore/`. Writes go under
the `STATE_DIR` of `lore root` (session worktree in a PR-mode vault), starting from the
`lore root --read` copy when the write root has none; the next `lore fold` snapshot-commits them. Arguments, `OUTCOME` /
`CHANGED` keys and exit codes of the `run-*` verbs are those of the former `squad-progress.sh`.
`where --file run|env` emits `FILE=<path>` (exit 2 without `--file`): the write root's copy first
(as `squad-progress where` did), the read root's copy only when the write root has none, so a
vault checkout off its default branch (no write root, exit 10 from `lore root`) still answers from
the read root.

`run-write`, `run-status`, `run-row` and `run-rename` each emit one `progress` event; an
`unchanged` call emits none. The event is emitted before the state file changes (#765). It goes to
the vault inbox that `lore fold` reads, never to the inbox of a session worktree. Each verb builds
the new file in a scratch copy and renames it into place last. A refused event is exit 20: state
file and `progress.txt` are unchanged, and a retry runs the full step. A write that fails after
the event is also a non-zero exit (20 for the state file, the `lore progress` code for the
progress line), with the state file unchanged. The event then stays. A retry is safe and emits it
again: `lore fold` keeps only the newest of the same source, kind and key in one batch; otherwise
(`run-write` and `run-status` have no key) the line appears twice in `progress.txt` and
`events.log`, which changes no state.

`run-rename` emits, appends the progress line (which `lore progress` does not repeat), then
renames; a retry completes a partial call. Every row sharing the old `Branch`
(a group or chain, #888) gets the new `Branch`, `Head` and, when given, `Base`. Every invocation resolves once
(`lore root --read` and `lore root`, one call each; `lore resolve` only when `run-rename` needs the
project root for the Head sha); `run-rename` edits its rows in the same process. `env-write --from <file>`
replaces `cody-checkpoint.env` atomically (temp file, then `mv`); emits `OUTCOME=applied|unchanged`,
`CHANGED`, `FILE=<target>`. Exit 0 ok, 2 usage (including an extra argument), 10 precondition
(`REASON=no-project` from `lore root` exit 10, or no `ralph-run.md` / row / column), 20 Lore missing
(the `squad-lore` fix message), unreadable `env-write` source, or I/O failure. `squad-progress.sh`
was deleted in #595; its callers use `squad-lore progress` and `squad-run.sh`.

## Plugin release scripts (#600)

`scripts/plugin-version-bump.sh`, `scripts/plugin-version-guard.sh` and
`scripts/plugin-release-tag.sh` serve `plugin-version.yml` and `plugin-version-guard.yml`.

- `plugin-version-bump.sh --files-from <file|-> [--skip <plugin>]...` (targets mode) reads changed
  file names and prints `TARGETS=<space-separated names>` (`agent-squad` for `claude/`, `lore` for
  `lore/`, both when both changed, empty when neither), plus `CHANGED` and `OUTCOME=applied|unchanged`
  (applied when `TARGETS` is not empty). `--tags "<tag names, one per line>"` skips a plugin with no `<plugin>--v*` tag in
  the list (first release: never bumped before its first tag); `--skip <plugin>` skips one by name. The `--version/--labels` mode is unchanged. Exit 0, 2 usage.
- `plugin-version-guard.sh --plugin agent-squad|lore` (default `agent-squad`) selects the manifest in the
  hand-edit mode (exit 10 on a hand edit; a manifest absent at the merge-base is a skip, so creating
  `lore/.claude-plugin/plugin.json` is allowed). `--check-tag --plugin <name> [--tag <tag>]
  [--marketplace <file>]` compares the latest `<name>--v*` tag (highest version) with the manifest
  version and requires a marketplace entry `<name>` with source `./claude` or `./lore` (the entry has
  no `version`). Emits `OUTCOME=pass|fail`, `REASON`, `TAG`, `TAG_VERSION`, `MANIFEST_VERSION`.
  **Exception to the exit table:** a tag-check mismatch exits **1** (and names both versions in
  `REASON`), by the issue's decision; 2 usage, 20 unreadable manifest/marketplace or git failure.
- `plugin-release-tag.sh --plugin <name> [--sha <ref>] [--push]` creates the annotated tag
  `<name>--v<manifest version at sha>` when missing (never bumps, never moves a tag); emits `TAG`,
  `VERSION`, `CHANGED`, `OUTCOME=applied|unchanged`. Exit 0, 2 usage, 10 unreadable or malformed
  manifest version, 20 git failure. The release job in `plugin-version.yml` runs it for `lore` then
  `agent-squad`, and then the tag check for both.
