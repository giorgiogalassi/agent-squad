# Path Resolution

The algorithm behind `path-resolve.sh`, the shared utility whose output
the SessionStart hook `squad-env.sh` exports once per session as
`SQUAD_VAULT_PATH`, `SQUAD_PROJECT_ROOT`, `SQUAD_DISPLAY_NAME`,
`SQUAD_DIR` and `SQUAD_TRACKER_MODE`. Skills and agents read those
variables and fall back to running the script when they are unset.

> **This document is not read by any skill or agent at runtime — the
> script is.** That distinction matters and is deliberate. Iteration 19
> (see `JOURNAL.md`) removed the squad's shared runtime-context files on
> the grounds that nothing in the runtime depended on them: skills stayed
> self-contained, so a file only humans read couldn't drift from what the
> runtime actually did, because the runtime didn't touch it. That
> principle is why this fix lives in a *script*, not a *skill* other
> skills invoke: a skill has no return-value semantics — "call the
> orient skill" means "load its prose into context and hope the model
> acts on it," which is exactly the kind of soft dependency Iteration 19
> rejected. A script has none of that ambiguity: every skill already runs
> Bash commands as a matter of course (`git rev-parse`, `date`, `mkdir
> -p`), so "run this script" is not a new category of instruction, and
> its output is unambiguous, parseable text, not advisory prose. This
> document exists purely so a human updating the algorithm has the
> rationale and the verification in one place — it is never the thing a
> skill loads.

## The bug

