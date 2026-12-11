#!/usr/bin/env bash
# Tests claude/core/hooks/squad-env.sh: the SessionStart export of the resolved
# squad paths to $CLAUDE_ENV_FILE. Plain bash 3.2 + git; fixtures under one
# mktemp root, explicit git identity (CI has none).
set -u
export SQUAD_INCIDENTS=off
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$REPO_ROOT/claude/core/hooks/squad-env.sh"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-env

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
G() { git -c user.name=T -c user.email=t@example.com "$@"; }

# Plugin-like hooks dir copy: the hook finds path-resolve.sh next to itself.
mkdir -p "$TMPROOT/hooks"
mkdir -p "$TMPROOT/core/hooks"
# The installed layout of step 1 (#590): core/hooks/{path-resolve.sh,lore-core} and
# hooks/lore are forwarding stubs into lore/hooks/, so the shim runs Lore through the stub.
cp "$REPO_ROOT/claude/core/hooks/squad-env.sh" "$REPO_ROOT/claude/core/hooks/squad-common.sh" "$REPO_ROOT/claude/core/hooks/squad-lore" "$REPO_ROOT/claude/core/hooks/squad-arch-drift.sh" "$TMPROOT/core/hooks/"
mkdir -p "$TMPROOT/lore/hooks" "$TMPROOT/lore/.claude-plugin"; cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"; cp "$REPO_ROOT/lore/.claude-plugin/plugin.json" "$TMPROOT/lore/.claude-plugin/"
LORE_PV="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$TMPROOT/lore/.claude-plugin/plugin.json" | head -n 1)"
# Never touch the real ~/.local/share/lore: every run gets its own data home.
export HOME="$TMPROOT/home"; mkdir -p "$HOME"
export XDG_DATA_HOME="$TMPROOT/xdg"
SHIM="$XDG_DATA_HOME/lore/bin/lore"
H="$TMPROOT/core/hooks/squad-env.sh"
# The shim is Lore's (#597): its own SessionStart hook installs it; squad-env.sh only reads it.
bash "$TMPROOT/lore/hooks/lore-env.sh" </dev/null >/dev/null 2>&1

VAULT="$TMPROOT/vault"
PROJ="$TMPROOT/my proj"          # space on purpose
mkdir -p "$VAULT/projects/proj/.squad" "$PROJ"
G init -q "$PROJ"
G -C "$PROJ" commit -q --allow-empty -m init
printf '{"chisel":{"mode":"connected"}}\n' > "$VAULT/projects/proj/.squad/chisel-config.json"
printf '{"projects":{"%s":"proj"}}\n' "$PROJ" > "$VAULT/lore-config.json"
G -C "$PROJ" worktree add -q "$TMPROOT/wt" -b wt-branch >/dev/null 2>&1

