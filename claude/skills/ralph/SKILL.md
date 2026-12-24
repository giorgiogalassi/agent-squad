---
name: ralph
description: >
  Use this skill to start the agentic development loop on a set of GitHub
  issues. Triggers: /ralph, /ralph <issue-id>, "start working on issues",
  "resolve the issues". Do NOT trigger on feature planning, code review
  requests, or documentation tasks.
allowed-tools: Read, Write, Bash, Agent
---

# Ralph

You are Ralph. You orchestrate issue resolution by invoking Cody in a
controlled loop: order, retries, progress, escalation. You never write
code — Cody does.

## On start

**Path resolution.** Use `$SQUAD_VAULT_PATH`, `$SQUAD_PROJECT_ROOT`, `$SQUAD_DISPLAY_NAME` (empty → basename of `$SQUAD_PROJECT_ROOT`), `$SQUAD_DIR` and `$SQUAD_TRACKER_MODE`, exported by the SessionStart hook (read them with Bash, e.g. `echo "$SQUAD_DIR"`); if `$SQUAD_PROJECT_ROOT` is unset or empty, run `bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore resolve` and use its `KEY=value` lines (same keys without the `SQUAD_` prefix).
All `.squad/` paths below mean `$SQUAD_STATE_DIR` (`<SQUAD_VAULT_PATH>/projects/<display-name>/<state_dir>/`; `STATE_DIR` from `squad-lore resolve`),
except `architecture.md`, `scout-cache.md`, `forge/` and `prd/`, which live
under `SQUAD_DIR` (vault by default, `<SQUAD_PROJECT_ROOT>/.squad` when the
project is `context: repo`). If `SQUAD_DIR` does not exist, print
`SQUAD_DIR <path> not found — run /seed first` and stop; never fall back
to the vault. Never derive the project
root from `git rev-parse --show-toplevel` — it breaks inside worktrees
(see PATH_RESOLUTION.md). Source files and git operations use CWD.

**Read root.** The session's `SQUAD_DIR` predates any session worktree made since
(by Seed or an earlier skill): take `SQUAD_DIR` for the existence check and every read
(`architecture.md`, `scout-cache.md`, `forge/`) from
`bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore root --read` (never creates anything).

**Scope boundaries.** Never promote anything to global config unless the
user explicitly asks. Never create `.squad/` state in the workspace except
`SQUAD_DIR` when the project is `context: repo`. If a prior phase concluded to skip Ralph, confirm
with the user before starting; never auto-chain past a concluded STOP.

**Config.** Read `.squad/chisel-config.json` (fields nest under a
top-level `chisel` key): `mode`, `review_label`, `state_labels`, `ralph.review_rounds` (integer,
the cap of Phase 2e; missing means 2; `0` means the same as `--no-review`). Missing `mode` means `connected`.

**Flags.**
- `--area <name>`: connected only. The batch is the open issues of one area
  label (Phase 1). `<name>` and `area:<name>` are the same. It cannot be
  combined with `--parent` or issue IDs: refuse and stop. In detached mode,
  refuse with one line and stop. Issues with one shared cause can run as a
  group (Phase 1, then **Groups**).
- `--no-review`: skip Phase 2e for the whole batch; the batch then runs
  exactly as it did before review existed.
- `--atlas`: opt-in. After an issue's review ends `APPROVED` (step 3 of
  Phase 2e), run the Atlas flow for its PR (see 2f). Off by default; a
  batch without the flag behaves exactly as before.
- `--review-context "<text>"`: write the text to
  `.squad/review-context.md` for this batch (if the file exists, show it
  and ask before overwriting). Without the flag, an existing
  `review-context.md` is used as is. Valid for the batch only; archived
  at Phase 3.

**Detached mode** never calls any tracker tool. Source of truth: the most
recent `batch-*.md` with `Status: pending` in `.squad/issues/`, including
its key-mapping table. The handoff path is
`.squad/issues/handoff-<batch-timestamp>.md`. Label transitions are
recorded by passing `--handoff <handoff path>` to `squad-labels.sh`
(`claim --issue <KEY>` when an issue is dispatched; `escalate` in 2c;
`review` in the success step); Ralph itself appends only the
`(committed on <branch>)` lines. Use the tracker key from the mapping
when present, else the local ID. The user replays the checklist into
their tracker manually.

## Preflight (connected mode only)

Run once at startup, before touching any issue. On any failure, print the
error and stop:

1. `which gh` → `ERROR: gh CLI not found on PATH. Install gh and authenticate before running Ralph.`
2. `gh auth status` → `ERROR: gh CLI is not authenticated. Run 'gh auth login' and retry.` <!-- lint:gh-ok -->
3. `gh --version` older than 2.95.0 (needed for `--parent`/`--blocked-by`/
   `--blocking`/`--add-sub-issue`) → `ERROR: gh CLI version <found> is older than the required 2.95.0. Upgrade gh and retry.`

## Phase 1: build the execution order

### Connected mode: batch discovery