Every skill's path resolution used to start from `git rev-parse
--show-toplevel` to find the project root, then look that path up in
`<vault>/lore-config.json`'s `projects` map (keyed by absolute CWD path),
or take its basename as a fallback project name.

That breaks the moment a skill runs inside a linked git worktree — which
`claude -w` worktrees are. `--show-toplevel` returns the *linked worktree's
own* directory, not the main repository's. Verified directly, in a
throwaway repo with one linked worktree:

```
main toplevel:   /tmp/wt-test/main
linked toplevel: /tmp/wt-test/linked
```

Different absolute path, different basename. A skill invoked from inside
a linked worktree would fail the `lore-config.json` lookup entirely —
Seed would treat it as a new project and record a mapping for the
worktree path itself, while every other skill stops with *"run /seed
first"*. Worse, several skills fall back to
the CWD basename as the project name when no mapping exists, which means
`progress.txt`, `architecture.md`, `chisel-config.json`, and every other
vault file would silently read from and write to a namespace named after
the *branch* — fragmenting the very evidence trail the worktree session exists to
preserve.

## The fix

```bash
git rev-parse --path-format=absolute --git-common-dir
```

reliably returns the *main* repository's `.git` directory regardless of
which worktree the command runs from. Verified directly, same repo:

```
from MAIN:   /tmp/wt-test/main/.git
from LINKED: /tmp/wt-test/main/.git      # same answer, from the linked worktree
```

The project root is the parent of that path — correct uniformly, whether
the current directory is the main checkout or any linked worktree, no
conditional branching required. This is a native git primitive (`git
worktree` itself relies on the common-dir/git-dir split internally), not
a convention of any one tool, so it's robust to worktrees however they were created.

`--path-format=absolute` requires git 2.31+ (released March 2021). Git
older than that does **not** fail on the unrecognised flag — verified
directly: `git rev-parse` echoes any option it doesn't recognise back to
stdout as a literal extra line and keeps processing the rest of the
command, exiting 0. A naive `[ -n "$COMMON_DIR" ]` check can't tell that
apart from success, so `path-resolve.sh` instead validates the output:
it must be exactly one line and an existing directory. `path-resolve.sh`
falls back to plain `git rev-parse --show-toplevel` when that validation
fails, matching this project's existing "degrade gracefully, don't
hard-fail on a missing capability" convention (see Seed's "if a file
does not exist, continue without it").

**Submodules.** `--git-common-dir` from inside a submodule resolves to
`<super>/.git/modules/<name>`, not the submodule's own root — verified
directly with a real submodule fixture. `path-resolve.sh` checks `git
rev-parse --show-superproject-working-tree` first; when that's non-empty
(we're inside a submodule) it skips the common-dir path entirely and
uses `--show-toplevel` (the submodule's own checkout root) instead. This
correctly resolves a plain submodule checkout, but a submodule opened as
a linked worktree is not supported — an intersection this project does
not attempt to resolve.

## The script

`lore/hooks/path-resolve.sh` (Lore's; squad files call it as `squad-lore resolve`) implements the algorithm above plus the
`lore-config.json` lookup, and prints six lines to stdout:

```
VAULT_PATH=<resolved vault path>
PROJECT_ROOT=<resolved project root, correct even inside a linked worktree>
DISPLAY_NAME=<mapped display name, or empty if none exists yet>
SQUAD_DIR=<where project knowledge lives>
TRACKER_MODE=<connected|detached>
STATE_DIR=<vault>/projects/<name>/<state_dir>
```

`DISPLAY_NAME` and the `context` map are read from `<vault>/lore-config.local.json`
first, then `<vault>/lore-config.json` (#355). The local file is optional, untracked
and has the same schema; it maps projects whose name must stay out of the vault
remote. An entry there wins per key, and an unreadable local file is ignored.

When neither file maps the root, the script also reads the `lore-config.json` of
the vault's open session worktrees (`<vault>/.claude/worktrees/lore-*`), newest
commit first (#440). In a PR-mode vault `lore map` commits the mapping only on the
session branch until the vault PR merges, so without this lookup `DISPLAY_NAME` stays
empty for the rest of the session and every later one. If two session branches map
the root to different names, the newest wins and one stderr line names the conflict.
Only directories `git worktree list` has count (#725): a leftover directory under
`.claude/worktrees/` is ignored here and by `SQUAD_DIR`.
After the PR merges and the worktree is cleaned up, the checkout's config answers
and the lookup is a no-op. It is read-only; direct and local-only vaults reach it too, but it matches nothing there.
A session that just ran `lore map` re-runs `path-resolve.sh` (or `squad-env.sh`) to
pick the mapping up; a new session gets it from SessionStart.

`graph.json` is knowledge, not state (#454): it lives in `SQUAD_DIR` beside
`architecture.md`, `scout-cache.md` and `graph.html`, and Seed commits it with them.
`squad-graph.py` therefore resolves it through `lore root` rather than trusting a
`SQUAD_DIR` from the environment, which predates a session worktree created later:
`extract` (no `--out`) writes under the write root, and `render` (no `--graph`)
reads the session worktree's copy. Only the run-state files (`graph-cache.json`,
`graph-timeline.jsonl`) follow `STATE_DIR`. The vault checkout never holds an
untracked `graph.json`.

The root is the physical path (`pwd -P`), and `lore map --root` stores the physical
path too, so `/var` vs `/private/var` and symlinks match. A directory that is not a git
repository has no git root: its physical cwd is a candidate and becomes `PROJECT_ROOT`
only when a config (local, tracked or session worktree) maps it. An unmapped non-git
directory keeps `PROJECT_ROOT` and `DISPLAY_NAME` empty.

`TRACKER_MODE` is resolved by the script, never passed by the model:
detached mode is a safety property (privacy, user-owned tickets). Lore
itself names no tracker file (#740). By convention a `<name>-config.json`
in the state dir with `<name>.mode` set to `connected` makes the project
connected, with no env var and no registration, so Lore's own hooks (which
call `path-resolve.sh` directly) resolve it the same as `squad-lore`. A
client may instead pass the file name as `LORE_MODE_FILE` and the jq path
of the mode key as `LORE_MODE_KEY`; when both are set they win over the
convention. The value is `connected` only when `jq` can read it and it is
exactly `connected`. Any doubt (file missing, key missing, unrecognized
value, `jq` unavailable) yields `detached`, plus one stderr line when a
named file is named but unusable. A missing mode is `detached` here, because this
value gates writes to a tracker and must fail safe.

`TRACKER_MODE` is about squad tickets only: where Chisel and Ralph write.
It does not say where the project's real issue and PR live. Reven reads
those from the `## Issue tracker and PR host` section of `architecture.md`
(read-only), whatever `TRACKER_MODE` is; without the section it falls back
to the prompt, local files and, when connected, `gh`.