# run <cwd> <envfile>: feeds hook input with that cwd, like SessionStart does.
run() {
  (cd "$TMPROOT" && printf '{"cwd":"%s","source":"startup"}' "$1" \
    | SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$2" bash "$H"); echo $?
}
# val <envfile> <KEY>: evaluate the env file in a clean shell and print KEY.
val() { (env -i bash -c ". \"\$1\"; printf '%s' \"\${$2-UNSET}\"" _ "$1" 2>/dev/null); }

E="$TMPROOT/env1"; : > "$E"
rc="$(run "$PROJ" "$E")"
[ "$rc" = 0 ] && ok "startup: exit 0" || bad "startup: exit $rc"
[ "$(val "$E" SQUAD_PROJECT_ROOT)" = "$(cd "$PROJ" && pwd -P)" ] || [ "$(val "$E" SQUAD_PROJECT_ROOT)" = "$PROJ" ] \
  && ok "startup: SQUAD_PROJECT_ROOT survives a path with a space" || bad "startup: root '$(val "$E" SQUAD_PROJECT_ROOT)'"
[ "$(val "$E" SQUAD_DISPLAY_NAME)" = proj ] && ok "startup: SQUAD_DISPLAY_NAME" || bad "startup: display name"
[ "$(val "$E" SQUAD_VAULT_PATH)" = "$VAULT" ] && ok "startup: SQUAD_VAULT_PATH" || bad "startup: vault"
[ "$(val "$E" SQUAD_DIR)" = "$VAULT/projects/proj/.squad" ] && ok "startup: SQUAD_DIR" || bad "startup: dir '$(val "$E" SQUAD_DIR)'"
[ "$(val "$E" SQUAD_TRACKER_MODE)" = connected ] && ok "startup: SQUAD_TRACKER_MODE" || bad "startup: mode"

# Idempotence: clear and compact re-fire the hook on the same file.
printf 'export OTHER=keepme\n' >> "$E"
run "$PROJ" "$E" >/dev/null; run "$PROJ" "$E" >/dev/null
n="$(grep -c '^export SQUAD_' "$E")"
[ "$n" = 6 ] && ok "clear/compact: still exactly 6 SQUAD_ lines" || bad "clear/compact: $n SQUAD_ lines"
grep -q '^export OTHER=keepme$' "$E" && ok "clear/compact: foreign lines kept" || bad "clear/compact: foreign line lost"

# Resume: the hook input says source=resume; the values are written the same.
R="$TMPROOT/envr"; : > "$R"
(cd "$TMPROOT" && printf '{"cwd":"%s","source":"resume"}' "$PROJ" | SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$R" bash "$H")
[ "$(val "$R" SQUAD_DISPLAY_NAME)" = proj ] && ok "resume: values written" || bad "resume: display name '$(val "$R" SQUAD_DISPLAY_NAME)'"

# Shim and LORE_BIN (#428).
[ "$(val "$E" LORE_BIN)" = "$SHIM" ] && ok "env: LORE_BIN is the shim path" || bad "env: LORE_BIN '$(val "$E" LORE_BIN)'"
[ -n "$(val "$E" LORE_STATE_DIR)" ] && [ "$(val "$E" LORE_STATE_DIR)" != UNSET ] && ok "env: LORE_STATE_DIR exported" || bad "env: LORE_STATE_DIR"
n="$(grep -c '^export LORE_BIN=' "$E")"
[ "$n" = 1 ] && ok "clear/compact: exactly one LORE_BIN line" || bad "clear/compact: $n LORE_BIN lines"
[ -x "$SHIM" ] && ok "shim: installed (by lore-env.sh) and executable" || bad "shim: missing or not executable"
[ "$("$SHIM" version 2>/dev/null | sed -n 's/^VERSION=//p')" = "$LORE_PV" ] \
  && ok "shim: 'version' prints the lore plugin version" || bad "shim: version '$("$SHIM" version 2>&1)'"

# squad-env.sh never writes the shim (#597): a foreign shim stays byte-identical, no PATH line.
printf '#!/bin/sh\nLORE_PLUGIN_DIR=%s\nLORE_VERSION=0.1.0\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$TMPROOT/lore" > "$SHIM"
before="$(cat "$SHIM")"
run "$PROJ" "$E" >/dev/null
[ "$(cat "$SHIM")" = "$before" ] && ok "shim: squad-env.sh leaves the shim untouched" || bad "shim: squad-env.sh rewrote the shim"
grep -q '^export PATH=' "$E" && bad "env: CLAUDE_ENV_FILE has a PATH= line" || ok "env: no PATH= line"
bash "$TMPROOT/lore/hooks/lore-env.sh" </dev/null >/dev/null 2>&1
ls "$XDG_DATA_HOME/lore/bin" | grep -qv '^lore$' && bad "shim: temp file left behind" || ok "shim: no temp file left behind"

# The shim reaches Lore (#590): `event` lands in the inbox.
out="$("$SHIM" event --project proj --source test --kind note --line "via the stub" --vault "$VAULT" 2>&1; echo "rc=$?")"
case "$out" in *"rc=0") ok "shim: event exits 0" ;; *) bad "shim: event '$out'" ;; esac
grep -lq 'via the stub' "$VAULT"/projects/proj/.squad/inbox/*.ev 2>/dev/null \
  && ok "shim: event written to the inbox" || bad "shim: event not in the inbox"

# Shim whose plugin dir is gone: `event` exits 0 silently, other verbs exit 20.
mv "$TMPROOT/lore/hooks/lore" "$TMPROOT/lore/hooks/lore.off"
out="$("$SHIM" event x 2>&1; echo "rc=$?")"
[ "$out" = "rc=0" ] && ok "shim: plugin gone, event exits 0 silently" || bad "shim: event '$out'"
out="$("$SHIM" commit 2>&1; echo "rc=$?")"
case "$out" in "lore: plugin not found at "*"rc=20") ok "shim: plugin gone, other verb exits 20 with a stderr line" ;; *) bad "shim: commit '$out'" ;; esac
mv "$TMPROOT/lore/hooks/lore.off" "$TMPROOT/lore/hooks/lore"

# No HOME and no XDG_DATA_HOME: no shim, no LORE_BIN.
NE="$TMPROOT/envnone"; : > "$NE"
(cd "$TMPROOT" && printf '{"cwd":"%s"}' "$PROJ" | env -u HOME -u XDG_DATA_HOME SQUAD_ENV_SHIM_WAIT=0 SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$NE" bash "$H" >/dev/null)
grep -q '^export LORE_BIN=' "$NE" && bad "env: LORE_BIN exported without HOME/XDG" || ok "env: no LORE_BIN without HOME/XDG"
# No shim can be found without HOME/XDG: squad-lore exits 20 (Lore missing) and nothing is exported (#594).
[ ! -s "$NE" ] && ok "env: nothing exported without HOME (Lore missing)" || bad "env: exported something without HOME"

# Shim missing (first session, Lore not yet started): squad-env.sh waits, then exports nothing
# and prints the fix message on stdout (SessionStart context), exit 0.
MS="$TMPROOT/envmissing"; : > "$MS"
mv "$SHIM" "$SHIM.off"
out="$(cd "$TMPROOT" && printf '{"cwd":"%s"}' "$PROJ" | SQUAD_ENV_SHIM_WAIT=1 SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$MS" bash "$H" 2>/dev/null; echo "rc=$?")"
case "$out" in *"install or enable the lore plugin"*"rc=0") ok "shim missing: fix message on stdout, exit 0" ;; *) bad "shim missing: '$out'" ;; esac
[ ! -s "$MS" ] && ok "shim missing: nothing exported" || bad "shim missing: exported something"
# The retry picks up a shim that appears within the wait window.
( sleep 0.5; mv "$SHIM.off" "$SHIM" ) &
RW=$!
out="$(cd "$TMPROOT" && printf '{"cwd":"%s"}' "$PROJ" | SQUAD_ENV_SHIM_WAIT=4 SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$MS" bash "$H" 2>/dev/null; echo "rc=$?")"
wait "$RW"
[ "$(val "$MS" SQUAD_DISPLAY_NAME)" = proj ] && ok "shim appears during the wait: exported" || bad "shim appears late: '$out'"

# Documented client snippet: no shim and no LORE_BIN is a silent no-op.
snip='"${LORE_BIN:-$HOME/.local/share/lore/bin/lore}" "$@"'
out="$(env -i HOME="$TMPROOT/nohome" PATH="$PATH" bash -c '
  L="${LORE_BIN:-$HOME/.local/share/lore/bin/lore}"; [ -x "$L" ] || exit 0; "$L" event x' 2>&1; echo "rc=$?")"
[ "$out" = "rc=0" ] && [ ! -e "$TMPROOT/nohome/.local" ] && ok "client snippet: no shim exits 0, writes nothing" || bad "client snippet: '$out'"

# Linked worktree resolves to the main project.
W="$TMPROOT/env2"; : > "$W"
run "$TMPROOT/wt" "$W" >/dev/null
[ "$(val "$W" SQUAD_DISPLAY_NAME)" = proj ] && [ "$(val "$W" SQUAD_DIR)" = "$VAULT/projects/proj/.squad" ] \
  && ok "linked worktree: resolves to the main project" || bad "linked worktree: name '$(val "$W" SQUAD_DISPLAY_NAME)' dir '$(val "$W" SQUAD_DIR)'"
[ "$(val "$W" SQUAD_PROJECT_ROOT)" != "$TMPROOT/wt" ] && ok "linked worktree: root is not the worktree path" || bad "linked worktree: root is the worktree"

# Quoting: single quote in a path, and no command execution.
QP="$TMPROOT/it's \$(touch $TMPROOT/pwned) proj"
mkdir -p "$QP"; G init -q "$QP"
Q="$TMPROOT/env3"; : > "$Q"
run "$QP" "$Q" >/dev/null
[ "$(val "$Q" SQUAD_PROJECT_ROOT)" = "$(cd "$QP" && pwd -P)" ] || [ "$(val "$Q" SQUAD_PROJECT_ROOT)" = "$QP" ] \
  && ok "quoting: quote and \$() in a path round-trip" || bad "quoting: '$(val "$Q" SQUAD_PROJECT_ROOT)'"
[ ! -e "$TMPROOT/pwned" ] && ok "quoting: nothing executed" || bad "quoting: command substitution ran"
grep -Evq '^export (SQUAD_(VAULT_PATH|PROJECT_ROOT|DISPLAY_NAME|DIR|TRACKER_MODE|STATE_DIR)|LORE_(STATE_DIR|BIN))=' "$Q" \
  && bad "quoting: unexpected key in env file" || ok "quoting: only well-formed SQUAD_ keys written"

# Missing CLAUDE_ENV_FILE: no-op, exit 0, nothing written.
out="$(cd "$TMPROOT" && printf '{"cwd":"%s"}' "$PROJ" | env -u CLAUDE_ENV_FILE SECOND_BRAIN_PATH="$VAULT" bash "$H" 2>&1; echo "rc=$?")"
[ "$out" = "rc=0" ] && ok "no CLAUDE_ENV_FILE: silent no-op, exit 0" || bad "no CLAUDE_ENV_FILE: '$out'"

# Not in a git repo: nothing resolved, exit 0, file untouched.
N="$TMPROOT/env4"; : > "$N"; mkdir -p "$TMPROOT/plain"
rc="$(run "$TMPROOT/plain" "$N")"
[ "$rc" = 0 ] && ok "non-repo: exit 0" || bad "non-repo: exit $rc"

# Orientation block (#740): every line is prefixed `agent-squad:`.
cp "$REPO_ROOT/claude/hooks/squad-incidents.sh" "$REPO_ROOT/claude/hooks/squad-session.sh" "$TMPROOT/hooks/"
export SQUAD_SESSION_DIR="$TMPROOT/sess"
STATE="$VAULT/projects/proj/.squad"
G -C "$PROJ" branch 479-renamed >/dev/null 2>&1
G -C "$PROJ" branch alive-branch >/dev/null 2>&1
cat > "$STATE/ralph-run.md" <<'EOR'
Batch: [#479, #480, #482, #484]
Status: complete

| Issue | Branch | Base | Reviewed | State |
|-------|--------|------|----------|-------|
| #479 | 479-old-name | main | - | resolved |
| #480 | alive-branch | main | - | resolved |
| #482 | 482-gone | main | - | running |
| #484 | 484-gone | main | - | skipped |
EOR
B="$TMPROOT/env5"; : > "$B"
out="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"startup"}' "$PROJ" | SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B" bash "$H")"
printf '%s\n' "$out" | grep -q '^agent-squad: ralph-run.md row #479 names branch 479-old-name.*likely renamed to 479-renamed' && ok "stale row: prefixed line names row and new branch" || bad "stale row #479: $out"
printf '%s\n' "$out" | grep -q '^agent-squad: ralph-run.md row #482 .*no likely new branch found' && ok "stale row: in-flight row without candidate" || bad "stale row #482: $out"
printf '%s\n' "$out" | grep -q '#480\|#484' && bad "stale row: live or skipped row reported" || ok "stale row: live and skipped rows silent"
[ -z "$(printf '%s\n' "$out" | grep -v '^agent-squad: ')" ] && ok "block: every line is prefixed" || bad "block: unprefixed line: $out"
out="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"resume"}' "$PROJ" | SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B" bash "$H")"
[ -z "$out" ] && ok "block: silent on resume" || bad "block: printed on resume: $out"
rm -f "$STATE/ralph-run.md"

# Recurring incidents summary.
INCF="$TMPROOT/inc.tsv"; : > "$INCF"
for sid in s1 s2; do SQUAD_INCIDENTS= SQUAD_INCIDENTS_FILE="$INCF" bash "$TMPROOT/hooks/squad-incidents.sh" record --session "$sid" --project proj --source script --kind failure --component cody --exit 1 --reason "boom" >/dev/null 2>&1; done
out="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"startup"}' "$PROJ" | SQUAD_INCIDENTS_FILE="$INCF" SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B" bash "$H")"
printf '%s\n' "$out" | grep -q "^agent-squad: 1 recurring incidents: run $TMPROOT/hooks/squad-incidents.sh summary" && ok "incidents: prefixed summary line" || bad "incidents: $out"
out="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"startup"}' "$PROJ" | SQUAD_INCIDENTS_FILE="$TMPROOT/absent.tsv" SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B" bash "$H")"
[ -z "$out" ] && ok "incidents: missing store, silent" || bad "incidents: missing store printed: $out"

# Linked worktree: session name, port, browser profile; not in the main checkout.
B2="$TMPROOT/env6"; : > "$B2"
out="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"startup"}' "$TMPROOT/wt" | SQUAD_INCIDENTS_FILE="$TMPROOT/absent.tsv" SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B2" bash "$H")"
P1="$(printf '%s\n' "$out" | sed -n 's/^agent-squad: Port: \([0-9]*\).*/\1/p')"
[ -n "$P1" ] && ok "worktree: Port line" || bad "worktree: Port line: $out"
printf '%s\n' "$out" | grep -q '^agent-squad: Session: ' && ok "worktree: session named" || bad "worktree: session: $out"
printf '%s\n' "$out" | grep -q '^agent-squad: Browser profile dir: .*playwright-profile' && ok "worktree: browser profile dir" || bad "worktree: profile"
printf '%s\n' "$out" | grep -q 'browser-lock acquire' && printf '%s\n' "$out" | grep -q '^agent-squad: Remote test data:' && ok "worktree: browser and test-data rules" || bad "worktree: rules"
grep -qx "export SQUAD_PORT=$P1" "$B2" && ok "worktree: SQUAD_PORT exported" || bad "worktree: env file: $(cat "$B2")"
out2="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"compact"}' "$TMPROOT/wt" | SQUAD_INCIDENTS_FILE="$TMPROOT/absent.tsv" SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B2" bash "$H")"
[ "$(printf '%s\n' "$out2" | sed -n 's/^agent-squad: Port: \([0-9]*\).*/\1/p')" = "$P1" ] && ok "worktree: port stable on compact" || bad "worktree: port changed: $out2"
[ "$(grep -c '^export SQUAD_PORT=' "$B2")" = 1 ] && ok "worktree: SQUAD_PORT written once" || bad "worktree: SQUAD_PORT duplicated"
out="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"startup"}' "$PROJ" | SQUAD_INCIDENTS_FILE="$TMPROOT/absent.tsv" SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B" bash "$H")"
printf '%s\n' "$out" | grep -q 'Port:' && bad "main checkout: port line" || ok "main checkout: no session block"

