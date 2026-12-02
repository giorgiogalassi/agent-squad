#!/usr/bin/env bash
# Tests for claude/core/hooks/read-ticket and trackers/github/read-ticket.sh (#536).
# Uses scripts/gh-shim/gh with scripts/fixtures/read-ticket/; never real GitHub.
# Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-read-ticket TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/novault"
H="$REPO_ROOT/claude/core/hooks"
RT="$H/read-ticket"; VAL="$H/squad-validate.py"
export PATH="$REPO_ROOT/scripts/gh-shim:$PATH"
export GH_SHIM_FIXTURES="$REPO_ROOT/scripts/fixtures/read-ticket"
export GH_SHIM_LOG="$TMP/gh.log"; : > "$GH_SHIM_LOG"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

P="$TMP/proj"; mkdir -p "$P/.squad"; git -C "$P" init -q -b main
P="$(cd "$P" && pwd -P)"
printf '{"memory":"repo","github":{"repo":"acme/widgets"}}\n' > "$P/.squad/config.json"
run() { OUT="$(cd "$P" && bash "$RT" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
F="$P/.squad/readiness/tickets/12.json"

# RT-1 happy path: file written, passes the validator, stdout contract
run 12
check "RT-1 exit 0" 0 "$RC"
check "RT-1 OUTCOME" read "$(kv OUTCOME "$OUT")"
check "RT-1 OUTCOME once" 1 "$(printf '%s\n' "$OUT" | grep -c '^OUTCOME=')"
check "RT-1 TICKET_FILE" "$F" "$(kv TICKET_FILE "$OUT")"
python3 "$VAL" --schema issue-shape --file "$F" >/dev/null; check "RT-1 passes issue-shape" 0 $?
j() { jq -c "$1" "$F"; }
check "RT-2 key and status" '["12","open","Add the thing"]' "$(j '[.key,.status,.title]')"
check "RT-2 comment roles" '["reporter","other"]' "$(j '[.comments[].author_role]')"
check "RT-2 comment created" '"2026-12-01T10:00:00Z"' "$(j '.comments[0].created')"
check "RT-2 one subtask" '[{"key":"13","title":"Child task","status":"closed"}]' "$(j '.subtasks')"
check "RT-2 labels" '["needs-review","enhancement"]' "$(j '.labels')"
check "RT-2 links" '[{"type":"parent","key":"7"},{"type":"blocked_by","key":"3"},{"type":"blocking","key":"20"},{"type":"blocking","key":"21"}]' "$(j '.links')"
check "RT-2 fields empty" '{}' "$(j '.fields')"
check "RT-2 source" '{"tracker":"github","url":"https://github.com/acme/widgets/issues/12"}' "$(j '.source')"
grep -q -- '--repo acme/widgets' "$GH_SHIM_LOG"; check "RT-3 uses github.repo" 0 $?

# RT-4 null body, closed, no links/subtasks; overwrite on every read
run 15
check "RT-4 exit 0" 0 "$RC"
F15="$P/.squad/readiness/tickets/15.json"
check "RT-4 shape" '["","closed",[],[]]' "$(jq -c '[.description,.status,.links,.subtasks]' "$F15")"
echo stale > "$F"; run 12
check "RT-5 overwritten" "12" "$(jq -r .key "$F")"

# RT-6 not found -> 10, no file
run 99
check "RT-6 not found exits 10" 10 "$RC"
[ ! -e "$P/.squad/readiness/tickets/99.json" ]; check "RT-6 no file written" 0 $?

# RT-7 not logged in -> 20 with REASON
GH_SHIM_AUTH=none run 12
check "RT-7 exits 20" 20 "$RC"
case "$(kv REASON "$OUT")" in ?*) ok "RT-7 REASON present" ;; *) bad "RT-7 REASON present" ;; esac

# RT-8 usage errors
run; check "RT-8 no key exits 2" 2 "$RC"
run 'a/b'; check "RT-8 unsafe key exits 2" 2 "$RC"
run abc; check "RT-8 non-numeric github key exits 2" 2 "$RC"
run 12 --config "$TMP/missing.json"; check "RT-8 missing --config exits 2" 2 "$RC"
printf '{"memory":"repo","tracker":"nope"}\n' > "$TMP/c.json"
run 12 --config "$TMP/c.json"; check "RT-9 unknown tracker exits 2" 2 "$RC"

# RT-10 no tracker key -> github; no github.repo -> origin remote
printf '{"memory":"repo"}\n' > "$P/.squad/config.json"
git -C "$P" remote add origin https://github.com/acme/widgets.git
: > "$GH_SHIM_LOG"; run 12
check "RT-10 default tracker github via origin" 0 "$RC"
grep -q -- '--repo acme/widgets' "$GH_SHIM_LOG"; check "RT-10 repo from origin" 0 $?
git -C "$P" remote remove origin
run 12; check "RT-11 no repo anywhere exits 20" 20 "$RC"

