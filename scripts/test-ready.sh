#!/usr/bin/env bash
# Tests for claude/modules/readiness/hooks/ready.sh (the /ready skill's scripted steps, #538).
# Uses scripts/gh-shim/gh with scripts/fixtures/read-ticket/; never real GitHub or Jira.
# Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-ready TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/novault"
R="$REPO_ROOT/claude/modules/readiness/hooks/ready.sh"
VAL="$REPO_ROOT/claude/core/hooks/squad-validate.py"
export PATH="$REPO_ROOT/scripts/gh-shim:$PATH"
export GH_SHIM_FIXTURES="$REPO_ROOT/scripts/fixtures/read-ticket"
export GH_SHIM_LOG="$TMP/gh.log"; : > "$GH_SHIM_LOG"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

newproj() {  # newproj <name>: an empty git repo, no vault
  mkdir -p "$TMP/$1"; git -C "$TMP/$1" init -q -b main; P="$(cd "$TMP/$1" && pwd -P)"
}
run() { OUT="$(cd "$P" && bash "$R" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }

READER_BLOCKED="$TMP/reader-blocked.md"
cat > "$READER_BLOCKED" <<'EOS'
## Issue 12

### What this proposes
Add the thing.

### How the existing system works, per this issue
The system has no thing today.

### Guessed
- The thing is a flag.
- The flag defaults to off.

### Inferred from code
- The config lives in config.json.

### Blockers
- schema: the key name of the flag is not stated.
EOS
READER_READY="$TMP/reader-ready.md"
cat > "$READER_READY" <<'EOS'
## Issue 12

### What this proposes
Add the thing.

### How the existing system works, per this issue
The system has no thing today.

### Guessed
- none

### Inferred from code
- none

### Blockers
- none
EOS
CLAR="$TMP/clar.md"
cat > "$CLAR" <<'EOS'
## Proposed clarifications

- The key name of the flag is `thing`.
- The flag is off by default.
EOS

# R-1 init: config with apply false, empty glossary; the second init exits 10 and changes nothing
newproj p1
run --help
check "R-0 unknown verb exits 2" 2 "$RC"
run init
check "R-1 init exits 0" 0 "$RC"
CFG="$P/.squad/config.json"
check "R-1 apply is false" false "$(jq -r .apply "$CFG")"
check "R-1 schema_version 0" 0 "$(jq -r .schema_version "$CFG")"
check "R-1 memory repo" repo "$(jq -r .memory "$CFG")"
check "R-1 tracker github" github "$(jq -r .tracker "$CFG")"
check "R-1 glossary key" glossary.md "$(jq -r .glossary "$CFG")"
check "R-1 jira absent" null "$(jq -r .jira "$CFG")"
[ -f "$P/.squad/glossary.md" ] && [ ! -s "$P/.squad/glossary.md" ]; check "R-1 empty glossary written" 0 $?
echo '{"x":1}' > "$CFG"; run init
check "R-2 second init exits 10" 10 "$RC"
check "R-2 config untouched" '{"x":1}' "$(cat "$CFG")"

# R-3 jira needs --site
newproj p2
run init --tracker jira
check "R-3 jira without site exits 2" 2 "$RC"
[ ! -e "$P/.squad/config.json" ]; check "R-3 nothing written" 0 $?
run init --site https://x.atlassian.net
check "R-3 site without jira exits 2" 2 "$RC"
run init --tracker jira --site https://x.atlassian.net
check "R-3 jira with site exits 0" 0 "$RC"
check "R-3 jira.site" https://x.atlassian.net "$(jq -r .jira.site "$P/.squad/config.json")"
run init --tracker svn
check "R-3 unknown tracker exits 2" 2 "$RC"

# R-4 prepare before init: not configured, exit 10, nothing written
newproj p3
SECOND_BRAIN_PATH="" run prepare 12
check "R-4 prepare without config exits 10" 10 "$RC"
check "R-4 reason" not-configured "$(kv REASON "$OUT")"
printf '%s\n' "$ERR" | grep -q 'ready --init'; check "R-4 hint names /ready --init" 0 $?
[ ! -e "$P/.squad" ]; check "R-4 nothing written" 0 $?

# R-5 the main flow in repo mode on a GitHub issue
newproj p4
run init; printf '{"schema_version":0,"memory":"repo","tracker":"github","apply":false,"glossary":"glossary.md","github":{"repo":"acme/widgets"}}\n' > "$P/.squad/config.json"
run prepare 12
check "R-5 prepare exits 0" 0 "$RC"
check "R-5 OUTCOME" prepared "$(kv OUTCOME "$OUT")"
W="$(kv WORK_DIR "$OUT")"; OD="$(kv OUT_DIR "$OUT")"
check "R-5 OUT_DIR" "$P/.squad/readiness/12" "$OD"
check "R-5 no glossary content, glossary file present" "$P/.squad/glossary.md" "$(kv GLOSSARY "$OUT")"
[ -d "$W" ]; check "R-5 work dir exists" 0 $?
[ ! -e "$OD" ]; check "R-5 prepare writes no result dir" 0 $?
cp "$READER_BLOCKED" "$W/reader.md"; cp "$CLAR" "$W/clar.md"
run write 12 --reader "$W/reader.md" --clarifications "$W/clar.md" --work-dir "$W"
check "R-5 write exits 0" 0 "$RC"
check "R-5 VERDICT" blocked "$(kv VERDICT "$OUT")"
check "R-5 BLOCKERS" 1 "$(kv BLOCKERS "$OUT")"
check "R-5 GUESSES" 2 "$(kv GUESSES "$OUT")"
check "R-5 INFERRED" 1 "$(kv INFERRED "$OUT")"
python3 "$VAL" --schema readiness-result --file "$OD/result.json" >/dev/null; check "R-5 result passes the validator" 0 $?
check "R-5 patch op" '[{"op":"append","path":"description"}]' "$(jq -c '[.patch[] | {op,path}]' "$OD/result.json")"
check "R-5 patch value is wrapped" 0 "$(jq -r '.patch[0].value | (startswith("<!-- squad:readiness -->\n## Proposed clarifications") and endswith("<!-- /squad:readiness -->")) | if . then 0 else 1 end' "$OD/result.json")"
grep -q 'op: append' "$OD/patch.md" && grep -q 'The flag is off by default' "$OD/patch.md"; check "R-5 patch.md rendered" 0 $?
grep -q '^## Challenge' "$OD/patch.md"; check "R-5 no Challenge section without the flag" 1 $?
[ ! -e "$W" ]; check "R-5 work dir removed" 0 $?
# zero tracker writes: every gh call is a read, nothing was rejected
grep -c '^REJECTED' "$GH_SHIM_LOG" | grep -q '^0$'; check "R-6 gh shim rejected no write" 0 $?
grep -v '^gh \(issue view\|api\)' "$GH_SHIM_LOG" | grep -q .; check "R-6 only reads reached the tracker" 1 $?

# R-7 challenge text goes into patch.md under ## Challenge
printf '## Verdict: revise\n\n- Name the key.\n' > "$TMP/chal.md"
run write 12 --reader "$READER_BLOCKED" --clarifications "$CLAR" --challenge "$TMP/chal.md"
check "R-7 write with --challenge exits 0" 0 "$RC"
grep -q '^## Challenge$' "$P/.squad/readiness/12/patch.md" && grep -q 'Verdict: revise' "$P/.squad/readiness/12/patch.md"; check "R-7 patch.md has the Challenge section" 0 $?
check "R-7 result.json unchanged by challenge" 0 "$(jq 'has("challenge") | if . then 1 else 0 end' "$P/.squad/readiness/12/result.json")"

# R-8 ready verdict: empty patch, no clarifications needed
run write 12 --reader "$READER_READY" --clarifications /dev/null
check "R-8 ready write exits 0" 0 "$RC"
check "R-8 verdict ready" ready "$(kv VERDICT "$OUT")"
check "R-8 empty patch" '[]' "$(jq -c .patch "$P/.squad/readiness/12/result.json")"

# R-9 bad clarifications: exit 10, previous files kept, nothing replaced
cp "$P/.squad/readiness/12/result.json" "$TMP/before.json"
printf 'just prose\n' > "$TMP/bad.md"
run write 12 --reader "$READER_BLOCKED" --clarifications "$TMP/bad.md"
check "R-9 clarifications without the heading exit 10" 10 "$RC"
cmp -s "$TMP/before.json" "$P/.squad/readiness/12/result.json"; check "R-9 result.json untouched" 0 $?
printf '## Proposed clarifications\n' > "$TMP/bad2.md"
run write 12 --reader "$READER_BLOCKED" --clarifications "$TMP/bad2.md"
check "R-9 heading without a statement exits 10" 10 "$RC"
# a Reader text without a block for the key
printf '## Issue 99\n\n### Blockers\n- none\n' > "$TMP/other.md"
run write 12 --reader "$TMP/other.md" --clarifications "$CLAR"
check "R-9 Reader text without the key exits 10" 10 "$RC"
run write 77 --reader "$READER_BLOCKED" --clarifications "$CLAR"
check "R-9 no ticket file exits 10" 10 "$RC"
run write ../x --reader "$READER_BLOCKED" --clarifications "$CLAR"
check "R-9 unsafe key exits 2" 2 "$RC"

# R-10 STE findings: lint reports, write stores the remaining ones
cat > "$TMP/long.md" <<'EOS'
## Proposed clarifications

- The flag will be utilized by the loader to decide whether the new behaviour is active for every user of the system at start up time and during every later reload of the full configuration.
EOS
run lint --file "$TMP/long.md"
check "R-10 lint exits 10 on findings" 10 "$RC"
printf '%s\n' "$OUT" | grep -q '^FINDING=' ; check "R-10 FINDING lines passed through" 0 $?
check "R-10 GLOSSARY none (empty glossary is a file)" "$P/.squad/glossary.md" "$(kv GLOSSARY "$OUT")"
run write 12 --reader "$READER_BLOCKED" --clarifications "$TMP/long.md"
check "R-10 write exits 0 with findings" 0 "$RC"
[ "$(kv STE_FINDINGS "$OUT")" -ge 1 ]; check "R-10 STE_FINDINGS counted" 0 $?
check "R-10 ste_findings stored" "$(kv STE_FINDINGS "$OUT")" "$(jq '.ste_findings | length' "$P/.squad/readiness/12/result.json")"
python3 "$VAL" --schema readiness-result --file "$P/.squad/readiness/12/result.json" >/dev/null; check "R-10 result still valid" 0 $?
run lint --file "$CLAR"
check "R-10 clean text exits 0" 0 "$RC"

# R-11 glossary: configured path is passed, a missing file omits the flag
printf -- '- thing: the feature flag | avoid: gizmo\n' > "$P/.squad/glossary.md"
printf '## Proposed clarifications\n\n- The gizmo is off.\n' > "$TMP/gl.md"
run lint --file "$TMP/gl.md"
printf '%s\n' "$OUT" | grep -q '^FINDING=glossary-synonym'; check "R-11 glossary synonym found" 0 $?
rm -f "$P/.squad/glossary.md"
run lint --file "$TMP/gl.md"
check "R-11 missing glossary: GLOSSARY none" none "$(kv GLOSSARY "$OUT")"
check "R-11 missing glossary: still lints (exit 0)" 0 "$RC"

# R-12 read-ticket failures: print the reason, write nothing
newproj p5
run init; printf '{"schema_version":0,"memory":"repo","tracker":"github","apply":false,"glossary":"glossary.md","github":{"repo":"acme/widgets"}}\n' > "$P/.squad/config.json"
run prepare 99
check "R-12 not found exits 10" 10 "$RC"
check "R-12 reason not-found" not-found "$(kv REASON "$OUT")"
[ -z "$(find "$P/.squad/readiness" -type f 2>/dev/null)" ]; check "R-12 no file written" 0 $?
GH_SHIM_AUTH=none run prepare 12
check "R-12 tool failure exits 20" 20 "$RC"
[ -n "$(kv REASON "$OUT")" ]; check "R-12 reason printed" 0 $?
[ -z "$(find "$P/.squad/readiness" -type f 2>/dev/null)" ]; check "R-12 still no file written" 0 $?
# a Jira key on a github config is a usage error from read-ticket
run prepare PROJ-1
check "R-12 key rejected by the tracker exits 2" 2 "$RC"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