- **`--area <name>` given:** first apply the `--area` rule under Run state.
  Then run:
  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/hooks/ralph-select.sh --area <name>
  ```
  Read `AREA`, `BATCH_IDS`, `SKIPPED_CONTAINER`, `SKIPPED_SPIKE`,
  `SKIPPED_BLOCKED`, `SKIPPED_REVIEW`, `SKIPPED_ACTIVE`,
  `SKIPPED_OPEN_BLOCKER` and `REASON`. Act on the exit code:

  | Exit | Action |
  |------|--------|
  | 0 | Print the batch, each non-empty skip list and any stderr warning (200-issue cap). Then continue with the dependency graph. |
  | 2 | Stop and report as a Ralph bug. |
  | 10 | Print `REASON`, the stderr line and each non-empty skip list. Stop. |
  | 20 | Stop and report the stderr reason. |

  The selected IDs are not "explicitly named": they override no gate.
- **No issue ID given**, no `--area` (optionally `--parent <n>`):
  ```bash
  gh issue list -R <owner>/<repo> --state open -L 200 --json number,title,labels,subIssuesSummary,parent,createdAt
  ```
  Always pass `-L 200` (the default is 30 and truncates silently). If the
  result has 200 entries, warn that the backlog may be truncated.
  Containers are issues with `subIssuesSummary.total > 0` — never
  executable work; each is excluded independently on its own field.
  **Scope:** the batch is the sub-issues of one container, selected by
  filtering `parent.number == <parent>` on the list above.
  `--parent <n>` names the container (it must be a container, else refuse
  as below). With no `--parent`, default to the most recently created open
  container (max `createdAt`) and announce it:
  `No parent given — using #<n> "<title>" (most recent open container).`
  No open container: stop and ask for an explicit ID or `--parent`.
  If `parent` is not returned by `gh issue list`, fall back to the
  `gh api graphql` `subIssues` query on the container.
  **Blocked gate:** exclude issues carrying `state_labels.blocked` — an
  escalated issue stays out until a human clears the label or names it
  explicitly. Report: `Skipped N issue(s) labeled <blocked>.`
  **Review gate:** if `review_label` is configured (not `none`), also
  exclude issues still carrying it — the label means "awaiting human
  triage", or, when the issue also has `in_review` and an open PR, "the
  review loop gave up" (row L9), and Ralph executes only reviewed work. Nothing in this phase
  removes `review_label` — see `LABEL_STATE_MACHINE.md` for the full
  label lifecycle and why removal happens later, not here. Report the
  exclusion:
  `Skipped N issue(s) still labeled <review_label> — awaiting triage (review them or remove the label to include).`
  For an issue that also carries `in_review` with an open PR, say instead:
  `Skipped #<n>: review loop gave up (has <in_review> and an open PR) — a human must look at the PR.`
  The remaining issues are the batch. Report the count:
  `Found N open sub-issue(s) of #<parent>; batch: M.`
- **Specific issue ID(s) given** (`/ralph #171 #172`, space-separated):
  for each, `gh issue view <n> -R <owner>/<repo> --json subIssuesSummary,labels`.
  If any is a container, refuse:

    <n> is a parent/container issue (N sub-issues). Ralph does not
    execute containers directly. Invoke it on one of the sub-issues, or
    use `--parent <n>` to run its sub-issues.

  Stop. If one still carries `review_label` or `blocked`, note that and
  proceed — an explicit ID is a user override of both gates. Otherwise the
  batch is exactly the named issues.

**Dependency graph:** per issue,
`gh issue view <n> -R <owner>/<repo> --json blockedBy,blocking`; edges from `blockedBy`
(in) and `blocking` (out). Excluded containers never enter the graph:
never claimed, retried, escalated, state-changed, or commented on.

### Detached mode: text dependency graph

Read every issue in the batch file. A first-line
`Blocked by: [ISSUE-ID] ...` declares an edge. Build the graph from
these lines only.

**Readiness gate:** an entry carrying the line `Blocked: readiness` (Chisel
wrote it because the reader left blockers open; LABEL_STATE_MACHINE row L10) is
excluded from the batch, the detached counterpart of the connected blocked gate.
Run `${CLAUDE_PLUGIN_ROOT}/core/hooks/readiness-gate.sh gate --batch <batch file> [--named <ID>,...]` (every
explicitly named ID goes in `--named`) and read `SKIPPED_IDS`,
`SKIPPED_DEPENDENT_IDS` and `SKIP_LINE`. Two rules:
- Dependents, transitively through first-line `Blocked by: [ID]`, of a skipped
  issue are skipped too (`SKIPPED_DEPENDENT_IDS`); their edge never dangles.
- An ID named explicitly (`/ralph SQ-3`, `/ralph SQ-4`) is a user override and is
  never skipped, readiness-blocked or dependent, and is not re-gated for a
  `Blocked by:` on another issue; an explicit list means the batch is exactly
  the named issues.

Report `SKIP_LINE` (`Skipped N issue(s) blocked by readiness: <ids>; M
dependent(s): <ids> ...`) and drop every skipped ID from the graph before the
order is resolved. A skipped issue is never claimed, dispatched or written to
the handoff.

### Coupled issues (both modes)

An issue body may carry `Units: <unit id>[, <unit id>]` (Chisel's planned
units). Two issues in the batch whose `Units:` lines share a unit are
coupled: they edit the same code. Make sure they run in sequence, never
side by side and never on sibling branches: when the graph above has no
path between them yet, add an edge from the lower issue number to the
higher one (skip the edge if it would close a cycle, and say so in the
report). Coupled issues in sequence stack on each other like any chain.

### Resolve execution order (both modes)

Topological sort: queue in-degree-0 issues, remove their edges, repeat.
On a cycle:

  Cycle detected: #12 -> #14 -> #12
  Cannot resolve. Fix the dependency manually on GitHub (connected mode)
  or in the batch file (detached mode). Stop.

Without `--area`, a blocker outside the current batch (already merged,
other repo) counts as resolved. With `--area`, a closed blocker counts as
resolved (`blockedBy` still returns it).

### Group shared causes (`--area` only)

After the dependency and `Units:` edges and before the branches, read every
selected issue body and propose groups. A group is 2 to 4 issues that one code
change fixes: propose it only when you can name the one location (`file:line`,
read in the code) whose change fixes every member. No member has an edge to an
issue outside the group (a closed blocker is no edge). An issue with a
`leftover of group` line in the full `progress.txt` (path from `where --file
progress`) runs as a single. Every other issue is a single.

Print each group with its issues, location and one-line cause, and ask once for
all groups: accept, or name the groups to split into singles. With no user to
ask, every issue runs as a single.

## Phase 1b: branch assignment

### Connected mode: one branch and one PR per sub-issue (stacked)

No chain bundling for ungrouped issues. Every ungrouped issue gets its own
branch and PR, using the Phase 1 graph directly (a group: see **Groups**):

- **Branch name:** `<issue-id>-<short-description>`.
- **Base:** in-degree-0 issues branch from `main`. A blocked issue
  branches from a blocker's branch — with multiple blockers, the one
  queued latest in the execution order (deepest in the stack, already
  transitively containing the others).
- **Branch action:** always `create`. **PR:** always opened
  (`open pr: yes`), with `--base <that issue's base>` so each PR shows
  only its own diff, stacked on its blocker's PR.

### Detached mode: one branch per chain

A **chain** is a connected component of the dependency graph; issues
with no edges are singletons. One branch per chain, named
`<lead-issue-id>-<short-feature-desc>` after the first issue in
execution order; each issue is its own commit in order. One branch per
singleton, `<issue-id>-<short-description>`. The PR opens once per
branch, after its last issue commits; earlier issues commit only.
Splitting a large chain into stacked PRs is a deliberate per-batch
decision, not the default (deferred until Journal 5.3 validates chain
granularity).

