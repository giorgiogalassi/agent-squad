# Known limits

Limits that we know and accept. Each one was found in a review, is unlikely or does little harm,
and has no report of a real case. Open an issue only when one of them really happens.

| Where | What can happen | Why we accept it | Source |
|---|---|---|---|
| `squad-run.sh run-rename` | A kill in the middle leaves a `ralph-run.md.bak.<pid>` file. | The real file is not touched. You can delete the copy. | [#742](https://github.com/giorgiogalassi/agent-squad/issues/742) |
| `lore-nudge.sh` | A Stop that is retried with an unchanged transcript gets no nudge for 24 hours. | A normal Stop always has a longer transcript. | [#759](https://github.com/giorgiogalassi/agent-squad/issues/759) |
| Lore hook guard | A hook that dies after it takes the guard blocks the same event for 24 hours. The session can start without its orientation. | A new session, or a longer transcript, has a new guard. | [#760](https://github.com/giorgiogalassi/agent-squad/issues/760) |
| `cody-checkpoint.sh` | When Lore is missing, the hook stops before it writes the `progress.txt` line. | It stops with an error on purpose, so nothing is lost in silence. | [#763](https://github.com/giorgiogalassi/agent-squad/issues/763) |
| `lore-orient.sh` | In the first session after an install, lines from agent-squad can show as third-party text. | The text is still there. The next session shows it correctly. | [#766](https://github.com/giorgiogalassi/agent-squad/issues/766) |
| `lore commit` | Each write asks GitHub for merged PRs, up to 8 seconds for each worktree. | The call has a limit, and the write continues when it fails. | [#796](https://github.com/giorgiogalassi/agent-squad/issues/796) |
| `lore migrate okf` | If `git mv` fails and another process stages files at that moment, they go into the same commit. | The migration runs once for each vault, by hand. | [#798](https://github.com/giorgiogalassi/agent-squad/issues/798) |
