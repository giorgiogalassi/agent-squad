#!/usr/bin/env bash
# Tests the once-per-firing guard of the Lore hooks (#598): lore_guard in lore-common.sh, wired into
# lore-env.sh, lore-orient.sh, lore-nudge.sh and lore-checkpoint.sh. Also runs lore ALONE (a copy of
# lore/ with no agent-squad beside it) through a client event and SessionEnd. `claude` is a fake.
# Plain bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-guard TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
command -v jq >/dev/null 2>&1 || { echo "skip - jq missing"; exit 0; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|SECOND_BRAIN)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
git config --file "$GIT_CONFIG_GLOBAL" user.name t
git config --file "$GIT_CONFIG_GLOBAL" user.email t@t
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
export LORE_GUARD_DIR="$TMP/guard"   # private guard root

# lore ALONE: only lore/ is copied, nothing of agent-squad sits beside it.
PLUG="$TMP/only/lore"; mkdir -p "$PLUG"; cp -R "$REPO_ROOT/lore/hooks" "$PLUG/hooks"
H="$PLUG/hooks"
[ ! -e "$TMP/only/claude" ] && ok "agent-squad absent" || bad "agent-squad absent"

V="$TMP/vault"; mkdir -p "$V/projects"; git -C "$V" init -q
printf '{"projects":{},"state_dir":".lore","lore":{"nudge":true}}\n' > "$V/lore-config.json"
printf 'lore-config.local.json*\n' > "$V/.gitignore"
git -C "$V" add -A; git -C "$V" commit -qm init
P="$TMP/work/guardproj"; mkdir -p "$P"; git -C "$P" init -q
export SECOND_BRAIN_PATH="$V"
( cd "$P" && bash "$H/lore" map >/dev/null 2>&1 )
check "project mapped" guardproj "$(jq -r '.projects | to_entries[0].value // empty' "$V/lore-config.json")"

TR="$TMP/t.jsonl"
turn() { printf '{"type":"user","message":{"role":"user","content":"u%s"}}\n{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"a%s"}]}}\n' "$1" "$1" >> "$TR"; }
turn 1

# --- SessionStart orient: two copies at once, one answer ---
PAY="$(jq -n --arg c "$P" --arg t "$TR" '{session_id:"s1",cwd:$c,transcript_path:$t,source:"startup",hook_event_name:"SessionStart"}')"
O1="$TMP/o1"; O2="$TMP/o2"
printf '%s' "$PAY" | bash "$H/lore-orient.sh" > "$O1" 2>/dev/null &
printf '%s' "$PAY" | bash "$H/lore-orient.sh" > "$O2" 2>/dev/null &
wait
n=0; [ -s "$O1" ] && n=$((n+1)); [ -s "$O2" ] && n=$((n+1))
check "orient: exactly one of two concurrent copies prints" 1 "$n"
# regression: clear then compact (different payloads) each orient
for src in clear compact; do
  p="$(jq -n --arg c "$P" --arg s "$src" '{session_id:"s1",cwd:$c,source:$s}')"
  o="$(printf '%s' "$p" | bash "$H/lore-orient.sh" 2>/dev/null)"
  [ -n "$o" ] && ok "orient: source $src orients" || bad "orient: source $src silent"
done
# a replay of the very same payload is the loser
o="$(printf '%s' "$p" | bash "$H/lore-orient.sh" 2>/dev/null)"; rc=$?
check "orient: replayed payload silent" "" "$o"; check "orient: loser exits 0" 0 "$rc"

