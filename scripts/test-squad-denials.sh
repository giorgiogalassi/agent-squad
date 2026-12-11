#!/usr/bin/env bash
# Tests claude/hooks/squad-denials.sh, the SessionEnd transcript-denial pass.
# Plain bash 3.2; needs jq.
# SQUAD_INCIDENTS_FILE is a temp file; no model call; the vault is a fixture.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MK="$REPO_ROOT/scripts/fixtures/make-fixture.sh"
FX="$REPO_ROOT/scripts/fixtures/transcripts"
command -v jq >/dev/null 2>&1 || { echo "jq required"; exit 1; }
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-squad-denials
FIXROOTS=""
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

mkdir -p "$TMPROOT/hooks" "$TMPROOT/nojq" "$TMPROOT/fakebin" "$TMPROOT/core/hooks"
cp "$REPO_ROOT/claude/hooks/squad-incidents.sh" "$REPO_ROOT/claude/hooks/squad-denials.sh" "$TMPROOT/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/squad-common.sh "$REPO_ROOT"/claude/core/hooks/squad-lore "$TMPROOT/core/hooks/"
mkdir -p "$TMPROOT/lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
SUT="$TMPROOT/hooks/squad-denials.sh"
# squad-lore needs the Lore shim (#740 moved project resolution there); install one under a
# temp XDG_DATA_HOME instead of relying on the host having Lore installed (CI does not).
export XDG_DATA_HOME="$TMPROOT/xdg"; mkdir -p "$XDG_DATA_HOME/lore/bin"
printf '#!/bin/sh\nLORE_PLUGIN_DIR=%s\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$TMPROOT/lore" > "$XDG_DATA_HOME/lore/bin/lore"
chmod 755 "$XDG_DATA_HOME/lore/bin/lore"
# Fake claude: any model call would be a test bug.
printf '#!/bin/sh\necho "fake claude called" >> "%s/claude-called"\nexit 1\n' "$TMPROOT" > "$TMPROOT/fakebin/claude"
chmod +x "$TMPROOT/fakebin/claude"
for t in bash git cat sed awk grep dirname basename tr wc head tail sort date stat ls mkdir cut find rm mktemp uniq env; do
  p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -sf "$p" "$TMPROOT/nojq/$t"
done

out="$("$MK" connected)"
F_ROOT="$(printf '%s\n' "$out" | sed -n 's/^FIXTURE_ROOT=//p')"
F_PROJECT="$(printf '%s\n' "$out" | sed -n 's/^PROJECT=//p')"
F_VAULT="$(printf '%s\n' "$out" | sed -n 's/^VAULT=//p')"
FIXROOTS="$F_ROOT"
mkdir -p "$F_VAULT/projects/fixture"
printf -- '---\ntitle: s\n---\n# Status\nLast updated: 2099-01-01 00:00 by x\n\n## Last checkpoint\n\n## Context refs\n' > "$F_VAULT/projects/fixture/status.md"
export SECOND_BRAIN_PATH="$F_VAULT"
export PATH="$TMPROOT/fakebin:$PATH"

N=0
newstore() { N=$((N+1)); export SQUAD_INCIDENTS_FILE="$TMPROOT/store$N.tsv"; : > "$SQUAD_INCIDENTS_FILE"; }
rows() { wc -l < "$SQUAD_INCIDENTS_FILE" | tr -d ' '; }
col() { awk -F'\t' -v c="$1" '{print $c}' "$SQUAD_INCIDENTS_FILE" | tr '\n' ' ' | sed 's/ $//'; }
pass() { bash "$SUT" scan "$1" "$2" fixture >/dev/null 2>&1 </dev/null; }
# session dir layout: $TMPROOT/s<N>/<sid>.jsonl
mksession() { # mksession <name> <main-fixture>
  mkdir -p "$TMPROOT/$1"; cp "$FX/$2" "$TMPROOT/$1/$1.jsonl"
}

# 1. one denial -> one row (rejection and failing test in the same file are skipped)
newstore; mksession sa main-squad.jsonl
pass "$TMPROOT/sa/sa.jsonl" sa
check "one row for the squad denial" 1 "$(rows)"
check "kind=denial" denial "$(col 5)"
check "dedupe_id = tool_use_id" toolu_DENY1 "$(col 8)"
check "source=transcript" transcript "$(col 4)"

# 2. idempotent
pass "$TMPROOT/sa/sa.jsonl" sa
check "second run adds nothing" 1 "$(rows)"

# 3. subagent attribution via meta.json
newstore; mksession sb main-outside.jsonl
mkdir -p "$TMPROOT/sb/sb/subagents"
cp "$FX/subagent-cody.jsonl" "$TMPROOT/sb/sb/subagents/agent-abc.jsonl"
cp "$FX/subagent-cody.meta.json" "$TMPROOT/sb/sb/subagents/agent-abc.meta.json"
pass "$TMPROOT/sb/sb.jsonl" sb
check "subagent denial recorded (main outside squad paths skipped)" 1 "$(rows)"
check "component=cody" cody "$(col 6)"
check "subagent dedupe id" toolu_SUBDENY "$(col 8)"

# 3b. denial WITHOUT a Reason bracket on a squad path (main transcript) is recorded
newstore; mksession sg main-noreason.jsonl
pass "$TMPROOT/sg/sg.jsonl" sg
check "no-Reason denial recorded" 1 "$(rows)"
check "no-Reason dedupe id" toolu_NOREASON "$(col 8)"
check "no-Reason row has sane reason" "Edit denied (no reason given)" "$(col 9)"

# 4. rejection + failing test only -> nothing
newstore; mkdir -p "$TMPROOT/sc"
grep -v 'DENY1' "$FX/main-squad.jsonl" > "$TMPROOT/sc/sc.jsonl"
pass "$TMPROOT/sc/sc.jsonl" sc
check "no rows for rejection / failing test" 0 "$(rows)"

# 5. main denial outside squad paths -> nothing
newstore; mksession sd main-outside.jsonl
pass "$TMPROOT/sd/sd.jsonl" sd
check "no row outside squad paths" 0 "$(rows)"

# 6. no jq: hook exits 0, store unchanged
newstore; mksession se main-squad.jsonl
RC=0
printf '{"cwd":"%s","transcript_path":"%s","session_id":"se"}' "$F_PROJECT" "$TMPROOT/se/se.jsonl" \
  | env PATH="$TMPROOT/nojq" bash "$SUT" >/dev/null 2>&1 || RC=$?
check "no jq: hook exits 0" 0 "$RC"
check "no jq: store unchanged" 0 "$(rows)"

# 7. SessionEnd hook input: the pass records the denial; vault not committed; no model call
newstore; mksession sf main-squad.jsonl
VAULT_COMMITS_BEFORE="$(git -C "$F_VAULT" rev-list --count HEAD 2>/dev/null || echo 0)"
printf '{"cwd":"%s","transcript_path":"%s","session_id":"sf"}' "$F_PROJECT" "$TMPROOT/sf/sf.jsonl" | bash "$SUT" >/dev/null 2>&1
check "hook input: row recorded" 1 "$(rows)"
check "hook input: project resolved" fixture "$(col 3)"
[ -f "$TMPROOT/claude-called" ] && bad "no model call" || ok "no model call"
check "vault not committed by the pass" "$VAULT_COMMITS_BEFORE" "$(git -C "$F_VAULT" rev-list --count HEAD 2>/dev/null || echo 0)"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
