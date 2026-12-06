#!/usr/bin/env bash
# Tests that claude/core/ plus claude/modules/readiness/ work with no claude/hooks/ beside
# them (#564, ADR-0006): incident recording degrades to a no-op with one stderr line, a path
# that needs `lore` exits 10 REASON=lore-missing, create-ticket runs. Since #590 path
# resolution lives in claude/lore/, so the STE suite copy (5) carries lore/ too. Temp dirs only. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-core-standalone TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/novault"
# Lore is a separate plugin: a working shim over a copy of its tree (hooks/lore + lore/hooks/).
. "$REPO_ROOT/scripts/lib/lore-shim.sh"
mkdir -p "$TMP/lorep"; cp -R "$REPO_ROOT/claude/hooks" "$TMP/lorep/hooks"; cp -R "$REPO_ROOT/claude/lore" "$TMP/lorep/lore"; cp -R "$REPO_ROOT/claude/core" "$TMP/lorep/core"
test_lore_shim "$TMP/lorep" "$TMP/xdg"

# The tree: core + readiness only. No hooks/ sibling.
T="$TMP/plugin/claude"; mkdir -p "$T/modules"
cp -R "$REPO_ROOT/claude/core" "$T/core"
cp -R "$REPO_ROOT/claude/modules/readiness" "$T/modules/readiness"
[ ! -e "$T/hooks" ]; check "tree has no hooks/" 0 $?
H="$T/core/hooks"

# 1. squad_fail_incident without squad-incidents.sh: exit 20, one skip line, no "No such file"
OUT="$(cd "$TMP" && bash -c '. "$1/squad-common.sh"; squad_fail_incident demo 20 x' _ "$H" 2>"$TMP/err")"; RC=$?
ERR="$(cat "$TMP/err")"
check "fail: exit 20" 20 "$RC"
check "fail: stdout empty" "" "$OUT"
case "$ERR" in *"No such file"*) bad "fail: no 'No such file' error" ;; *) ok "fail: no 'No such file' error" ;; esac
check "fail: reason line kept" 1 "$(printf '%s\n' "$ERR" | grep -c '^x$')"
check "fail: exactly one incident skip line" 1 "$(printf '%s\n' "$ERR" | grep -c 'incident')"
# set -e callers survive the missing sibling dir
( set -e; . "$H/squad-common.sh"; squad_incident demo 20 y ) 2>/dev/null; check "set -e: sourcing and squad_incident survive" 0 $?
# SQUAD_INCIDENTS=off stays silent
ERR="$(cd "$TMP" && SQUAD_INCIDENTS=off bash -c '. "$1/squad-common.sh"; squad_incident demo 20 z' _ "$H" 2>&1)"
check "off: silent" "" "$ERR"

# 2. a verb that goes through lore: exit 10 REASON=lore-missing
cat > "$H/path-resolve.sh" <<'EOP'
#!/usr/bin/env bash
[ "${1:-}" = "--state-name" ] && { echo .squad; exit 0; }
echo "VAULT_PATH=$SECOND_BRAIN_PATH"; echo "PROJECT_ROOT=$PWD"
echo "DISPLAY_NAME=proj"; echo "SQUAD_DIR=$SECOND_BRAIN_PATH/projects/proj/.squad"
echo "TRACKER_MODE=connected"; echo "STATE_DIR=$SECOND_BRAIN_PATH/projects/proj/.squad"
EOP
V="$TMP/vault"; git init -q -b main "$V"; mkdir -p "$V/projects/proj/.squad"
printf 'x\n' > "$V/projects/proj/.squad/progress.txt"
git -C "$V" add -A; git -C "$V" -c user.name=T -c user.email=t@t commit -qm init
OUT="$(cd "$TMP" && SQUAD_INCIDENTS=off SECOND_BRAIN_PATH="$V" bash "$H/squad-progress.sh" log --source forge --line 'start' 2>"$TMP/err")"; RC=$?
ERR="$(cat "$TMP/err")"
check "lore: exit 10" 10 "$RC"
check "lore: REASON" lore-missing "$(kv REASON "$OUT")"
case "$ERR" in *"No such file"*) bad "lore: no 'No such file' error" ;; *) ok "lore: no 'No such file' error" ;; esac

# 3. create-ticket runs from the copy (apply off: refused, not crashed). The config is
# passed with --config; repo mode is gone (#590), so no .squad/config.json is read.
P="$TMP/proj"; mkdir -p "$P/.squad" "$P/drafts/b1"; git -C "$P" init -q -b main
printf '{"apply":false}\n' > "$P/.squad/config.json"
jq -n '{key:"D1",title:"t",description:"d",comments:[],source:{tracker:"github",url:""},
  meta:{draft_key:"D1",blocked_by:[],labels:[],review_label:"needs-review"}}' > "$P/drafts/b1/D1.json"
V3="$TMP/vault3"; mkdir -p "$V3/projects/proj/.squad"; git init -q -b main "$V3"
jq -n --arg k "$(cd "$P" && pwd -P)" '{projects:{($k):"proj"}}' > "$V3/lore-config.json"
OUT="$(cd "$P" && SECOND_BRAIN_PATH="$V3" SQUAD_INCIDENTS=off bash "$H/create-ticket" --draft "$P/drafts/b1/D1.json" --batch-dir "$P/drafts/b1" --config "$P/.squad/config.json" --blocked-label stuck 2>"$TMP/err")"; RC=$?
check "create-ticket: exit 10" 10 "$RC"; check "create-ticket: REASON" apply-off "$(kv REASON "$OUT")"

# 4. the validator finds Chisel's SKILL.md at the module path, with no skills/ dir at the root
PR="$TMP/pr"; mkdir -p "$PR/claude/skills/chisel" "$PR/claude/modules/readiness/skills/chisel" # lint:moved-path-ok (stale copy seeded on purpose)
: > "$PR/claude/skills/chisel/SKILL.md"; : > "$PR/claude/modules/readiness/skills/chisel/SKILL.md" # lint:moved-path-ok
PYOUT="$(cd "$TMP" && python3 -I - "$T/modules/readiness/hooks" "$PR" <<'EOP' 2>&1
import importlib.util, sys
spec = importlib.util.spec_from_file_location("v", sys.argv[1] + "/chisel-config-validate.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.find_skill_md(sys.argv[2]).as_posix())
EOP
)"
case "$PYOUT" in "$PR"/claude/modules/readiness/skills/chisel/SKILL.md) ok "validator: module path" ;; *) bad "validator: module path ([$PYOUT])" ;; esac

# 5. the STE lint suite itself, run against a fresh copy (no hooks/, no stubs from above).
# Path resolution lives in lore/ since #590, so the copy carries lore/ beside core.
F="$TMP/fresh/claude"; mkdir -p "$F/modules"
cp -R "$REPO_ROOT/claude/core" "$F/core"; cp -R "$REPO_ROOT/claude/modules/readiness" "$F/modules/readiness"
cp -R "$REPO_ROOT/claude/lore" "$F/lore"
OUT="$(cd "$TMP" && STE_TEST_TREE="$TMP/fresh" bash "$REPO_ROOT/scripts/test-ste-sh.sh" 2>&1)"; RC=$?
check "STE lint suite passes in the copy" 0 "$RC"
[ "$RC" -eq 0 ] || printf '%s\n' "$OUT" | grep '^FAIL' | head
printf '%s\n' "$OUT" | grep -q "^passed=[1-9]"; check "STE lint suite ran checks" 0 $?

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