# --- lore-env: second copy with the same stdin does nothing ---
ENVF="$TMP/envfile"; : > "$ENVF"
printf '%s' "$PAY" | CLAUDE_ENV_FILE="$ENVF" bash "$H/lore-env.sh" >/dev/null 2>&1
has "env: first copy exports LORE_BIN" "LORE_BIN=" "$(cat "$ENVF")"
: > "$ENVF"
printf '%s' "$PAY" | CLAUDE_ENV_FILE="$ENVF" bash "$H/lore-env.sh" >/dev/null 2>&1; check "env: loser exits 0" 0 "$?"
check "env: loser leaves the env file alone" "" "$(cat "$ENVF")"
# env and orient share a payload but not a guard
rm -rf "$LORE_GUARD_DIR"
printf '%s' "$PAY" | CLAUDE_ENV_FILE="$ENVF" bash "$H/lore-env.sh" >/dev/null 2>&1
o="$(printf '%s' "$PAY" | bash "$H/lore-orient.sh" 2>/dev/null)"
[ -n "$o" ] && ok "env does not shadow orient" || bad "env shadowed orient"

# --- Stop nudge: concurrent copies, then three growing transcripts ---
mkdir -p "$TMP/fakebin"
CALLS="$TMP/claude-calls"; : > "$CALLS"
printf '#!/bin/sh\necho called >> "%s"\ncat > /dev/null\necho "YES: Gate nudge"\n' "$CALLS" > "$TMP/fakebin/claude"
chmod +x "$TMP/fakebin/claude"
export PATH="$TMP/fakebin:$PATH"
stop() { jq -n --arg c "$P" --arg t "$TR" '{session_id:"s1",cwd:$c,transcript_path:$t,stop_hook_active:false}'; }
S="$(stop)"
printf '%s' "$S" | bash "$H/lore-nudge.sh" > "$O1" 2>/dev/null &
printf '%s' "$S" | bash "$H/lore-nudge.sh" > "$O2" 2>/dev/null &
wait
n=0; [ -s "$O1" ] && n=$((n+1)); [ -s "$O2" ] && n=$((n+1))
check "nudge: exactly one of two concurrent copies prints" 1 "$n"
check "nudge: one judge call" 1 "$(wc -l < "$CALLS" | tr -d ' ')"
: > "$CALLS"
for i in 2 3 4; do
  turn "$i"
  r="$(stop | bash "$H/lore-nudge.sh" 2>/dev/null)"
  [ -n "$r" ] && ok "nudge: turn $i nudges" || bad "nudge: turn $i silent"
done
check "nudge: three consecutive turns run three times" 3 "$(wc -l < "$CALLS" | tr -d ' ')"

# --- SessionEnd checkpoint: two copies, one runs ---
E="$(jq -n --arg c "$P" '{session_id:"s9",cwd:$c,hook_event_name:"SessionEnd",reason:"other"}')"
printf '%s' "$E" | bash "$H/lore-checkpoint.sh" > "$O1" 2>/dev/null &
printf '%s' "$E" | bash "$H/lore-checkpoint.sh" > "$O2" 2>/dev/null &
wait
n=0; [ -s "$O1" ] && n=$((n+1)); [ -s "$O2" ] && n=$((n+1))
check "checkpoint: at most one concurrent copy prints" 1 "$([ "$n" -le 1 ] && echo 1 || echo "$n")"
r="$(printf '%s' "$E" | bash "$H/lore-checkpoint.sh" 2>/dev/null)"; rc=$?
check "checkpoint: replay silent" "" "$r"; check "checkpoint: loser exits 0" 0 "$rc"
# the CLI verb is not guarded: --note twice is not stopped
( cd "$P" && bash "$H/lore-checkpoint.sh" --note "n1" >/dev/null 2>&1; echo $? ) > "$TMP/n1"
( cd "$P" && bash "$H/lore-checkpoint.sh" --note "n1" >/dev/null 2>&1; echo $? ) > "$TMP/n2"
check "checkpoint --note unguarded" "0 0" "$(cat "$TMP/n1" "$TMP/n2" | tr '\n' ' ' | sed 's/ $//')"