`STATE_DIR` is the per-project vault state directory. Its name comes only
from the top-level `state_dir` key of `lore-config.local.json` /
`lore-config.json` (a single path segment; the local file wins). Key absent:
`.squad` when any `<vault>/projects/*/.squad/` already holds a state file
(`session.log`, `progress.txt`, `ralph-run.md`, `chisel-config.json`, `inbox/`,
`issues/`; existing vaults keep working, nothing moves), else `.lore`.
Project knowledge in `SQUAD_DIR` (`architecture.md`, `scout-cache.md`, `forge/`,
`prd/`) does not count: `SQUAD_DIR` stays `.squad` by design, and if it counted,
Seed's first write would flip the name for the whole vault (#442). This keeps
`path-resolve.sh` read-only; pinning the value into `lore-config.json` on first
write was not taken because it would turn a read path into a commit (and, in a
PR-mode vault, a session-branch commit). No env var or client flag changes
the name, so two clients resolving the same project agree. `STATE_DIR` is always
in the vault, also for `context: repo` projects, and `squad-env.sh` exports it as
`SQUAD_STATE_DIR` and `LORE_STATE_DIR`. `path-resolve.sh --state-name` prints
just the name (for scripts that hold a vault and a project name but no
project root). Vault-side scripts build state paths from `STATE_DIR`;
`squad-lint.sh` check 12 fails on a literal `.squad` in `claude/hooks`.

`SQUAD_DIR` is `<vault>/projects/<name>/.squad` by default (unchanged by `state_dir`), or
`<PROJECT_ROOT>/.squad` when `lore-config.json` has
`"context": {"<project root>": "repo"}` (a top-level map keyed by project
root, like `projects`; absent or any other value means `vault`). Only
`architecture.md`, `scout-cache.md`, `forge/` and `prd/` follow it;
`status.md`, `decisions.md`, `preferences/`, `session.log`,
`chisel-config.json`, `progress.txt` and `issues/` always stay in the
vault. Exactly one location per project, never mirrored. The script only
reports the path; Seed creates a missing `SQUAD_DIR`, every other skill
stops with a clear error instead of falling back to the vault. Reading
`context` needs `jq`; without it the default (vault) applies.

It reports facts, not policy. What a caller does with an empty
`DISPLAY_NAME` differs by skill — Seed does first contact itself
(names and records the mapping); Forge, Archy, Chisel, and Ralph fall back to the
basename of `PROJECT_ROOT` and continue; Lore handles repair (re-mapping,
migration), so it reads `PROJECT_ROOT` and proceeds to its own naming
flow regardless. The script doesn't decide any of that —
every skill's own text (next to its fallback line) still states its own
policy inline, exactly as before. Only the mechanical resolution step moved into the script.

Every skill and agent now carries one fallback line instead of a
protocol block: use `$SQUAD_VAULT_PATH`, `$SQUAD_PROJECT_ROOT`,
`$SQUAD_DISPLAY_NAME`, `$SQUAD_DIR` and `$SQUAD_TRACKER_MODE` (exported by
`squad-env.sh`); if `$SQUAD_PROJECT_ROOT` is unset (headless `claude -p`,
evals), run `${CLAUDE_PLUGIN_ROOT}/core/hooks/squad-lore resolve` and read its
`KEY=value` lines (`VAULT_PATH`, `PROJECT_ROOT`, `DISPLAY_NAME`,
`SQUAD_DIR`, `TRACKER_MODE`, `STATE_DIR`; parse by key, not position). `squad-lint.sh`
forbids the full block and requires the fallback.

## No repo mode (#590)