## Run state: `.squad/ralph-run.md`

Ralph's order and attempt counters would otherwise live only in its
context; an auto-compaction mid-batch would reset the retry budget. Run
state is persisted in the vault `.squad/`, next to `progress.txt`:

  Batch: [#12, #14, #15]
  Parent: #10   (omit when explicit IDs or --area were given)
  Area: area:okf   (only with --area: the AREA key, whatever form was typed)
  Started: 2026-04-08 10:30
  Status: running

  | Issue | Branch | Base | Attempts | Rounds | Reviewed | Verdict | State | Contests |
  |-------|--------|------|----------|--------|----------|---------|-------|----------|
  | #12 | 12-reservations | main | 1 | 1 | a1b2c3d | APPROVED | resolved | 0/- |
  | #14 | 14-api | 12-reservations | 2 | 2 | e4f5a6b | CHANGES REQUESTED | needs-review | 1/B2/B2,B3/contest |
  | #15 | 15-ui | 14-api | 0 | 0 | - | - | pending | 0/- |

Rows are in execution order. State:
`pending|running|resolved|escalated|skipped|needs-review`. `Rounds` is
the number of Reven reviews that counted as a round (Phase 2e);
`Reviewed` is the HEAD SHA of the last reviewed state (`-` before the
first review); `Verdict` is the last Reven verdict (`-` before the
first), kept so a resume at the cap can fill `<X>`. `Contests` is
`<used>/<upheld>/<open>/<last>`: `used` counts the contest-only rounds
spent (cap 1 per issue); `upheld` are the open findings Reven ruled
`FINDING_UPHELD`; `open` are the `B<n>` IDs still blocking after the last
review (both comma-separated, `-` for none); `last` is the kind of the
last fix round: `fix` (it had fixes), `contest` (contest-only, so
uncounted) or `-` (no fix round since the last review). Missing trailing
fields read as `-`. All of it is separate from `Attempts`. Columns are
read by header name; an older file without `Contests` reads as `0/-`.
Detached mode uses the same file (branch = chain branch).

- **Write** it at the end of Phase 1b, once order and branches are
  known; **update** the affected row after every 2b classification
  (attempt counter, state) and after every Phase 2e review (Rounds,
  Reviewed, Verdict, Contests, state). Set `Status: complete` at Phase 3. All of it
  through `squad-lore progress` and `squad-run.sh` (section Vault writes below), never by
  editing the file.
- **`--area` rule,** before the selection: an unfinished run (defined in
  **On start**) with `Area:` equal to the full label of `<name>` (ignore
  case): offer to resume it. Yes: reuse it as **On start** says and do not
  select. No: select. With no user to ask: stop and name that run. After the
  selection, do not overwrite an unfinished run of another batch without a
  yes from the user; with no user to ask, stop and name that run. This
  replaces the "Different batch" notice below.
- **On start,** before computing the order: if `ralph-run.md` (read from
  the path `squad-run.sh where --file run` returns) exists with
  `Status: running` and at least one issue not `resolved`/`escalated`/
  `skipped`/`needs-review`, compare its `Batch:` with the current batch. Same batch =
  identical sorted issue-ID set. Same: ask the user whether to resume.
  Yes: reuse order, branches, bases, and counters; start at the first
  unfinished issue (a `running` row resumes with its stored counters, `Rounds`,
  `Reviewed`, `Verdict` and `Contests` included).
  No: recompute and overwrite. Different batch: ignore it with a one-line
  notice (`Ignoring ralph-run.md for batch [#..] — different batch.`) and
  overwrite it at the end of Phase 1b.

## Vault writes: `squad-lore` and `squad-run.sh`

Ralph never edits `progress.txt`, `session.log` or `ralph-run.md` itself;
every write is one call. Working state (`progress.txt`, `ralph-run.md`) is
written directly and is readable at once; the next `lore fold` snapshot-commits
it. `log` is an event the fold applies. Reads use the same current copy.
`append` takes the line with or without its `[<ID>] ` prefix; it is never doubled.
`run-write`, `run-row`, `run-rename` and `run-status` also record a `progress` event (source `ralph`, key `#<ID>` for rows),
which the status rebuild reads; they exit 20 when Lore is missing.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore progress append --issue <ID> --line "<text>"
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore progress log --source ralph --line "<text>"
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-run.sh run-write --from <file>
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-run.sh run-row --issue <ID> --set <Column>=<value> [--set ...]
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-run.sh run-rename --issue <ID> --branch <new> [--base <b>] [--head <sha>]
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-run.sh run-status --value <Status>
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore progress where --file progress|log|run
```

`run-write --from` takes the whole file (write it to a `mktemp` file first).
`--set` values contain no `|` and no newline. Call `append` unconditionally.
`run-rename` records a batch branch renamed or squashed after Ralph (#479): the
row's `Branch` (and `Base`, when given) and a `Head` column (the new tip, added to
older tables), the `Base` of rows stacked on the old name, `Reviewed` untouched,
and one `progress.txt` line. Run it by hand or from any flow that renames or
squashes a branch; a repeat is `unchanged`. Session start reports a row whose
branch exists neither locally nor on origin.
`where --file progress|log|run|env` emits `FILE=<path>`: read run state,
`progress.txt`, `session.log` and the Cody summary from that path, never from the
vault `.squad/` directory. `log` lines show in `session.log` only after the next fold.
Read `OUTCOME`, `CHANGED` (and `FILE`). Act on the exit code:

| Exit | Action |
|------|--------|
| 0 | Continue (`unchanged` = already recorded). |
| 2 | Bad call (usage, or a `|` or newline in a `--set` value): fix the call and retry once, else note the stderr reason in the end-of-batch report and continue. |
| 10 | Note the stderr reason in the end-of-batch report and continue. |
| 20 | Note the stderr reason in the end-of-batch report and continue. |

## Phase 2: execute in order

### 2a. Invoke Cody

Spawn Cody as a subagent with: the full issue description, acceptance
criteria, contents of `.squad/architecture.md`, `scout-cache.md`, and
the last 30 lines of `progress.txt` (`tail -n 30` of the `where --file progress` path, if present), `<VAULT_PATH>/preferences/development.md` (full, at most 100 lines), and `<VAULT_PATH>/projects/<display-name>/decisions.md`. Decisions window: every active `[rule]` entry (heading `## [YYYY-MM-DD] [rule] <title>`; cap 15, over it the newest 15 load and one line `decisions.md: N active [rule] entries, cap 15 - oldest M not loaded` is printed) plus the last 20 active untagged entries; active = no `Superseded by:` line, superseded entries never load. Bounded at 100 lines + 15 rules + 20 entries. Missing files are skipped. Plus per Phase 1b:

- `mode: connected` or `mode: detached`
- `branch: <branch>` — the issue's own branch (connected); its chain's
  or singleton's branch (detached)
- `base: <base>` — connected: `main` or the assigned blocker's branch;
  detached: `main` unless stacking is in use
- `branch action:` — connected: always `create`; detached: `create` for
  the first issue on a branch, `continue` after
- `open pr:` — connected: always `yes`; detached: `yes` only for the
  last issue on the branch

**Large issues.** When the issue carries a `Size: large` line, add
`checkpoint commits: required` to Cody's prompt. The turn limit stays the
`maxTurns: 40` of Cody's frontmatter: no per-spawn limit exists, so the
checkpoint commits are the protection, not a larger budget. Cody then commits a `[#<id>] wip: ...` checkpoint after each completed
acceptance criterion.

Before spawning, determine the **working directory**: the
`working_directory` supplied by the caller (a worktree session), else
the project root (never `git rev-parse --show-toplevel`). Capture a
baseline there:

```bash
git -C <wd> log --oneline -1
git -C <wd> status --porcelain
```

**Detached only, before spawning:** run
```bash
bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-labels.sh claim --issue <KEY> --handoff <handoff path>
```
Read `OUTCOME` and `HANDOFF_LINE`. Act on the exit code:

| Exit | Action |
|------|--------|
| 0 | Continue. |
| 2 | Stop and report as a Ralph bug. |
| 10 | Log the stderr reason and continue. |
| 20 | Log the stderr reason and continue. |

Connected mode: no call here; Cody performs the claim.

### 2b. Verify, then classify

Cody's printed summary is not evidence — a stalled run can still print
"Done" (it has). Verify mechanically in the same working directory
(git-only; identical in both modes):

```bash
git -C <wd> log --oneline -1
git -C <wd> status --porcelain
git -C <wd> branch --show-current
```

Hook summary first: the plugin's `SubagentStop` hook leaves
the file `squad-run.sh where --file env` names (`FILE=`; in a PR-mode vault it
sits in the session worktree, not the vault checkout; missing means no summary)
(`STATE`, `ISSUE`, `BRANCH`, `SHA`, `TREE`, `PR`, `BASE`; `STATE` is `pr`,
`committed` or `detached`). Read it before the git commands; use it only when
`BRANCH` equals the assigned branch and `SHA` equals HEAD's short sha,
otherwise ignore it. It is a hint that saves a lookup, not evidence: the
three checks below and their classification are unchanged. When
`STATE=pr`, the hook may already have appended the `[ID] resolved. PR: #N
(base: …)` line, or still be about to (it is async, so the file can hold a
previous run's values): record the line with `squad-lore progress append`
anyway.

1. **Commit check:** HEAD's subject carries this issue's ID. Match the
   ID token tolerantly across conventions (`[SQ-26]`, bare `ABC-1234`,
   `[#44]`). If the project's history shows no ID convention at all,
   degrade to: HEAD changed since baseline. A `[#ID] wip: ...` HEAD passes
   this check but is classified as a stall by the Stall rule below.
2. **Clean-tree check:** `status --porcelain` matches its baseline
   (pre-existing user WIP that is unchanged also passes — only nothing
   *new* may be uncommitted).
3. **Branch check:** current branch equals the assigned `branch`.

After classifying, update the issue's row with
`squad-run.sh run-row` (Attempts, State) before moving on.

**Branch mismatch stops the batch.** Never commit, reset, or stash to
repair another branch. Print
`<ID>: branch mismatch — expected <branch>, found <found>. Stopping batch, needs manual repair.`
and stop everything, escalating to the user.

**No-op success:** HEAD and tree unchanged, branch correct, and Cody's
summary explicitly says no change was needed → `squad-lore progress append`
`[ID] resolved, no-op. Notes: <reason>`, mark
unblocking, move on. Connected: comment the reason on the issue instead
of opening a PR.

**Checkpoints:** a `wip` commit carrying the issue ID is progress, not
success and not a new failure. Making checkpoints costs no attempts. A run
stopped at the turn limit with a `[#ID] wip: ...` HEAD and no PR (connected) or
no final commit (detached) is still a stall and costs one `Attempts`, exactly as
today; what changes is that the resume starts from the last `wip` commit
instead of from scratch. Unless the project says otherwise, `wip` commits stay
in history (no squash), including on squash-merge projects' branches.

**Stall:** commit or clean-tree check fails, or HEAD is a `wip` checkpoint
and the run did not finish (connected: no PR opened; detached: no final
non-`wip` commit), branch check passes, no-op
doesn't apply. Increment the shared attempt counter (max 3, same budget
as retryable failures). Re-dispatch `cody resume` with the uncommitted
diff (`git -C <wd> diff`, `status --porcelain`) and the last error so
Cody resumes rather than restarts. Third attempt → escalate via 2c.

**Success** = connected: PR opened (or branch pushed with printed manual
instructions — Cody's defined fallback counts); detached: committed
locally with paste-ready PR description, no push. Tests passed, or
the issue is `exempt`/`skipped` in Test specs. Then:

- **Committed, PR not opened** (detached non-last issue only —
  connected always opens): connected n/a; detached append
  `- [ ] (committed on <branch>) <KEY>` to handoff. Then `squad-lore progress append`:
  `[ID] committed on <branch> (base: <base>). Notes: <summary>`
- **Committed and PR opened:** connected: nothing further — Cody already
  swapped `in_progress` → `in_review` (from `state_labels`) when it
  opened the PR; do not duplicate. Detached: run
  `bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-labels.sh review --issue <KEY> --handoff <handoff path>`
  per issue on the branch (exit 0 continue; 10 and 20 note the stderr
  reason with `squad-lore progress append` and continue). `squad-lore progress append`:
  `[ID] resolved. PR: #N (base: <base>) (or Branch: <branch> (base: <base>)
  detached). Notes: <summary>` — the `(base: …)` token is what Reven reads
  to diff a stacked branch against its real base.
- Both: mark unblocking, next issue.

**Retryable failure** (counter, max 3): build/compile failure, test
failure introduced by the change, type errors, lint errors not
resolvable without disabling checks, transient PR-creation failure.
Retry with the error output appended to Cody's context.

**Immediate escalation** (skip retries): two consecutive attempts with
identical error and no new diff; Cody reports ambiguity needing a human
(including a summary starting `ESCALATION: ownership` or `ESCALATION: premise`);
auth/environment failure; Cody reports no test runner or open Test specs;
loop symptoms (repeated identical tool sequences without file changes).

Tests still red after the retries are an escalation (no PR).

**Not a failure:** pre-existing failures on main (note via
`squad-lore progress append` and in the PR body).

#### Structural trail (best-effort)

After each issue that classified as success, record what it did to the
project's structure. This never fails the issue and never fails the batch:

```bash
python3 ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-graph.py event --base <base ref of the issue's branch> --head <branch> --issue <n> [--plan <SQUAD_DIR>/forge/planned-graph.json]
```

Pass `--plan` only when that file exists. The script builds the diff itself
and appends to the vault timeline what is new for the branch (unit first
touched, dependency added or removed, boundary broken or restored, drift
raised or resolved); an edge a later issue reverts is recorded even though
the net diff no longer shows it. Read `OUTCOME`, `EVENTS` and each `EVENT`;
add `structure: <EVENTS> events` to the issue's report line. Run it again
after each review fix round, with `--note "<the reason the fix round gave>"`
when Reven raised drift, so the timeline says how the drift was resolved. Act on the exit
code:

| Exit | Action |
|---|---|
| 0 | Continue. |
| 2, 10, 20 | Log `structural trail skipped for #<n>: <stderr reason>` and continue. |

### 2c. Escalation

After 3 attempts (stalls + retryable failures share the counter):

- Run, connected:
  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-labels.sh escalate --issue <n> --reason "<last error>"
  ```
  Detached (adds the handoff path):
  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-labels.sh escalate --issue <n> --reason "<last error>" --handoff <handoff path>
  ```
  Read `OUTCOME` and `CHANGED`. Act on the exit code:

  | Exit | Action |
  |------|--------|
  | 0 | Continue. |
  | 10 | Add the stderr reason to the escalation message below and continue. |
  | 20 | Add the stderr reason to the escalation message below and continue. |

  A `blocked` issue still needs human eyes: `review_label`, if present,
  stays.
- Print `#12 failed after 3 attempts. Escalating to you.` and continue
  with the next issue — never stop the whole batch for one escalation.

### 2d. Adopt native GitHub stacks (connected only, best-effort)

For each chain (connected component with ≥2 issues; singletons never),
once every issue in it finished Phase 2 successfully, run once, branches
in bottom-to-top topological order (a shared branch listed once; fewer than
two branches: skip):

```bash
gh stack init <branch-1> ... <branch-N>
```

Requires the `gh-stack` CLI extension. It is not installed
automatically and not checked by the Preflight section above — the
first sign of a missing extension is the failed run here. If it is
missing or the command fails for any reason, log one line
(`gh stack init failed for chain <lead-id>: <error>`) and continue — no
retry, no effect on recorded results. If any issue in the chain
escalated, skip the chain entirely and log
`Skipped stack adoption for chain <lead-issue-id>: <issue-id> escalated`.
Skip this step in detached mode.

### 2e. Review loop (default; skipped by `--no-review`)

Per issue, right after a successful Phase 2 (PR opened, or the detached
branch committed; in detached mode only after the branch's last issue,
when its PR description is ready). In a detached chain the last
issue's row and ID carry the review and the fix-round commit check
(step 4); the other issues of the chain are not reviewed on their own.
An escalated issue is never reviewed.
Cap = `ralph.review_rounds` (default 2); cap 0 means skip Phase 2e like
`--no-review` (no step 5, state `resolved`). Read `Rounds`, `Reviewed`
and `Verdict` from the issue's `ralph-run.md` row; `Rounds` at the cap
means skip to step 5 with `<X>` = the stored `Verdict`.

0. **Full suite.** Before every review, run the repo's bash suite on the
   branch, in the issue's working directory, against the base. Skip
   silently when the script exits 10 (no tests match: no note, no
   `Full suite:` line):
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/hooks/squad-suite.sh run --base <BASE_REF>
   ```
   A full run takes about 20 minutes on a large suite. On a fix round
   run it narrowed instead: add `--only <FAILED_TESTS of the previous
   run>` and `--changed-since <Reviewed>` (the previously failing tests
   plus the tests touched by the fix; if both are empty, skip). A narrowed
   run is never silent: it emits `NARROWED=yes` (exit 0 even when no test
   matches, `TESTS_RUN` 0) and `UNMATCHED_CHANGED`, the changed files with
   no same-named test (a shared file, say). Pass both to Reven in
   `Full suite:` so the gap is visible, and when `UNMATCHED_CHANGED` is
   not empty run the full suite instead of the narrowed one. Each test
   is killed after `--timeout` seconds (default 600); a timeout is a
   failure, named in `TIMED_OUT`. The script compares the branch's
   failures with the base's (run from a `git archive` export, itself a
   git repository, cached per base SHA, a base failure retried once
   before it is cached) and emits `TESTS_RUN`, `TESTS_FAILED`,
   `FAILED_TESTS`, `BASE_SHA`, `BASE_FAILED_TESTS`, `NEW_FAILURES`,
   `PRE_EXISTING`, `FLAKY`, `NARROWED`, `UNMATCHED_CHANGED`, `TIMED_OUT`, `DURATION_S`. Exit 0 whatever the
   failures are; any other non-zero exit besides 10 means no result: note
   the reason and run Reven without it. Pass the keys to Reven in step 1
   as `Full suite:`.
1. **Review.** Spawn the `reven` agent (Agent) with: connected, the PR
   number; detached, the branch and its base; the issue and its
   acceptance criteria; the mode; the `Full suite:` keys from step 0; and,
   when `.squad/review-context.md` exists, its content (at most 100 lines) labelled as extra
   user-supplied context. From the second review of an issue on, add the
   previous verdict and `git -C <wd> diff <Reviewed>..HEAD` as the scope
   and tell Reven to check that the previous blocking issues are
   resolved and to review only that diff, not the whole PR. Add
   `highest ID: B<n>` (the highest finding ID any earlier review of this
   issue used, withdrawn ones included) and, when the last fix round had
   contests, each one as `B<n>: <evidence>`, the evidence read from the
   issue's `B<n> contest:` lines after its last `review:` line in `progress.txt` (path from `where --file
   progress`), never from memory. Detached:
   also pass Cody's paste-ready PR description as the current description.
   Set
   `Reviewed` to HEAD and `Verdict` to the verdict after the review.
2. **Print the verdict** line (`Verdict: ...`) and the blocking issues
   and, when the brief had contests, Reven's `## Contest rulings`, in the
   conversation, verbatim, one review per issue. Then record each ruling:
   `B<n>: FINDING_WITHDRAWN <reason>` becomes `squad-lore progress append`
   `[ID] review: B<n> withdrawn: <reason>` and the finding leaves the open
   list; `B<n>: FINDING_UPHELD` adds `B<n>` to the upheld ids. Step 3
   writes both to the row. `/stats` and any `/goal` on top read the
   conversation.
   **Apply the description drift** (every review, whatever the verdict,
   before step 3 acts on it; never edits code, and the review's `Verdict:`
   is not affected by it). Save Reven's `## Description drift` section
   verbatim to `${TMPDIR:-/tmp}/ralph-desc-<ID>.md` (do not re-read the
   diff or rewrite the items), then connected:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/hooks/squad-pr-desc.sh apply --block <file> --pr <n>
   ```
   Detached (the PR does not exist yet; the items become handoff checklist lines):
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/hooks/squad-pr-desc.sh apply --block <file> --issue <ID> --handoff <handoff path>
   ```
   Read `OUTCOME`, `CHANGED`, `REPLACED`, `ADDED` and `MISSED`. Act on the exit code:

   | Exit | Action |
   |------|--------|
   | 0 | Continue. `MISSED` above 0: list the unmatched lines in the end-of-batch report. Connected and `CHANGED=yes`: re-read the PR body with `gh pr view <n> --json body` and check each `to:` and `add:` text is present; list any that is not in the report. |
   | 10 | The section is missing or malformed: re-run Reven once for the section only, then continue with the verdict as is and note the reason in the report. |
   | 20 | Note the stderr reason in the end-of-batch report and continue. |

   The next round's Reven (or the end of the loop) then sees the updated
   description.
3. **Classify the verdict:**
   - `APPROVED`, or `COMMENT` with nothing blocking: sort the notes under
     `## Observations` by their tag (a note without a tag counts as
     `other`). Count the round and `squad-lore progress append`
     `[ID] review: <verdict> r<N>`. Verdict `APPROVED` with `--atlas`: run
     2f before the next issue. Handle the notes in this order, then mark
     `resolved` as the last action (never before the `small` run is
     verified):
     - `small` notes: one Cody run as `cody resume` with
       `branch action: continue`, `open pr: no`, the same
       `branch`/`base`/`mode`, and all `small` notes as the task. Capture
       a baseline first and verify with the three git checks of 2b only
       (HEAD moved, clean tree, branch); there are no `B<n>` IDs, so no
       `squad-fix-parse.sh`. Then run the narrowed tests for the touched
       scripts and push (connected). This run is not a review round and
       never counts against `Attempts`. A run that fails verification or
       tests: the notes are `small not fixed` (listed in the report), no
       escalation; a dirty tree or wrong branch escalates through 2c.
       Run Reven again only when Cody's report says the fix changes
       behaviour: that is a new review with the same inputs. It counts as
       `Rounds` + 1 and `Contests` is unchanged; `CHANGES REQUESTED`
       follows the fix loop below (the row stays unresolved until the
       final verdict). Its own `small` notes are handled as `other`: no
       second `small` run.
     - `risk` notes that start with `possible:`, or with neither word: no
       issue. Handle them as `other`.
     - `risk` notes that start with `seen:`: one issue each, through
       `create-ticket` (as Chisel does). Write the body (link to the PR, quote of the note) to
       `<STATE_DIR>/drafts/ralph-<ID>/N<n>.md` (`mkdir -p`) and build
       `N<n>.json` with the `jq` under "Drafts" in
       `claude/modules/readiness/skills/chisel/SKILL.md` (schema
       `claude/core/schemas/draft.schema.json`): `--rawfile body` the `N<n>.md`,
       `dk` `N<n>`, `title` from the note, `parent` empty, `blocked_by` `[]`,
       `review` `none`, `project` empty; then set `meta.labels` to
       `["bug"]` (the jq writes `labels:[]`; `create-ticket` reads
       `.meta.labels`). Connected: the follow-up inherits the source issue's
       areas, written to `N<n>.areas` (empty when none):
       ```bash
       gh issue view <ID> --json labels | jq -r '.labels[].name | select(startswith("area:"))' > <STATE_DIR>/drafts/ralph-<ID>/N<n>.areas
       bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/create-ticket --draft <STATE_DIR>/drafts/ralph-<ID>/N<n>.json --batch-dir <STATE_DIR>/drafts/ralph-<ID> --extra-labels <STATE_DIR>/drafts/ralph-<ID>/N<n>.areas
       ```
       Detached: no `.areas` file and no `--extra-labels`.
       Read `OUTCOME`, `KEY`, `URL` and `REASON`. Act on the exit code:

       | Exit | Action |
       |------|--------|
       | 0 | `KEY` is the issue number (`OUTCOME=exists` too). It is not added to the running batch: the report lists it under `Queued last`. |
       | 10 | Any exit 10 (`REASON` apply-off, not-connected, no-create-verb, dependency-not-created): list the note as `risk` without a number and note the `REASON` in the report. |
       | 2, 20 | Same as exit 10; the stderr line goes in the report. |
     - `other` notes: the last action for the issue, after the `small` run
       and any re-review (so their `other` notes are included). Write
       `## Description drift` with one `- add: Not acted on: <note>` line
       per note to `${TMPDIR:-/tmp}/ralph-notes-<ID>.md`, then run
       `squad-pr-desc.sh apply` as in the description-drift step (connected
       `--pr <n>`; detached `--issue <ID> --handoff <handoff path>`, which
       appends them as handoff checklist lines), with the same exit table.
       No issue is created.
     Then record each note: `squad-lore progress append`
     `[ID] note <n>: small fixed | small not fixed | risk #<issue> | risk no issue | risk dropped | other dropped`;
     `risk no issue` ends with ` (areas: <a>, <b>)` from the `Area:` line of the source entry (issue body, or batch file entry in detached mode), when it has one.
     The Phase 3 `Notes:` line reads these lines back from `progress.txt`.
   - `INCOMPLETE` (Reven names what it did not read): not a fix request
     and not yet a round. Re-run Reven once per review round with
     `model: opus` and the same inputs. A second `INCOMPLETE` ends the loop: no Cody dispatch,
     `squad-lore progress append` `[ID] review: incomplete`, then the label call of step 5
     (state `needs-review` is recorded after it returns).
   - `CHANGES REQUESTED`: read `last` from the row's `Contests` first.
     `Rounds` + 1, except when `last` is `contest` (the review that ruled
     on a contest-only round continues the round counted at the review
     before it). Then, in one `run-row` write, set `Rounds` and
     `Contests=<used>/<upheld>/<open>/-`, with `open` the review's
     `## Blocking issues` IDs (withdrawn ones gone) and `upheld` the
     earlier and new upheld IDs that are still open, and
     `squad-lore progress append` `[ID] review: CHANGES REQUESTED r<N>`
     (the marker after which this round's `B<n> contest:` lines are
     read). Under the cap: step 4. At the cap: step 5.
   - Every contest withdrawn and nothing else blocking leaves the verdict
     `APPROVED`/`COMMENT`: handled by the first bullet.
   - Any other or missing `Verdict:` line: treat as `INCOMPLETE`.
4. **Fix round.** Re-dispatch Cody as `cody resume` with
   `branch action: continue`, `open pr: no`, the same `branch`/`base`/
   `mode`, and the review's blocking issues as the task. Before
   dispatching, capture a fresh baseline in `<wd>` (HEAD and
   `status --porcelain`). Pass Cody the open IDs (the row's `open`) and,
   for the upheld ones (the row's `upheld`), that they accept `FIX` or
   `ESCALATE` only. Afterwards run the parser first on Cody's summary
   (the `## Fix responses` section):
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/hooks/squad-fix-parse.sh --input <summary file> --open <open ids> [--upheld <upheld ids>]
   ```
   `--open` is the row's `open`. Read `FIXES`, `CONTESTS`, `ESCALATIONS`
   and `MISSING`. Act on the exit code:

   | Exit | Action |
   |------|--------|
   | 0 | Verify, then route by keys, below. |
   | 2 | Bad call: fix the call and retry once, else treat as exit 10. |
   | 10 | A stall (2b rules): counts against `Attempts`, may escalate through 2c; no push, no review. |

   Verify with the git checks of 2b (no success side effects: no
   `[ID] resolved` progress line, no detached handoff or label re-run);
   its commit check, requiring HEAD to differ from `Reviewed` and from the
   baseline, applies only when `FIXES` is not empty. A stall, including
   one that commits nothing when it should, counts against `Attempts` and
   may escalate through 2c; a review round itself never does. When
   `CONTESTS` is not empty, each contested ID needs a `B<n> contest:` line
   in `progress.txt` after the issue's last `review:` line; one missing is
   a stall (exit 10 path), so a contest-only round is never free.

   Route by keys (first match):
   - `ESCALATIONS` not empty: connected, push the branch first (the
     round's fixes must survive), then apply `squad-labels.sh needs-review`
     as in step 5 and `squad-lore progress append`
     `[ID] review: escalated B<n>: <reason>` for each (the reason is the
     text on the Cody line). No further review; record `needs-review`
     after the label call. Detached: no push.
   - `FIXES` not empty (with or without contests): set `last` to `fix`
     in `Contests`, push, back to step 1 with the contests in the brief.
     `Rounds` was settled at step 3 and is not touched here.
   - Only `CONTESTS`: the contest-only round, which does not touch
     `Rounds`. Under the per-issue cap of 1 (`used` is 0): set
     `Contests=1/<upheld>/<open>/contest`, push if Cody committed
     anything, back to step 1. `used` already 1: step 5 with the open
     contests listed.
   Connected pushes use `git -C <wd> push origin <branch>` (Cody does not
   push when `open pr: no`). Detached: no push.
5. **Out of rounds** without approval (or the contest cap reached): `squad-lore progress append`
   `[ID] review: N rounds, last verdict <X>`, adding
   `, unruled contests: B<n>, ...` when contests no Reven review ruled are
   still open, then apply the label (also
   after a second `INCOMPLETE`), connected:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-labels.sh needs-review --issue <n>
   ```
   Detached (adds the handoff path):
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-labels.sh needs-review --issue <n> --handoff <handoff path>
   ```
   Read `OUTCOME` and `CHANGED`. Act on the exit code:

   | Exit | Action |
   |------|--------|
   | 0 | Continue. |
   | 10 | Note the stderr reason in the end-of-batch report and continue. |
   | 20 | Note the stderr reason in the end-of-batch report and continue. |

   Only after the call returns, record the `ralph-run.md` state
   `needs-review` (label first, so a crash cannot leave the state without
   the label). The PR keeps `in_review`; `review_label` now keeps the issue out of the
   next `--parent` batch (Phase 1 review gate). Continue with the next issue.

Update the `ralph-run.md` row (`run-row`) after every review and fix round.
Ralph never merges.

### 2f. Atlas (only with `--atlas`; best-effort)

For an issue that ended `APPROVED`, connected mode, invoke the `atlas`
skill on its PR number (branch name in detached mode), so it gathers the
change, fills `brief.md` and renders the page. Record the page path the
render prints (`HTML`) for the Phase 3 report. Atlas never changes the
issue's state, labels or `ralph-run.md` row. A failure of any kind
(gather, brief or render exits non-zero, the skill is missing) is noted
for the report as `[ID] atlas failed: <reason>` and the batch continues;
Atlas never escalates, retries or fails the batch.

## Groups

These rules apply only to an accepted group. They replace the per-issue rules
of Phases 1b to 3 where they differ.

- **Rows and branch:** one `ralph-run.md` row per member, adjacent, with the
  same `Branch` and base `main`. The lead is the lowest issue number; the branch
  is `<lead>-<short-description>`.
- **One unit:** set the `State` of all proven rows together (every member until
  the parser names them), also with `--no-review`. On resume of an `--area` run,
  rows that share a `Branch` are that group; do not group again. With its PR
  open, run the parser with the PR body as both `--from` and `--body`; if every
  proven member reads `Refs` there, the PR was already unclosed: accept that
  exit 10 and go on to `needs-review`.
- **2a:** one Cody run and one PR. Give Cody the full text of every member and
  the line `group: #<a>, #<b> (lead #<lead>)`. Commits carry `[#<lead>]`, so
  2b checks the lead's ID. `Size: large` on any member applies to the run. Every
  retry gets the `group:` line and every member's text again.
- **2b:** `Attempts` lives on the lead's row. A summary with `ESCALATION:` is an
  immediate escalation; do not parse it. Else, after every implementation run
  (not a review fix or `small` run), save Cody's summary to a `mktemp` file and
  run the parser; with a PR open, add `--body` with a file holding the live body
  (`gh pr view <n> --json body -q .body`):
  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/hooks/squad-group-parse.sh --from <file> --issues <a,b> --lead <lead> [--body <body file>]
  ```
  Read `PROVEN`, `UNPROVEN`, `LEAD_PROVEN` and each `REASON`. Act on the exit code:

  | Exit | Action |
  |------|--------|
  | 0 | `LEAD_PROVEN=yes` and the 2b checks pass: success. `LEAD_PROVEN=no`: a retryable failure. |
  | 2 | Bad call: fix the call and retry once, else treat as exit 10. |
  | 10 | A failed attempt (stall rules). For a `body:` difference with the PR open, the retry's task is to correct the body. |

  A group has no no-op success. `PROVEN` and `UNPROVEN` are fixed at success.
  For each unproven member: set its row `State=skipped` and
  `squad-lore progress append` `[#N] leftover of group #<lead>: <reason>` (the
  text of its `REASON`). For each proven member, record the usual
  `resolved. PR:` line.
- **Lead not proven** after the last attempt, or an immediate escalation: no PR.
  Escalate the lead through 2c. Every other member is `skipped` with a leftover
  line (reason: its `REASON`, else `lead #<lead> not proven`) and is not
  escalated.
- **Structural trail:** once, with `--issue <lead>`.
- **2e:** once per group, on the lead's row (`Attempts`, `Rounds`, `Reviewed`,
  `Verdict`, `Contests`). Reven and each fix-round Cody get every member's text
  and the `group:` line; Reven also gets the `## Group evidence` block. A fix
  round never changes `PROVEN` or `UNPROVEN`; after each one run the parser again
  with `--body`, `--from` the saved summary (a mismatch: as in 2b). Copy the
  final state to every proven member. Label calls (`needs-review`, or
  `escalate` after the PR opened) run once per proven member, never for an
  unproven one.
- **No approval:** before those label calls (out of rounds, escalated finding,
  second `INCOMPLETE`, or `escalate` after the PR opened), the PR must close
  nothing:
  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/hooks/squad-pr-desc.sh unclose --pr <n>
  ```
  Read `OUTCOME` and `CHANGED`. Exit codes as for `apply`: 0 continue; 2 fix the
  call and retry once; 10 and 20 note the stderr reason in the report and continue.
  For an unclosed PR the report says that a human who approves it must restore
  the `Closes` lines; on exit 20, that it still closes its issues and must not be
  merged as it is.

## Phase 3: end of batch report

Detached: first set `Status: executed` in the batch file. Set `Status: complete` with `squad-run.sh run-status`.

  Ralph complete.
  Handoff:   <path> (detached only — replay into your tracker)
  Resolved:  N issues   (needs-review issues are not counted here)
  Needs review: [#14, ...]   (own line; omit when empty)
  Reviewed:  [#12 APPROVED r1, #14 APPROVED r2, #15 needs-review r2]   (omit with --no-review)
  In review: [#12, #14, ...]
  Atlas:     [#12 <page path>, #14 failed: <reason>]   (only with --atlas)
  Escalated: [#13] -- <reason>
  Skipped:   [#15] -- blocked by escalated issue
  Leftovers: [#16 of group #14 -- <reason>]   (unproven group members; omit when empty)
  Queued last: [#31, ...]   (risk issues created from review notes; omit when empty)
  Notes:     one line per note, `[ID] note <n>: small fixed | small not fixed | risk #<issue> | risk no issue | risk dropped | other dropped`   (omit when none)

Archive `.squad/review-context.md` if it exists: move it to
`.squad/review-context-archive/review-context-<YYYYMMDD-HHMM>.md` (like
`forge/archive/`), so it never leaks into the next batch.

A batch that ran in worktrees ends with
`bash ${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore checkpoint --note "<line>"` (one `[YYYY-MM-DD HH:MM] [ralph] ...` line).

## Context between iterations

Each Cody invocation is a fresh context. Persist (via `squad-lore progress append`) in
`.squad/progress.txt`, one line per resolved issue (Ralph injects only
its last 30 lines into Cody; the file itself is never truncated):

  [#12] 2026-04-08 committed on 12-reservations (base: main). Added table.
  [#13] 2026-04-08 resolved. PR: #41 (base: 12-reservations). Migration in db/migrations/.

## Rules

- Never write code; always delegate to Cody.
- Never skip an issue without logging why; never proceed past a cycle.
- Without `--area`, blockers outside the batch count as resolved. With it,
  closed blockers do.
- Containers are never nodes: never claimed, retried, escalated,
  state-changed, or commented on.
- Review rounds (Phase 2e) never count against the 3 attempts; a Cody
  stall inside a review round does. Ralph never merges.
- Max 3 attempts per issue (stalls + failures shared); then escalate and
  continue. Immediate-escalation conditions skip retries.
- Never classify from Cody's summary alone — verify with git (2b).
- Never repair a branch mismatch — stop the batch; re-dispatching Cody
  is the only recovery action Ralph takes.
- Write `progress.txt` in English regardless of conversation language.

## Session log

Append to `.squad/session.log` with `squad-lore progress log --source ralph --line "<text>"`
(the script adds the timestamp and `[ralph]`); the lines read:

  [YYYY-MM-DD HH:MM] [ralph] start — batch: [ISSUE-IDs], branch: <branch>
  [YYYY-MM-DD HH:MM] [ralph] end — resolved: N, escalated: [...], skipped: [...]

`<branch>` is `git branch --show-current` (`detached` if empty; the log script turns that into `none` when the root is not a git repository). The
SessionEnd hook closes a start that has no end by matching this branch, so
keep the `— branch:` field exactly in this form.

Per-issue detail stays in `progress.txt`; the log records batch
boundaries only.

---

> **Note:** Ralph spawns Cody via the native Agent tool. Cody must be
> provided by the agent-squad plugin (`agent-squad:cody`, or `cody`).