# --- stale guard dirs go on the next guard call ---
mkdir -p "$LORE_GUARD_DIR/old-1-1-0" "$LORE_GUARD_DIR/fresh-1-1-0"
touch -t 202001010000 "$LORE_GUARD_DIR/old-1-1-0"
printf '%s' '{"cwd":"/x","n":1}' | bash -c ". '$H/lore-common.sh'; lore_guard t \"\$(cat)\""
[ ! -d "$LORE_GUARD_DIR/old-1-1-0" ] && ok "guard dir older than 24h removed" || bad "old guard dir kept"
[ -d "$LORE_GUARD_DIR/fresh-1-1-0" ] && ok "fresh guard dir kept" || bad "fresh guard dir removed"
# a legacy guard dir (pre-#769 mkdir guard) older than 24h goes too; marker files likewise
mkdir -p "$LORE_GUARD_DIR/legacy-1-1-0"; : > "$LORE_GUARD_DIR/oldf-1-1-0"
touch -t 202001010000 "$LORE_GUARD_DIR/legacy-1-1-0" "$LORE_GUARD_DIR/oldf-1-1-0"
printf '%s' '{"cwd":"/x","n":2}' | bash -c ". '$H/lore-common.sh'; lore_guard t \"\$(cat)\""
[ ! -e "$LORE_GUARD_DIR/legacy-1-1-0" ] && [ ! -e "$LORE_GUARD_DIR/oldf-1-1-0" ] && ok "stale legacy dir and marker file removed" || bad "stale legacy dir or marker file kept"
# the claim does not trust mkdir (#769): a mkdir that always succeeds, as uutils mkdir did for two
# racing copies on Ubuntu 26.04, must not let a replay through
mkdir -p "$TMP/okmkdir"; printf '#!/bin/sh\nexit 0\n' > "$TMP/okmkdir/mkdir"; chmod +x "$TMP/okmkdir/mkdir"
r="$(PATH="$TMP/okmkdir:$PATH" bash -c ". '$H/lore-common.sh'; P='{\"cwd\":\"/x\",\"session_id\":\"m769\"}'; lore_guard t \"\$P\"; a=\$?; lore_guard t \"\$P\"; echo \"\$a \$?\"")"
check "claim independent of mkdir: winner 0, replay 1" "0 1" "$r"
# empty payload never guards
. "$H/lore-common.sh"
lore_guard t "" && lore_guard t "" && ok "empty payload not guarded" || bad "empty payload guarded"
# identity-less payload (no transcript_path, no session_id) is never guarded (#598)
lore_guard t '{"cwd":"/x"}' && lore_guard t '{"cwd":"/x"}' && ok "identity-less payload runs both times" || bad "identity-less payload guarded"
# with a session_id the same payload is still deduped
lore_guard t '{"cwd":"/x","session_id":"sid"}'; lore_guard t '{"cwd":"/x","session_id":"sid"}' && bad "session_id payload not deduped" || ok "session_id payload still deduped"

# --- lore alone: a client event reaches status.md through SessionEnd, no manual fold ---
( cd "$P" && LORE_BIN="$H/lore" bash "$REPO_ROOT/examples/lore-client/scripts/lore-event.sh" note guard-k "client event from lore alone" ) >/dev/null 2>&1
printf '#!/bin/sh\ncat > /dev/null\nprintf -- "---\\ntitle: s\\n---\\n# Status\\n\\n## Goal\\nrebuilt\\n\\n## Done\\n\\n## Next\\n\\n## Blocked\\n\\n## Last checkpoint\\n\\n## Context refs\\n"\n' > "$TMP/fakebin/claude"
E2="$(jq -n --arg c "$P" '{session_id:"s10",cwd:$c,hook_event_name:"SessionEnd"}')"
printf '%s' "$E2" | bash "$H/lore-checkpoint.sh" >/dev/null 2>&1
ST="$V/projects/guardproj/status.md"
has "lore alone: client event in status.md after SessionEnd" "client event from lore alone" "$(cat "$ST" 2>/dev/null)"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
