---
name: lore
description: >
  Slash-command entrypoint for the Lore second-brain agent. Triggers:
  /lore start (first contact, migration, re-mapping), /lore prefer "<decision>", /lore decide, /lore supersede, /lore audit, /lore check, /lore recover, /lore tidy, /lore break, /lore notes, /lore read, /lore next, /lore brief, /lore view, /lore links, /lore near, /lore find.
  This skill exists so Lore's subcommands work as slash-commands; it
  delegates immediately to the Lore agent and does no work itself.
  Do NOT use for planning, implementation, architecture, or code review.
allowed-tools: Agent, SendMessage
---

# Lore (entrypoint)

A thin wrapper: it resolves the naming collision where `lore start`
reads like a slash-command but Lore is a subagent that must be delegated
to explicitly.

Delegate to the `lore` agent immediately, passing the subcommand and
arguments exactly as received:

- `/lore start [--local]`  → lore start [--local]
- `/lore prefer "<text>" [--global|--project|--decision]`  → lore prefer "<text>" [flag]
- `/lore decide "<title>: <body>" [--supersedes "<date> <title>[ (<scope>)]"]... [--in-part [--restates]] [--rule]`  → lore decide with the same arguments
- `/lore supersede "<title>"... [--by "<title>"|--by-new "<title>: <body>"]`  → lore supersede with the same arguments
- `/lore audit [project]`  → lore audit [project]
- `/lore check [--fix] [--all] [--project <name>]`  → lore check with the same arguments (from the vault root it is vault-wide by default; `--project` scopes it)
- `/lore recover`          → lore recover
- `/lore tidy [--merge [<repo>#]<n>]...`  → lore tidy with the same arguments (cleanup, no checkpoint)
- `/lore break [--close] [--resume <project>=<text>]...`  → lore break; pass the user's own words verbatim with it, the agent reads them for short break vs end of day
- `/lore next [--all] [--human]`  → lore next with the same arguments (open ACTION/RESULT lines of active projects, grouped, owner-marked)
- `/lore brief [--check <file>]`  → lore brief with the same arguments (inputs of the ranked start-of-session brief; the agent writes it within max_lines)
- `/lore notes [<project>] [--all] [--propose]`  → lore notes with the same arguments (one line per note, no text)
- `/lore view [--cold] [--no-open]`  → lore view with the same arguments (offline link graph page)
- `/lore links <file>`, `/lore near <file> [--depth <n>]`, `/lore find <text>`  → the same lore verb with the same arguments (one line per result)
- `/lore read <file>[#<anchor>] [--rules]`  → lore read with the same arguments (one section of a note)

Never interpret, summarize, or pre-process the subcommand; never read or
write the vault yourself. All behavior, confirmation rules, and output
belong to the agent. No recognized subcommand → list the eleven above and
stop.

Lore returns any write that needs an explicit yes (Tier 2) as a proposal.
Show the proposal to the user and ask. On a yes, resume the same agent
(SendMessage) with `User confirmed: "<the user's reply, verbatim>"`; on
anything else, tell the agent nothing and stop.
