#!/usr/bin/env bash
# Tests for claude/core/hooks/create-ticket and trackers/github/{create-ticket,preflight}.sh (#542).
# Uses scripts/gh-shim/gh (create mode for apply on, the default write-failing shim for apply off);
# never real GitHub. Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-create-ticket TMP
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; test_lore_shim "$REPO_ROOT/lore" "$TMP/xdg"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/vault"; mkdir -p "$SECOND_BRAIN_PATH"
H="$REPO_ROOT/claude/core/hooks"
CT="$H/create-ticket"
export PATH="$REPO_ROOT/scripts/gh-shim:$PATH"
export GH_SHIM_LOG="$TMP/gh.log"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

# fresh <name> <apply true|false>: a vault-mapped project (its config in the vault
# .squad, #590), an empty batch dir, a clean shim.
fresh() {
  P="$TMP/$1"; rm -rf "$P"; mkdir -p "$P"; git -C "$P" init -q -b main
  P="$(cd "$P" && pwd -P)"
  S="$SECOND_BRAIN_PATH/projects/$1/.squad"; rm -rf "$SECOND_BRAIN_PATH/projects/$1"; mkdir -p "$S"
  _cfg="$SECOND_BRAIN_PATH/lore-config.json"; [ -f "$_cfg" ] || printf '{"projects":{}}\n' > "$_cfg"
  jq --arg k "$P" --arg v "$1" '.projects[$k]=$v' "$_cfg" > "$_cfg.tmp" && mv "$_cfg.tmp" "$_cfg"
  printf '{"apply":%s}\n' "$2" > "$S/config.json"
  printf '{"chisel":{"mode":"connected"}}\n' > "$S/chisel-config.json"
  B="$P/drafts/batch-20261202-100000"; mkdir -p "$B"
  : > "$GH_SHIM_LOG"; rm -f "$TMP/counter"
  unset GH_SHIM_CREATE GH_SHIM_COUNTER GH_SHIM_CREATE_FAIL_AT GH_SHIM_ITEMADD_FAIL
  if [ "$2" = true ]; then export GH_SHIM_CREATE=1 GH_SHIM_COUNTER="$TMP/counter"; fi
}
# mkdraft <Dn> <title> <body> <parent|-> <blocked-csv|-> <project|->
mkdraft() {
  jq -n --arg dk "$1" --arg t "$2" --arg b "$3" --arg par "$4" --arg bl "$5" --arg pr "$6" '
    {key:$dk,title:$t,description:$b,comments:[],source:{tracker:"github",url:""},
     meta:({draft_key:$dk,blocked_by:(if $bl=="-" then [] else ($bl|split(",")) end),labels:[],review_label:"needs-review"}
       + (if $par=="-" then {} else {parent:$par} end) + (if $pr=="-" then {} else {project:$pr} end))}' > "$B/$1.json"
}
# mkready <Dn> <verdict>
mkready() {
  jq -n --arg k "$1" --arg v "$2" '{schema_version:0,ticket_key:$k,snapshot_sha256:"x",verdict:$v,
    counts:{blockers:0,guesses:0,inferred:0},blockers:[],guesses:[],inferred:[],patch:[],ste_findings:[],rendered_markdown:""}' > "$B/$1.readiness.json"
}
batch3() {
  mkdraft D1 "Parent batch" "Parent summary" - - octocat/2
  mkdraft D2 "First slice" "First body" D1 - octocat/2
  mkdraft D3 "Second slice" "Second body" D1 D2 octocat/2
  mkready D2 ready; mkready D3 blocked
}
run() { OUT="$(cd "$P" && bash "$CT" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
loop() { for d in D1 D2 D3; do run --draft "$B/$d.json" --batch-dir "$B"; LAST="$OUT"; [ "$RC" = 0 ] || return 0; done; }
creates() { grep -c 'issue create' "$GH_SHIM_LOG"; }

# CT-1 apply off, write-failing shim: refused, drafts untouched, no gh call at all
fresh a1 false; batch3
run --preflight --batch-dir "$B"
check "CT-1 preflight exit 10" 10 "$RC"; check "CT-1 preflight REASON" apply-off "$(kv REASON "$OUT")"
loop
check "CT-1 create exit 10" 10 "$RC"; check "CT-1 REASON" apply-off "$(kv REASON "$OUT")"
check "CT-1 no gh call" 0 "$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')"
check "CT-1 no REJECTED write" 0 "$(grep -c REJECTED "$GH_SHIM_LOG")"
[ ! -f "$B/created.json" ]; check "CT-1 no created.json" 0 $?
[ -f "$B/D1.json" ] && [ -f "$B/D3.readiness.json" ]; check "CT-1 drafts kept" 0 $?

# CT-2 apply on: the recorded calls equal the pre-split Chisel recording
fresh a2 true; batch3
run --preflight --batch-dir "$B"
check "CT-2 preflight exit 0" 0 "$RC"; check "CT-2 preflight OUTCOME" ready "$(kv OUTCOME "$OUT")"
loop
check "CT-2 loop exit 0" 0 "$RC"
check "CT-2 last KEY" 103 "$(kv KEY "$LAST")"
check "CT-2 last OUTCOME" created "$(kv OUTCOME "$LAST")"
check "CT-2 last READINESS" blocked "$(kv READINESS "$LAST")"
check "CT-2 last PROJECT_ADD" added "$(kv PROJECT_ADD "$LAST")"
if diff "$REPO_ROOT/scripts/fixtures/create-ticket/expected-gh-calls.txt" "$GH_SHIM_LOG" >"$TMP/diff"; then ok "CT-2 gh calls equal the pre-split recording"; else bad "CT-2 gh calls differ: $(cat "$TMP/diff")"; fi
check "CT-2 created.json batch_id" batch-20261202-100000 "$(jq -r .batch_id "$B/created.json")"
check "CT-2 created.json keys" "101,102,103" "$(jq -r '[.created.D1.key,.created.D2.key,.created.D3.key]|join(",")' "$B/created.json")"

# CT-3 a draft already in created.json: OUTCOME=exists, no call
fresh a3 true; batch3
printf '{"batch_id":"batch-20261202-100000","created":{"D1":{"key":"77","url":"https://github.com/o/r/issues/77"}}}\n' > "$B/created.json"
run --draft "$B/D1.json" --batch-dir "$B"
check "CT-3 exit 0" 0 "$RC"; check "CT-3 OUTCOME" exists "$(kv OUTCOME "$OUT")"; check "CT-3 KEY" 77 "$(kv KEY "$OUT")"
check "CT-3 no call" 0 "$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')"

# CT-4 a dependency missing from created.json: exit 10, nothing created
fresh a4 true; batch3
run --draft "$B/D2.json" --batch-dir "$B"
check "CT-4 parent: exit 10" 10 "$RC"; check "CT-4 parent: REASON" dependency-not-created "$(kv REASON "$OUT")"
printf '{"batch_id":"b","created":{"D1":{"key":"101","url":"u"}}}\n' > "$B/created.json"
run --draft "$B/D3.json" --batch-dir "$B"
check "CT-4 blocker: exit 10" 10 "$RC"; check "CT-4 blocker: REASON" dependency-not-created "$(kv REASON "$OUT")"
check "CT-4 no create call" 0 "$(creates)"
check "CT-4 created.json unchanged" '["D1"]' "$(jq -c '.created|keys' "$B/created.json")"

# CT-5 partial failure, then a re-run skips the created drafts
fresh a5 true; batch3
export GH_SHIM_CREATE_FAIL_AT=3
loop
check "CT-5 failing run exit 20" 20 "$RC"
check "CT-5 created.json holds D1 and D2" '["D1","D2"]' "$(jq -c '.created|keys' "$B/created.json")"
unset GH_SHIM_CREATE_FAIL_AT
loop
check "CT-5 re-run exit 0" 0 "$RC"
check "CT-5 re-run created D3 with the next number" 104 "$(kv KEY "$LAST")"
check "CT-5 only one more create call" 4 "$(creates)"
check "CT-5 D1 key kept" 101 "$(jq -r .created.D1.key "$B/created.json")"

# CT-6 readiness file missing: no blocked label, READINESS=missing; custom blocked label name
fresh a6 true; batch3; rm "$B/D3.readiness.json"
loop
check "CT-6 READINESS" missing "$(kv READINESS "$LAST")"
grep -q -- '--label blocked' "$GH_SHIM_LOG"; check "CT-6 no blocked label" 1 $?
fresh a6b true; batch3
loop
grep -q -- '--blocked-by 102 --label needs-review --label blocked' "$GH_SHIM_LOG"; check "CT-6 default blocked label" 0 $?
fresh a6c true; batch3
# core no longer reads module config: a config's state_labels and a chisel-config.json are ignored
printf '{"apply":true,"state_labels":{"blocked":"ignored"}}\n' > "$S/config.json"
printf '{"chisel":{"mode":"connected","state_labels":{"blocked":"ignored2"}}}\n' > "$S/chisel-config.json"
for d in D1 D2 D3; do run --draft "$B/$d.json" --batch-dir "$B" --blocked-label stuck; LAST="$OUT"; done
grep -q -- '--blocked-by 102 --label needs-review --label stuck' "$GH_SHIM_LOG"; check "CT-6 blocked label from --blocked-label" 0 $?
grep -q -- 'ignored' "$GH_SHIM_LOG"; check "CT-6 config blocked label not read" 1 $?
run --draft "$B/D3.json" --batch-dir "$B" --blocked-label; check "CT-6 --blocked-label needs a value" 2 "$RC"

# CT-7 project add fails: the issue stays recorded, PROJECT_ADD=failed
fresh a7 true; batch3
export GH_SHIM_ITEMADD_FAIL=1
run --draft "$B/D1.json" --batch-dir "$B"
check "CT-7 exit 0" 0 "$RC"; check "CT-7 PROJECT_ADD" failed "$(kv PROJECT_ADD "$OUT")"
check "CT-7 recorded" 101 "$(jq -r .created.D1.key "$B/created.json")"

# CT-8 usage and bad draft
fresh a8 true; batch3
run --batch-dir "$B"; check "CT-8 no --draft: exit 2" 2 "$RC"
printf '{"title":"x"}\n' > "$B/bad.json"
run --draft "$B/bad.json" --batch-dir "$B"; check "CT-8 bad draft: exit 2" 2 "$RC"
run --draft "$B/D1.json" --batch-dir "$TMP/nodir"; check "CT-8 missing batch dir: exit 2" 2 "$RC"
check "CT-8 no call" 0 "$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')"

# CT-9 preflight: project scope missing, gh too old
fresh a9 true; batch3
mkdir -p "$TMP/oldgh"; printf '#!/bin/sh\ncase "$1" in --version) echo "gh version 2.40.0";; *) echo ok;; esac\n' > "$TMP/oldgh/gh"; chmod +x "$TMP/oldgh/gh"
OLDPATH="$PATH"; PATH="$TMP/oldgh:$PATH"
run --preflight --batch-dir "$B"
check "CT-9 old gh: exit 20" 20 "$RC"; check "CT-9 old gh: REASON" gh-version "$(kv REASON "$OUT")"
PATH="$OLDPATH"

# CT-9 bump label from Kind: / Breaking: (#579)
bumpcase() { # <name> <Kind line or -> <extra body line or -> ; leaves the gh log in place
  fresh "$1" true; mkdraft D1 "Slice" "$(printf 'Body\n%s\n%s\n' "$([ "$2" = - ] || echo "$2")" "$([ "$3" = - ] || echo "$3")")" - - -
  run --draft "$B/D1.json" --batch-dir "$B"
}
bumpcase a9a "Kind: behaviour" -; check "CT-9 exit" 0 "$RC"
grep -q -- '--label enhancement' "$GH_SHIM_LOG"; check "CT-9 behaviour -> enhancement" 0 $?
grep -q -- 'breaking-change' "$GH_SHIM_LOG"; check "CT-9 behaviour: no breaking-change" 1 $?
bumpcase a9b "Kind: hardening" -
grep -q -- '--label bug' "$GH_SHIM_LOG"; check "CT-9 hardening -> bug" 0 $?
bumpcase a9c "Kind: fix" -
grep -q -- '--label bug' "$GH_SHIM_LOG"; check "CT-9 fix -> bug" 0 $?
bumpcase a9d "Kind: refactor" -
grep -qE -- '--label (bug|enhancement|breaking-change)' "$GH_SHIM_LOG"; check "CT-9 refactor -> no bump label" 1 $?
bumpcase a9e "Kind: enabler" -
grep -qE -- '--label (bug|enhancement|breaking-change)' "$GH_SHIM_LOG"; check "CT-9 enabler -> no bump label" 1 $?
bumpcase a9f "Kind: behaviour" "Breaking: yes"
grep -q -- '--label enhancement --label breaking-change' "$GH_SHIM_LOG" || grep -q -- '--label enhancement.*--label breaking-change' "$GH_SHIM_LOG"; check "CT-9 Breaking: yes adds breaking-change" 0 $?
bumpcase a9g - -
grep -qE -- '--label (bug|enhancement|breaking-change)' "$GH_SHIM_LOG"; check "CT-9 no Kind -> no bump label" 1 $?

# CT-10 --extra-labels (#868)
fresh a10 true; mkdraft D1 "Slice" "$(printf 'Body\nKind: behaviour\n')" - - -
printf 'area:okf\n\narea:privacy\nenhancement\n' > "$TMP/extra.txt"
run --draft "$B/D1.json" --batch-dir "$B" --extra-labels "$TMP/extra.txt"
check "CT-10 exit" 0 "$RC"
check "CT-10 create carries extras once, plus bump" 1 "$(grep 'issue create' "$GH_SHIM_LOG" | grep -c -- '--label area:okf --label area:privacy')"
check "CT-10 bump label not duplicated" 1 "$(grep 'issue create' "$GH_SHIM_LOG" | grep -o -- '--label enhancement' | wc -l | tr -d ' ')"
fresh a10e true; mkdraft D1 "Slice" "$(printf 'Body\nKind: behaviour\n')" - - -
printf '  area:okf \t\narea:okf\n   \n' > "$TMP/extra-ws.txt"
run --draft "$B/D1.json" --batch-dir "$B" --extra-labels "$TMP/extra-ws.txt"
check "CT-10 whitespace trimmed, dedup holds" 1 "$(grep 'issue create' "$GH_SHIM_LOG" | grep -o -- '--label area:okf' | wc -l | tr -d ' ')"
fresh a10b true; mkdraft D1 "Slice" "$(printf 'Body\nKind: behaviour\n')" - - -
run --draft "$B/D1.json" --batch-dir "$B"; BASE_CALL="$(grep 'issue create' "$GH_SHIM_LOG")"
fresh a10c true; mkdraft D1 "Slice" "$(printf 'Body\nKind: behaviour\n')" - - -
: > "$TMP/empty.txt"
run --draft "$B/D1.json" --batch-dir "$B" --extra-labels "$TMP/empty.txt"
check "CT-10 empty file: same call as without the flag" "$BASE_CALL" "$(grep 'issue create' "$GH_SHIM_LOG")"
fresh a10d true; mkdraft D1 "Slice" "Body" - - -
run --draft "$B/D1.json" --batch-dir "$B" --extra-labels "$TMP/nope.txt"
check "CT-10 missing file: exit 2, nothing created" "2/0" "$RC/$(creates)"

# CT-11 risk follow-up inherits source areas (#871): the Ralph step 2e derivation, then create-ticket
risk() { # <source n>
  gh issue view "$1" --json labels | jq -r '.labels[].name | select(startswith("area:"))' > "$TMP/N1.areas"
  mkdraft D1 "Risk note" "Body" - - -; jq '.meta.labels=["bug"]' "$B/D1.json" > "$B/D1.j" && mv "$B/D1.j" "$B/D1.json"
  run --draft "$B/D1.json" --batch-dir "$B" --extra-labels "$TMP/N1.areas"
}
export GH_SHIM_FIXTURES="$TMP/fx"; mkdir -p "$GH_SHIM_FIXTURES"
printf '{"number":5,"labels":[{"name":"bug"},{"name":"area:okf"}]}\n' > "$GH_SHIM_FIXTURES/issue-5.json"
printf '{"number":6,"labels":[{"name":"bug"}]}\n' > "$GH_SHIM_FIXTURES/issue-6.json"
fresh a11 true; risk 5
check "CT-11 areas file holds area:okf only" "area:okf" "$(cat "$TMP/N1.areas")"
check "CT-11 create carries bug and area:okf" 1 "$(grep 'issue create' "$GH_SHIM_LOG" | grep -c -- '--label bug.*--label area:okf')"
fresh a11b true; risk 6
check "CT-11 no area: exit 0, empty file" "0/0" "$RC/$(wc -c < "$TMP/N1.areas" | tr -d ' ')"
check "CT-11 no area: create carries bug, no area" "1/0" "$(grep 'issue create' "$GH_SHIM_LOG" | grep -c -- '--label bug')/$(grep 'issue create' "$GH_SHIM_LOG" | grep -c 'area:')"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
