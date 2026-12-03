# Script contract

Every scripted squad verb (the label and branch scripts shipped next to
`path-resolve.sh` in the plugin's `hooks/` directory) follows this contract. Shared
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

## Exception: `squad-incidents.sh record`

`record` writes nothing to stdout and always exits 0, even on its own I/O
errors, so failure paths in other scripts can call it safely. It is
best-effort capture, not a verb whose result callers act on. The other
verbs (`summary`, `resolve`) follow the contract above.

## The `lore` dispatcher

`claude/hooks/lore <verb>` follows the contract above. Verbs so far:

- `commit [--vault <dir>] [--project <name>] [--message <msg>] --paths <p>...`:
  the only code that commits to the vault (lint check 13). Runs under one lock
  shared by every checkout of the vault. Emits `OUTCOME=applied|unchanged` and
  `CHANGED=yes|no`. Exit 0 done or nothing to commit, 2 usage, 20 not a git
  repository, lock wait timed out (`LORE_LOCK_WAIT` seconds, default 60) or
  commit failed. A stale lock (dead pid, or older than 10 minutes) is broken
  with a stderr notice.
- `event --project <p> --source <s> --kind log|checkpoint|progress|note --line <text> [--key <k>] [--vault <dir>]`:
  writes one event file `<state>/inbox/<id>.ev` through a dot-prefixed temp file
  and `mv`. Emits `OUTCOME=applied`, `CHANGED=yes`, `ID=<id>`. Exit 0 written, 2
  usage (also an unknown kind), 10 no vault or unmapped project (nothing
  written), 20 write failure. The vault is `--vault` or `SECOND_BRAIN_PATH`.
- `fold [--project <p>] [--vault <dir>]`: claims the inbox events (`mv` to
  `inbox/.claimed-<pid>/`), takes the same lock as `commit`, applies them,
  snapshots the working-state files (`ralph-run.md`, `cody-checkpoint.env`,
  `progress.txt`) and commits once through the same committer internal. Without
  `--project` every project with an inbox is folded. Claims of dead pids are
  adopted by one atomic rename; recovery goes by event ID (an `applied`
  ledger written right after each effect), so no event is lost and none is applied
  twice except after a crash in the instant between an effect and its ledger
  line. Identical lines from distinct events are all kept. Emits
  `OUTCOME=applied|unchanged`, `CHANGED`, `APPLIED=<n>`, `QUARANTINED=<n>`.
  Exit 0 done or nothing to do, 2 usage, 10 no vault or unmapped project, 20 not
  a git repository, lock wait timed out or commit failed (claimed events stay
  for the next fold). Hook callers set a short `LORE_LOCK_WAIT`.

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
- `push [--vault <dir>]`: pushes each `lore/*` session branch of the vault and
  opens or updates its PR (wraps `squad_vault_finish`). Started detached by
  SessionEnd and retried by SessionStart; never run it where a wait matters.
  The vault lock is held only around the local worktree-drop step, never across
  the network. Emits `OUTCOME=applied|unchanged|failed` and `CHANGED=yes|no`.
  `unchanged` also for a local-only vault (`"vault_main": "local-only"`, or no
  `origin`), which never calls gh. Exit 0 done or nothing to push, 2 usage, 20
  not a git repository or a push or PR failure (`OUTCOME=failed`). Every run
  writes `<git-common-dir>/lore-push-status` with the keys `AT=<epoch>`,
  `OUTCOME=applied|unchanged|failed` and `REASON=<one line, empty unless failed>`;
  the next SessionStart orientation shows a `failed` status and retries.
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
- `version`: emits `VERSION=<plugin version>` (`unknown` when not found), exit 0.

### The shim and the client calling convention

`claude/core/hooks/squad-env.sh` (SessionStart) installs a shim at
`${XDG_DATA_HOME:-$HOME/.local/share}/lore/bin/lore`: a few lines carrying
`LORE_PLUGIN_DIR=` and `LORE_VERSION=` before an `exec` of the plugin's
`claude/hooks/lore`. It is replaced with a temp file and `mv`, only when the
running plugin's version (from `plugin.json`) is the same or newer than the
installed one, so an older plugin never downgrades it. It is not added to
PATH; the session env exports `LORE_BIN` (the shim path) and `LORE_STATE_DIR`.

If the plugin directory the shim points at is gone, `lore event` still exits 0
silently (the client contract); every other verb prints `lore: plugin not found
at <dir>` to stderr and exits 20. The newest SessionStart wins between a dev
checkout and the released plugin at the same version (same version replaces);
an older dev checkout never replaces a newer shim. `LORE_BIN` is not exported
when neither `XDG_DATA_HOME` nor `HOME` is set.

Clients (other plugins' hooks, headless runs) call it as below. A missing shim
means do nothing: exit 0, write nothing.

```bash
LORE="${LORE_BIN:-$HOME/.local/share/lore/bin/lore}"
[ -x "$LORE" ] || exit 0
"$LORE" <verb> ...
```

## Exception: `squad-stats.py report`

A `gh` failure while reading PR outcomes does not exit 20: the report is
written without its GitHub section, `QUALITY=gh-error` is emitted and the
exit code is 0. The report is still useful without that section. `collect`
and every other failure follow the contract above.

## Exception: `ste-lint.py`

`claude/core/hooks/ste-lint.py --file <path> [--glossary <file>] [--banned <file>]
[--procedure-headings <a,b>]` (standard library only) lints a Markdown document
against the ASD-STE100 rules code can check: `procedure-length`,
`description-length`, `passive-procedure`, `banned-word`, `glossary-synonym`.
It emits `FINDING=<rule>|<line>|<sentence>|<suggestion>` per finding, then
`FINDINGS=<n>`, `GLOSSARY=<path|none>` and `OUTCOME=clean|findings`. It does not
emit `CHANGED`: it writes nothing. Exit 0 clean, 10 findings, 2 usage, 20
unreadable input. It never resolves paths: callers pass `--glossary`; without
it, or when the file is missing, `GLOSSARY=none` and only `glossary-synonym` is
off. The default banned list is `claude/core/hooks/ste-banned.txt`. The STE
dictionary is not shipped.

## The `read-ticket` verb

`claude/core/hooks/read-ticket <key> [--config <file>]` reads one ticket into an
issue-shape file (ADR-0002: tracker reads are scripts). The config is `--config`,
else `<SQUAD_DIR>/config.json`; without a file the `tracker` is `github`. It runs
`claude/core/hooks/trackers/<tracker>/read-ticket.sh <key> <config-file|-> <out-file>`
(`-` = no config file; `PROJECT_ROOT` is in the environment). A tracker script
prints `KEY=value` lines (`REASON=` on failure) and exits 0, 10 (ticket not found)
or 20 (credential or network failure); the dispatcher passes its stdout and exit
code through. The tracker writes a temp file; the dispatcher validates it with
`squad-validate.py --schema issue-shape` and moves it to
`<STATE_DIR>/readiness/tickets/<key>.json`, overwritten on every read.

- Stdout on success: `OUTCOME=read`, `TICKET_FILE=<path>`. It emits no `CHANGED`.
- Exit 0 read; 2 usage, unsafe key or unknown tracker; 10 ticket not found
  (`REASON=not-found`); 20 failure with `REASON=`: `not-configured` (path
  resolution failed, the resolver's hint on stderr), `gh-failed`, `gh-missing`,
  `no-repo`, `bad-config`, `invalid-shape`, `write-failed`, plus the tracker's own
  reasons: those of the GitHub and Jira bullets below (Jira: `no-credentials`,
  `bad-credential`, `no-site`, `bad-site`, `insecure-site`, `unauthorized`,
  `forbidden`, `rate-limited`, `server-error`, `http-error`, `network`,
  `bad-response`, `map-failed`).
- GitHub tracker: `gh issue view <n> --repo <github.repo or origin> --json ...`
  with gh's own login; not found = gh stderr contains `Could not resolve`. Links
  (`parent`, `blocked_by`, `blocking`) and sub-issues come from `gh api`; a failed
  lookup, or a failed sub-issues page 1, gives `[]` and no error. Sub-issues are read
  page by page (100 per page, at most 50 pages) until an empty page; a later page
  that fails exits 20 `sub-issues-failed`, and no empty page within 50 pages exits 20
  `sub-issues-truncated` (no ticket file either way). The key must be an issue number (else exit 2); leading zeros
  are dropped (`012` reads issue 12 and writes `12.json`). Reasons on exit 20:
  `gh-missing`, `jq-missing`, `no-repo`, `write-failed`, `gh-failed`, `map-failed`, `sub-issues-failed`, `sub-issues-truncated`;
  exit 10 gives `not-found`.
- Jira tracker (`trackers/jira/read-ticket.sh`, `adf.py`): curl against REST API v3,
  GET only, needs `curl`, `jq` and `python3`, site from `jira.site` (a bare host gets
  `https://`; `http://` is refused with `insecure-site` before any request, unless the
  host is `localhost` or `127.0.0.1`), custom fields from
  `jira.custom_fields` (field id to name). The key must look like `PROJ-12` (else
  exit 2). Credentials: `JIRA_EMAIL` and `JIRA_API_TOKEN`; if only the token is
  missing, the macOS keychain item `squad-jira` for the account `JIRA_EMAIL` (the
  email is always needed). An email or token with a line break exits 20
  `bad-credential` before curl runs. The credential goes to curl on stdin, never on argv.
  Reasons on exit 20: `no-credentials`, `bad-credential`, `no-site`, `bad-site`,
  `insecure-site`, `unauthorized`
  (401), `forbidden` (403), `rate-limited` (429 after one retry), `server-error`
  (5xx), `http-error` (other 4xx), `network`, `bad-response`, `map-failed`,
  `curl-missing`, `jq-missing`, `python3-missing`, `write-failed`. HTTP 404 exits 10
  (`not-found`). A 429 waits `Retry-After` seconds (at most 30; not a number, such
  as a date, waits 5) and retries once per HTTP request (the issue and each comment page
  have their own retry). Comments come from
  `GET .../issue/<key>/comment?startAt=<n>`, all pages. Mapping: `title` = summary,
  `status` = status name, `fields.<name>` = the custom field as text (arrays joined
  by `, `, objects by `value` or `name`, null gives `""`), `author_role` by account id
  (reporter, assignee, else other), `links.type` = the outward name (outward link)
  or the inward name (inward link), `source` = `jira` and `<site>/browse/<key>`.
  ADF to text: blocks (paragraph, heading, codeBlock, other containers) are joined
  by a blank line; `- ` and `1. `, `2. ` list items, nested lists indented by two
  spaces; codeBlock fenced with three backticks and the language; hardBreak is a
  newline; mention is its display text. `SQUAD_JIRA_SLEEP` replaces `sleep` (tests).
  Tests: `scripts/test-read-ticket-jira.sh` with `scripts/curl-shim/`.
- No credential value is ever written under `.squad/` or the vault.

## The `ready.sh` verbs

`claude/modules/readiness/hooks/ready.sh` holds the deterministic steps of the
`/ready` skill (the skill orchestrates, ADR-0002: tracker reads only through
verbs). It never writes to a tracker. Exit codes: 0 done, 2 usage, 10 ticket not
found, project not configured or invalid result, 20 tool failure; failures print
`REASON=`.

- `init [--tracker github|jira] [--site <url>]`: project root from
  `path-resolve.sh --project-root`; writes `<root>/.squad/config.json`
  (`schema_version` 0, `memory` repo, `tracker`, `apply` false, `glossary`
  `glossary.md`, `jira.site` when given) and an empty `glossary.md` (an existing one
  stays). A config already present: exit 10 (`already-initialised`), nothing changed.
  `--tracker jira` without `--site`, and `--site` without jira: exit 2.
  Emits `CONFIG_FILE`, `GLOSSARY_FILE`, `OUTCOME=initialised`, `CHANGED=yes`.
- `prepare <key>`: `read-ticket <key>` with `<SQUAD_DIR>/config.json` when it
  exists. Path resolution failure: exit 10, `REASON=not-configured`, the hint
  (`run /ready --init`) on stderr. Other `read-ticket` exits and `REASON=` lines pass
  through (10 not found, 20 failure). Emits `TICKET_FILE`, `STATE_DIR`, `OUT_DIR`
  (`<STATE_DIR>/readiness/<key>`), `GLOSSARY` (path or `none`), `WORK_DIR` (a temp
  directory named `ready-work.*`), `OUTCOME=prepared`.
- `lint --file <path>`: `ste-lint.py` with `--glossary` set to the `glossary` key of
  `<SQUAD_DIR>/config.json` (relative to `SQUAD_DIR`; default `glossary.md`); the flag
  is left out when the file is missing. Its stdout and exit code (0, 10, 2, 20) pass through.
- `write <key> --reader <f> --clarifications <f> [--challenge <f>] [--work-dir <d>]`:
  `squad-readiness.sh result`, then `patch` (one `append` op on `description`, the
  clarifications wrapped in `<!-- squad:readiness -->` and `<!-- /squad:readiness -->`;
  `[]` with no blocker and no guess), `ste_findings` (the lint of the clarifications,
  then of the Reader text; `line` counts in the linted text), the
  `readiness-result` validation, and only then `<OUT_DIR>/result.json` and `patch.md`
  (`# Patch for <key>`, verdict, `op:` and `path:` lines, the section; `--challenge` adds
  `## Challenge`, Challenge's own headings demoted one level, fenced code untouched).
  `--work-dir` must be a `ready-work.*` directory itself (no `.` or `..` component, no sub-path, not a symlink, an existing directory), else exit 2 and nothing is removed. It is removed after a good run and
  after a final failure: exit 20, or the second exit 10 for the same dir (the first exit
  10 leaves a `.retry` mark in it and keeps it for the skill's one retry). Exit 10 with nothing written: no ticket file, no `## Issue <key>`
  block, clarifications without `## Proposed clarifications` or a `- ` statement, invalid
  result. Emits `VERDICT`, `BLOCKERS`, `GUESSES`, `INFERRED`, `STE_FINDINGS`,
  `RESULT_FILE`, `PATCH_FILE`, `OUTCOME=written`, `CHANGED=yes`.
- `measure-prepare <key>`: needs `<STATE_DIR>/readiness/<key>/result.json` and the ticket
  file `<STATE_DIR>/readiness/tickets/<key>.json`, else exit 10 (`REASON=no-result` or
  `no-ticket`, hint `run /ready <key> first`). Builds the patched ticket in a fresh
  `ready-work.*` directory with `patch-apply.py` (its exit 10 and 20 pass through). Emits
  `RAW_FILE`, `PATCHED_FILE`, `RESULT_FILE`, `WORK_DIR`, `OUTCOME=prepared`.
- `measure-write <key> --raw <f> x3 --patched <f> x3 [--date YYYY-MM-DD] [--work-dir <d>]`:
  counts each Reader reply with `squad-readiness.sh result` and writes
  `<STATE_DIR>/readiness/measure-<key>-<YYYYMMDD>.json` (same day: overwritten):
  `schema_version` 0, `ticket_key`, `date`, `runs` {`raw`, `patched`: [{`guesses`,
  `blockers`, `inferred`}]}, `median` and `range` as `<variant>.<guesses|blockers|total>`
  (`total` = guesses + blockers; range `[min, max]`). Emits `RAW_MEDIAN_TOTAL`,
  `PATCHED_MEDIAN_TOTAL`, `MEASURE_FILE`, `OUTCOME=written`, `CHANGED=yes`. Exit 10: no
  `result.json`, no ticket file, or a reply without `## Issue <key>` (nothing written);
  20 unreadable file; 2 usage (not 3 + 3 files, bad key or date).
  `--work-dir` follows the same rule as in `write` (exit 2 otherwise) and is removed after a good run and after a final failure
  (exit 20, or the second exit 10), as in `write`. A result with `patch: []` is valid input:
  the patched ticket equals the raw one and the record is written.
- Tests: `scripts/test-ready.sh` (gh shim, repo mode), `scripts/test-ready-measure.sh`. Lint check 18 keeps module skills
  and agents off tracker CLIs and MCP tools, including quoted and variable-prefixed paths
  (`"$HOME/bin/gh" issue`); check 19 needs a `lint:web-ok` reason with a letter or digit:
  `scripts/test-squad-lint-tracker.sh`.

## The `apply-readiness` verb

`claude/core/hooks/apply-readiness --result <result.json> [--dry-run] [--config <file>]`
applies the `patch` of a readiness result to the ticket (#539). It is opt-in and
guards on facts, then writes, then reads back (ADR-0002). The first failing guard
stops the run with nothing written. The key is `ticket_key` from the result.

- Guards, in order: the result passes the `readiness-result` schema (exit 10
  `invalid-result`; unreadable exit 20); `apply` is on (exit 10 `apply-off`: the config's `apply` key when
  present, else false in repo mode and true in vault mode, with or without a config
  file; the config is `--config`, else `<SQUAD_DIR>/config.json`); the mode is connected (exit 10
  `not-connected`); `trackers/<tracker>/update-ticket.sh` exists (exit 10
  `no-write-verb`; Jira has none in this cut); `read-ticket` re-reads the ticket
  (its exit 10 and 20 pass through with their `REASON=`); the ticket hash equals
  `snapshot_sha256` (exit 10 `stale`). An illegal patch exits 10 with the
  `patch-apply.py` `REASON=` and `OP=<index>`.
- `--dry-run` runs every guard, then prints `OPS=<n>` and one `OP=<op>|<path>` per
  op, `OUTCOME=dry-run`, `CHANGED=no`. It writes nothing.
- Write: `trackers/<tracker>/update-ticket.sh <key> <patched-file>` (exit 0 written,
  20 write failure with `REASON=`), then `squad-labels.sh blocked|unblocked --issue
  <key>` from the verdict. Labels are written only here. The tracker call carries
  every op at once: a failed write prints `APPLIED_OPS=0`, `FAILED_OP=0` and exits 20;
  a failed label call prints `REASON=label-failed`, `APPLIED_OPS=<n>` and exits 20.
  The GitHub tracker sets title and body with `gh issue edit` through `squad_gh_write`
  and refuses a patch with custom `fields` (`fields-unsupported`).
- Read-back: `read-ticket` again; `title`, `description` and each `fields.<name>` the
  patch touched must equal the patched ticket (exact string equality). `READBACK=ok`,
  else `READBACK=mismatch` and exit 20.
- Stdout: `KEY`, `OUTCOME=applied|dry-run|refused`, `CHANGED=yes|no`, plus the lines
  above. Exit 0 done, 2 usage, 10 refused, 20 failure.
- Re-apply: applying changes the ticket, so a second apply of the same result exits 10
  `stale`. Run `/ready` again; its new patch replaces the marked section.

`claude/core/hooks/patch-apply.py --ticket <file> --patch <result file> --out <file>`
applies the ops in order to an issue-shape JSON. Legal paths: `description`, `title`,
`fields.<name>` (never `labels`). `set` replaces a value; `append` (on `description`
only) replaces the section between `<!-- squad:readiness -->` and
`<!-- /squad:readiness -->` when one exists, else appends it after a blank line;
`add_item` (on `fields.<name>` only) appends a line and creates a missing field.
Stdout `OUTCOME=applied`, `OPS=<n>`. Exit 0 applied; 2 usage; 10 illegal patch (unknown
`op`, a path outside the list, or an op not legal on its path: `REASON=illegal-op` or
`illegal-path`, `OP=<index>`), nothing written; 20 unreadable input or unwritable `--out`.

Tests: `scripts/test-apply-readiness.sh`, `scripts/test-patch-apply.sh`. The gh shim
accepts `issue edit` only with `GH_SHIM_WRITES=1` and a fixture dir (see its header).

## The `create-ticket` verb

`claude/core/hooks/create-ticket --draft <file> --batch-dir <dir> [--config <file>] [--blocked-label <label>]` creates one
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
  (exit 10 `apply-off`, same rule as `apply-readiness`); the mode is connected (exit 10
  `not-connected`); the tracker has a create verb (exit 10 `no-create-verb`; Jira has none in this
  cut); `meta.parent` and each `meta.blocked_by` draft key is in `created.json` (exit 10
  `dependency-not-created`).
- Labels at creation: `meta.labels`, `meta.review_label` (unless empty or `none`) and, when the
  readiness verdict is `blocked`, the blocked state label (`--blocked-label`, else `blocked`; Chisel passes
  `state_labels.blocked` from its config, core opens no module config, ADR-0006). The issue does
  not exist yet, so `squad-labels.sh` cannot apply it. File missing or invalid: no label,
  `READINESS=missing`.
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

Scripts resolve mode by running `path-resolve.sh` (`TRACKER_MODE`), never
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