# Architecture drift (#404, moved from Lore's vault check in #740).
AD="$TMPROOT/core/hooks/squad-arch-drift.sh"; export SQUAD_DRIFT_NOW="2026-10-26 12:00"
R10="$TMPROOT/repo10"; mkdir -p "$R10"; G init -q "$R10"
ARCH10="$TMPROOT/arch10.md"; CFG10="$TMPROOT/cfg10.json"; printf '# arch\n' > "$ARCH10"; touch -t 202607010000 "$ARCH10"
gc10() { printf '{"n":%s}\n' "$2" > "$R10/package.json"; G -C "$R10" add package.json; GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" G -C "$R10" commit -q -m "c$2"; }
for i in 1 2 3; do gc10 "2026-08-0${i}T12:00:00" "$i"; done
[ -z "$(bash "$AD" "$ARCH10" "$R10" "$CFG10")" ] && ok "drift: 3 commits stay under the default of 30" || bad "drift: default"
printf '{"chisel":{"mode":"detached","architecture_drift":{"days":60,"commits":2}}}\n' > "$CFG10"
[ "$(bash "$AD" "$ARCH10" "$R10" "$CFG10")" = "117,3" ] && ok "drift: reported past the configured limits" || bad "drift: limits"
printf '{"chisel":{"architecture_drift":{"days":200,"commits":2}}}\n' > "$CFG10"
[ -z "$(bash "$AD" "$ARCH10" "$R10" "$CFG10")" ] && ok "drift: age under the configured days" || bad "drift: days"
printf '{"chisel":{"architecture_drift":{"days":60,"commits":2}}}\n' > "$CFG10"; touch -t 202610250000 "$ARCH10"
[ -z "$(bash "$AD" "$ARCH10" "$R10" "$CFG10")" ] && ok "drift: gone after a fresh /seed" || bad "drift: fresh"
# SessionStart prints it, prefixed.
mkdir -p "$VAULT/projects/proj/.squad"; cp "$CFG10" "$VAULT/projects/proj/.squad/chisel-config.json"
printf '{"chisel":{"mode":"connected","architecture_drift":{"days":60,"commits":2}}}\n' > "$VAULT/projects/proj/.squad/chisel-config.json"
printf '# arch\n' > "$VAULT/projects/proj/.squad/architecture.md"; touch -t 202607010000 "$VAULT/projects/proj/.squad/architecture.md"
cp "$R10/package.json" "$PROJ/package.json"; G -C "$PROJ" add package.json
for i in 1 2 3; do printf '%s\n' "$i" > "$PROJ/package.json"; G -C "$PROJ" add package.json; GIT_AUTHOR_DATE="2026-08-0${i}T12:00:00" GIT_COMMITTER_DATE="2026-08-0${i}T12:00:00" G -C "$PROJ" commit -q -m "p$i"; done
out="$(cd "$TMPROOT" && printf '{"cwd":"%s","source":"startup"}' "$PROJ" | SQUAD_INCIDENTS_FILE="$TMPROOT/absent.tsv" SECOND_BRAIN_PATH="$VAULT" CLAUDE_ENV_FILE="$B" bash "$H")"
printf '%s\n' "$out" | grep -q '^agent-squad: architecture.md is 117 days old with 3 structural commits since' && ok "drift: SessionStart line" || bad "drift: hook: $out"
unset SQUAD_DRIFT_NOW

# First-party registration for Lore's event fence (#740).
grep -qw agent-squad "$XDG_DATA_HOME/lore/first-party.d/agent-squad" 2>/dev/null && ok "registers first-party sources with Lore" || bad "first-party registration missing"
grep -qx 'squad-incidents.tsv' "$XDG_DATA_HOME/lore/root-files.d/agent-squad" 2>/dev/null && ok "registers root files with Lore" || bad "root-files registration missing"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