# RT-12 path resolution fails -> 20 not-configured with the resolver hint
N="$TMP/bare"; mkdir -p "$N"
OUT="$(cd "$N" && bash "$RT" 12 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"
check "RT-12 exits 20" 20 "$RC"
check "RT-12 REASON" not-configured "$(kv REASON "$OUT")"
case "$ERR" in *"/ready --init"*) ok "RT-12 resolver hint on stderr" ;; *) bad "RT-12 resolver hint on stderr [$ERR]" ;; esac

# RT-13 no credential string under .squad/
printf '{"memory":"repo","github":{"repo":"acme/widgets"}}\n' > "$P/.squad/config.json"
SECRET="ghp_TESTSECRET0123456789abcdef"
GH_TOKEN="$SECRET" GITHUB_TOKEN="$SECRET" run 12
check "RT-13 read with token set" 0 "$RC"
if grep -rq "$SECRET" "$P/.squad" 2>/dev/null; then bad "RT-13 no credential under .squad"; else ok "RT-13 no credential under .squad"; fi
if printf '%s\n%s' "$OUT" "$ERR" | grep -q "$SECRET"; then bad "RT-13 no credential in output"; else ok "RT-13 no credential in output"; fi

# RT-14 no write call reached gh
if grep -q '^REJECTED' "$GH_SHIM_LOG"; then bad "RT-14 no rejected gh call"; else ok "RT-14 no rejected gh call"; fi

# RT-15 sub-issues are paginated: 35 over two pages all listed
run 40
check "RT-15 exit 0" 0 "$RC"
check "RT-15 35 subtasks" 35 "$(jq '.subtasks | length' "$P/.squad/readiness/tickets/40.json")"
check "RT-15 last subtask" '"134"' "$(jq -c '.subtasks[-1].key' "$P/.squad/readiness/tickets/40.json")"

# RT-15b page 2 fails -> exit 20, no ticket file, no partial list
FX="$TMP/fx"; rm -rf "$FX"; cp -R "$GH_SHIM_FIXTURES" "$FX"; : > "$FX/sub-issues-40.page-2.fail"
rm -f "$P/.squad/readiness/tickets/40.json"
GH_SHIM_FIXTURES="$FX" run 40
check "RT-15b exit 20" 20 "$RC"
check "RT-15b REASON" sub-issues-failed "$(kv REASON "$OUT")"
[ ! -f "$P/.squad/readiness/tickets/40.json" ]; check "RT-15b no ticket file" 0 $?
# RT-15c page 1 fails -> [] and exit 0
rm -f "$FX/sub-issues-40.page-2.fail"; : > "$FX/sub-issues-40.page-1.fail"
GH_SHIM_FIXTURES="$FX" run 40
check "RT-15c exit 0" 0 "$RC"
check "RT-15c no subtasks" 0 "$(jq '.subtasks | length' "$P/.squad/readiness/tickets/40.json")"
# RT-15d no empty page within the cap -> exit 20
rm -f "$P/.squad/readiness/tickets/40.json"
GH_SHIM_SUB_ENDLESS=1 run 40
check "RT-15d exit 20" 20 "$RC"
check "RT-15d REASON" sub-issues-truncated "$(kv REASON "$OUT")"
[ ! -f "$P/.squad/readiness/tickets/40.json" ]; check "RT-15d no ticket file" 0 $?

# RT-16 leading zeros: 012 reads issue 12 and writes 12.json
rm -f "$F"; : > "$GH_SHIM_LOG"
run 012
check "RT-16 exit 0" 0 "$RC"
check "RT-16 TICKET_FILE normalized" "$F" "$(kv TICKET_FILE "$OUT")"
[ -f "$F" ] && [ ! -f "$P/.squad/readiness/tickets/012.json" ]; check "RT-16 12.json only" 0 $?
grep -q 'issue view 12 ' "$GH_SHIM_LOG"; check "RT-16 gh read issue 12" 0 $?

# RT-17 every REASON= literal of the GitHub tracker is listed in SCRIPT_CONTRACT.md
CONTRACT_GH="$(sed -n '/^- GitHub tracker:/,/^- Jira tracker/p' "$REPO_ROOT/SCRIPT_CONTRACT.md")"
for r in $(grep -o 'REASON=[a-z-]*\|fail20 [a-z-]*\|emit REASON [a-z-]*' "$H/trackers/github/read-ticket.sh" | sed -E 's/^(REASON=|fail20 |emit REASON )//' | sort -u); do
  printf '%s\n' "$CONTRACT_GH" | grep -q "\`$r\`"; check "RT-17 contract lists $r" 0 $?
done

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