Project state always lives in the vault. `path-resolve.sh` does not read
`<PROJECT_ROOT>/.squad/config.json` (the removed `memory: repo` mode, whose only writer
`/ready --init` was removed in #587). A project with that file and no vault mapping exits
10 with `run /lore start`; no repo-mode `SQUAD_DIR` is ever emitted.

`SQUAD_ALLOW_UNMAPPED` (any non-empty value) turns off the exit 10 for an unmapped repo:
`path-resolve.sh` then resolves it against the default vault instead of stopping. It is
set by first-contact callers (`lore map`, `lore need`) and is not an operator switch. The
SessionStart and SessionEnd hooks (`lore-orient.sh`, `lore-checkpoint.sh`) do not set it:
they call `path-resolve.sh` with stderr discarded, so an unmapped repo (exit 10) leaves
them exit 0 with at most one line of output.

`path-resolve.sh --project-root` prints only `PROJECT_ROOT=` (no mapping lookup, exit 0).

## What does NOT change

Actual git operations scoped to the current checkout — branch name,
diff, commit, push — stay relative to the real CWD (the worktree, when
running inside one). Only *vault/display-name resolution* uses the
recovered project root instead of the raw CWD. Two things that look like
this fix but deliberately aren't touched by it:

- `worktree.sh` `hook-create` resolves the *worktree's own* absolute path
  with `git -C <worktree-path>` calls — correct as-is, not part of this
  fix.
- `lore-orient.sh`'s evidence section (`Branch: ...`, `Recent commits:
  ...`) intentionally uses the ambient working directory, not
  `PROJECT_ROOT` — a session's branch/commit evidence should reflect
  wherever it actually is, which may be a linked worktree on a different
  branch than the main checkout. Only the vault lookup needed the
  common-dir fix; the evidence-gathering git calls were changed from `git
  -C "$ROOT"` to plain `git` for exactly this reason.

## Where decisions live per context

With the default (vault) context, design decisions live in
`<vault>/projects/<name>/decisions.md`. A project declared `context: repo` in
`lore-config.json` keeps them in the repository instead (`JOURNAL.md` for
agent-squad), and the vault's `decisions.md` holds only vault-only rules. So a
session started from the vault can find them, `/seed` and `lore start` run
`lore-journal-pointer.sh`, which writes a one-line header into `decisions.md`
and a line under `## Context refs` in `status.md` naming
`<PROJECT_ROOT>/JOURNAL.md` (marked missing when the file does not exist), and
the SessionStart orientation includes the last 40 lines of that `JOURNAL.md`.

## Installing the script

`path-resolve.sh` is a required dependency, not an optional hook: every
skill's fallback and the env hook reach it through `squad-lore resolve`. It ships with
Lore (`lore/hooks/`, next to `lore-orient.sh`, which also calls it), so
installing the Lore plugin installs it; without Lore, `squad-lore` exits 20.
See `README.md`'s Installation section.

## Files carrying this fix

Grep for `path-resolve.sh` to verify:

- `claude/modules/readiness/skills/{forge,archy,chisel}/SKILL.md`, `claude/skills/{ralph,seed}/SKILL.md`
- `claude/agents/{cody,reven,lore}.md`
- `lore/hooks/lore-orient.sh`
- `lore/hooks/path-resolve.sh` — the actual implementation; everything
  else calls it.

## No project (#441)

When there is no project (no git root and no config mapping the directory),
`path-resolve.sh` emits `PROJECT_ROOT=`, `DISPLAY_NAME=`, `SQUAD_DIR=` and
`STATE_DIR=` empty and stays silent about `chisel-config.json`; it never builds
a path with an empty `projects//` segment. Writers (`squad-lore progress`, `squad-run.sh`,
`lore event`) exit 10 with `no project mapped for <root>; run /seed or /lore
start`; `cody-checkpoint.sh` (a hook) notes it on stderr and exits 0.

## Local-only vault state (#455)

Some files Lore writes are never committed. `lore_vault_excludes` (lore-common.sh,
the only list, `SQUAD_LOCAL_ONLY_PATTERNS`) idempotently adds them to `.git/info/exclude`;
`lore event`/`fold`, SessionStart (before the start-HEAD record) and SessionEnd call it.
That file lives in the common git dir, so one rule covers the vault checkout and every
session worktree, and a landed worktree's non-forced `git worktree remove` is not
refused by them. No `.gitignore` is needed or touched.

- Local-only (excluded), relative to `projects/<name>/`: `.lore-checkpoint.log`,
  `.decisions-lint`, `<state>/inbox/` (incl. `.claimed-*`), `<state>/sessions/`,
  `<state>/last-rebuild*`, `<state>/graph-cache.json`.
- Committed working state (stays trackable): `progress.txt`, `ralph-run.md`,
  `session.log`, `status.md`, `decisions.md`, `<state>/graph-timeline.jsonl` and the
  knowledge files (`graph.json`, `architecture.md`, ...).
- `<state>/atlas/<id>/` (squad-atlas.py output) is committed: the atlas script commits it
  itself (`[atlas] gather`/`render`), so it is not excluded.
