#!/usr/bin/env bash
# Tests for claude/core/hooks/trackers/jira/read-ticket.sh and adf.py (#537).
# Uses scripts/curl-shim/{curl,security} with scripts/fixtures/jira/; never a
# real Jira site, never the real keychain. Writes only under a temp dir. Bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-read-ticket-jira TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE|GH_SHIM|CURL_SHIM|SECURITY_SHIM|JIRA)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export SECOND_BRAIN_PATH="$TMP/novault"
H="$REPO_ROOT/claude/core/hooks"
RT="$H/read-ticket"; VAL="$H/squad-validate.py"; ADF="$H/trackers/jira/adf.py"
export PATH="$REPO_ROOT/scripts/curl-shim:$PATH"
export CURL_SHIM_FIXTURES="$REPO_ROOT/scripts/fixtures/jira"
export CURL_SHIM_LOG="$TMP/curl.log"; : > "$CURL_SHIM_LOG"
export SECURITY_SHIM_LOG="$TMP/security.log"; : > "$SECURITY_SHIM_LOG"
# The wait is injectable: a recorder instead of a real sleep.
printf '#!/usr/bin/env bash\necho "$1" >> "%s"\n' "$TMP/sleep.log" > "$TMP/fake-sleep"; chmod +x "$TMP/fake-sleep"
export SQUAD_JIRA_SLEEP="$TMP/fake-sleep"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

SECRET_TOKEN="tok_TESTSECRET0123456789abcdef"
export JIRA_EMAIL="rita@example.com" JIRA_API_TOKEN="$SECRET_TOKEN"
export CURL_SHIM_EXPECT_USER="rita@example.com:$SECRET_TOKEN"

P="$TMP/proj"; mkdir -p "$P/.squad"; git -C "$P" init -q -b main
P="$(cd "$P" && pwd -P)"
cat > "$P/.squad/config.json" <<'JSON'
{"memory":"repo","tracker":"jira","jira":{"site":"https://acme.atlassian.net/","custom_fields":{"customfield_10010":"Story points","customfield_10020":"Teams","customfield_10030":"Priority","customfield_10040":"Empty one"}}}
JSON
export CURL_SHIM_STATE="$TMP/shimstate"
run() { rm -rf "$CURL_SHIM_STATE"; : > "$TMP/sleep.log"; OUT="$(cd "$P" && bash "$RT" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
fileof() { echo "$P/.squad/readiness/tickets/$1.json"; }
F="$(fileof PROJ-1)"
j() { jq -c "$1" "$F"; }

# J-1 happy path through the dispatcher
run PROJ-1
check "J-1 exit 0" 0 "$RC"
check "J-1 OUTCOME" read "$(kv OUTCOME "$OUT")"
python3 "$VAL" --schema issue-shape --file "$F" >/dev/null; check "J-1 passes issue-shape" 0 $?
check "J-2 key title status" '["PROJ-1","Add the export","In Progress"]' "$(j '[.key,.title,.status]')"
check "J-2 labels" '["backend","needs-review"]' "$(j '.labels')"
check "J-2 source" '{"tracker":"jira","url":"https://acme.atlassian.net/browse/PROJ-1"}' "$(j '.source')"
check "J-3 description: two paragraphs then the list, in order" '"First paragraph.\n\nSecond paragraph.\n\n- item one\n- item two"' "$(j '.description')"
check "J-4 three comments over two pages" 3 "$(j '.comments|length')"
check "J-4 roles" '["reporter","assignee","other"]' "$(j '[.comments[].author_role]')"
check "J-4 order and body" '["Reporter note.","Assignee reply.","Third, from someone else."]' "$(j '[.comments[].body]')"
check "J-4 created" '"2026-12-01T10:00:00.000+0000"' "$(j '.comments[0].created')"
check "J-5 two subtasks" '[{"key":"PROJ-11","title":"Write the parser","status":"Done"},{"key":"PROJ-12","title":"Write the docs","status":"To Do"}]' "$(j '.subtasks')"
check "J-6 links outward and inward names" '[{"type":"blocks","key":"PROJ-30"},{"type":"is blocked by","key":"PROJ-20"}]' "$(j '.links')"
check "J-7 custom fields as text" '{"Story points":"5","Teams":"Alpha, Beta, Gamma","Priority":"High","Empty one":""}' "$(j '.fields')"
grep -q 'startAt=0' "$CURL_SHIM_LOG" && grep -q 'startAt=2' "$CURL_SHIM_LOG"; check "J-4 asked page 0 and page 2" 0 $?
grep 'rest/api/3/issue/PROJ-1?' "$CURL_SHIM_LOG" | head -n 1 | grep -q 'fields=summary,description,comment,subtasks,issuelinks,status,labels,reporter,assignee,customfield_10010,customfield_10020,customfield_10030,customfield_10040'
check "J-8 issue URL lists the fields and custom field ids" 0 $?

# J-9 rich ADF
run PROJ-2; F="$(fileof PROJ-2)"
check "J-9 exit 0" 0 "$RC"
EXP='Goal\n\nPing @Alice please\nnext line\n\n1. step one\n2. step two\n  - nested\n\n```bash\necho one\necho two\n```\n\nquoted text\n\nLast.'
check "J-9 rich description" "\"$EXP\"" "$(j '.description')"
check "J-9 no comments, no links, empty custom fields" '[[],[],{"Story points":"","Teams":"","Priority":"","Empty one":""}]' "$(j '[.comments,.links,.fields]')"
python3 "$VAL" --schema issue-shape --file "$F" >/dev/null; check "J-9 passes issue-shape" 0 $?

# J-10 null description, null people
run PROJ-3; F="$(fileof PROJ-3)"
check "J-10 null description is empty" '["","Done"]' "$(j '[.description,.status]')"
python3 "$VAL" --schema issue-shape --file "$F" >/dev/null; check "J-10 passes issue-shape" 0 $?

# adf.py text: direct
check "J-11 adf text of a bare paragraph" "hello" "$(printf '{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"hello"}]}]}' | python3 "$ADF" text)"
check "J-11 adf text of an unknown node keeps its text" "inner" "$(printf '{"type":"doc","content":[{"type":"panel","content":[{"type":"paragraph","content":[{"type":"text","text":"inner"}]}]}]}' | python3 "$ADF" text)"

# J-12 HTTP cases
run PROJ-4; check "J-12 429 then 200 exits 0" 0 "$RC"
check "J-12 waited the Retry-After" "0" "$(tr '\n' ' ' < "$TMP/sleep.log" | sed 's/ *$//')"
check "J-12 issue was requested twice" 2 "$(grep -c 'rest/api/3/issue/PROJ-4?' "$CURL_SHIM_LOG")"
run PROJ-5; check "J-13 429 with a date Retry-After exits 0" 0 "$RC"
check "J-13 waited 5 s" "5" "$(tr '\n' ' ' < "$TMP/sleep.log" | sed 's/ *$//')"
run PROJ-6; check "J-14 429 with Retry-After 99 exits 0" 0 "$RC"
check "J-14 wait capped at 30 s" "30" "$(tr '\n' ' ' < "$TMP/sleep.log" | sed 's/ *$//')"
run PROJ-7; check "J-15 429 twice exits 20" 20 "$RC"
check "J-15 REASON" rate-limited "$(kv REASON "$OUT")"
run PROJ-8; check "J-16 403 exits 20" 20 "$RC"; check "J-16 REASON" forbidden "$(kv REASON "$OUT")"
run PROJ-9; check "J-17 401 exits 20" 20 "$RC"; check "J-17 REASON" unauthorized "$(kv REASON "$OUT")"
run PROJ-10; check "J-18 503 exits 20" 20 "$RC"; check "J-18 REASON" server-error "$(kv REASON "$OUT")"
run PROJ-11; check "J-19 other 4xx exits 20" 20 "$RC"; check "J-19 REASON" http-error "$(kv REASON "$OUT")"
run PROJ-99; check "J-20 404 exits 10" 10 "$RC"; check "J-20 REASON" not-found "$(kv REASON "$OUT")"
[ ! -e "$(fileof PROJ-99)" ]; check "J-20 no file written" 0 $?
run PROJ-13; check "J-21 a failing comment page exits 20" 20 "$RC"
[ ! -e "$(fileof PROJ-13)" ]; check "J-21 no file written" 0 $?
CURL_SHIM_NETDOWN=1 run PROJ-1; check "J-22 network down exits 20" 20 "$RC"; check "J-22 REASON" network "$(kv REASON "$OUT")"

# J-23 credentials (unset at top level: counters do not survive a subshell)
unset JIRA_EMAIL JIRA_API_TOKEN
run PROJ-1; check "J-23 no credentials exits 20" 20 "$RC"; check "J-23 REASON" no-credentials "$(kv REASON "$OUT")"
export JIRA_EMAIL="rita@example.com"
: > "$SECURITY_SHIM_LOG"
SECURITY_SHIM_EMAIL=rita@example.com SECURITY_SHIM_TOKEN="$SECRET_TOKEN" run PROJ-1
check "J-24 token from the keychain" 0 "$RC"
grep -q 'find-generic-password -s squad-jira -a rita@example.com -w' "$SECURITY_SHIM_LOG"; check "J-24 keychain item looked up by email" 0 $?
run PROJ-1; check "J-25 keychain without the item exits 20" 20 "$RC"; check "J-25 REASON" no-credentials "$(kv REASON "$OUT")"
export JIRA_API_TOKEN="$SECRET_TOKEN"
: > "$SECURITY_SHIM_LOG"; run PROJ-1
check "J-26 env set: keychain not called" 0 "$(wc -l < "$SECURITY_SHIM_LOG" | tr -d ' ')"

# J-27 no credential value anywhere it should not be
run PROJ-1
if grep -rq "$SECRET_TOKEN" "$P/.squad" 2>/dev/null; then bad "J-27 no credential under .squad"; else ok "J-27 no credential under .squad"; fi
if printf '%s\n%s' "$OUT" "$ERR" | grep -q "$SECRET_TOKEN"; then bad "J-27 no credential in output"; else ok "J-27 no credential in output"; fi
if grep -q "$SECRET_TOKEN" "$CURL_SHIM_LOG"; then bad "J-27 no credential in curl argv"; else ok "J-27 no credential in curl argv"; fi
if grep -q '^REJECTED' "$CURL_SHIM_LOG"; then bad "J-28 no rejected curl call"; else ok "J-28 no rejected curl call"; fi

# J-29 config and key errors
run 'PROJ/1'; check "J-29 unsafe key exits 2" 2 "$RC"
run proj1; check "J-29 key not shaped like a Jira key exits 2" 2 "$RC"
printf '{"memory":"repo","tracker":"jira"}\n' > "$P/.squad/config.json"
run PROJ-1; check "J-30 no jira.site exits 20" 20 "$RC"; check "J-30 REASON" no-site "$(kv REASON "$OUT")"
printf '{"memory":"repo","tracker":"jira","jira":{"site":"ftp://acme.example"}}\n' > "$P/.squad/config.json"
run PROJ-1; check "J-31 non-http site exits 20" 20 "$RC"; check "J-31 REASON" bad-site "$(kv REASON "$OUT")"
printf '{"memory":"repo","tracker":"jira","jira":{"site":"acme.atlassian.net"}}\n' > "$P/.squad/config.json"
run PROJ-1; check "J-32 bare host gets https" 0 "$RC"
check "J-32 browse url" "https://acme.atlassian.net/browse/PROJ-1" "$(jq -r .source.url "$(fileof PROJ-1)")"
check "J-32 no custom fields without config" '{}' "$(jq -c .fields "$(fileof PROJ-1)")"

# J-33 insecure site: http:// is refused before any request, except localhost / 127.0.0.1
setsite() { jq -nc --arg s "$1" '{memory:"repo",tracker:"jira",jira:{site:$s}}' > "$P/.squad/config.json"; }
for S in http://example.atlassian.net http://localhost.evil.example http://localhost@evil.example http://evil.example/localhost http://127.0.0.1.evil.example http://localhost:1@evil.example http://127.0.0.1:9@evil.example http://localhost:8.evil.example; do
  setsite "$S"; : > "$CURL_SHIM_LOG"; run PROJ-1
  check "J-33 $S exits 20" 20 "$RC"; check "J-33 $S REASON" insecure-site "$(kv REASON "$OUT")"
  check "J-33 $S no curl call" 0 "$(wc -l < "$CURL_SHIM_LOG" | tr -d ' ')"
done
for S in http://localhost:8080 http://127.0.0.1:8080 http://localhost; do
  setsite "$S"; : > "$CURL_SHIM_LOG"; run PROJ-1
  check "J-34 $S proceeds" 0 "$RC"
  grep -q "curl .*$S/rest/api/3/issue/PROJ-1?" "$CURL_SHIM_LOG"; check "J-34 $S requested" 0 $?
done
# backslash and percent-encoded @ look like localhost but are not: refused before any request
for S in 'http://localhost\@evil.example' 'http://localhost%40evil.example'; do
  setsite "$S"; : > "$CURL_SHIM_LOG"; run PROJ-1
  check "J-33 $S exits 20" 20 "$RC"
  case "$(kv REASON "$OUT")" in bad-site|insecure-site) ok "J-33 $S REASON refused";; *) bad "J-33 $S REASON refused";; esac
  check "J-33 $S no curl call" 0 "$(wc -l < "$CURL_SHIM_LOG" | tr -d ' ')"
done
setsite "https://acme.atlassian.net"

# J-35 a newline in the token or the email is refused before curl runs
NL_TOKEN="$(printf 'tok_SENTINELZQ\ndef')"
: > "$CURL_SHIM_LOG"; JIRA_API_TOKEN="$NL_TOKEN" run PROJ-1
check "J-35 token with newline exits 20" 20 "$RC"; check "J-35 REASON" bad-credential "$(kv REASON "$OUT")"
check "J-35 no curl call" 0 "$(wc -l < "$CURL_SHIM_LOG" | tr -d ' ')"
: > "$CURL_SHIM_LOG"; JIRA_EMAIL="$(printf 'rita@example.com\nuser = "x"')" run PROJ-1
check "J-35 email with newline exits 20" 20 "$RC"; check "J-35 email REASON" bad-credential "$(kv REASON "$OUT")"
check "J-35 no curl call for email" 0 "$(wc -l < "$CURL_SHIM_LOG" | tr -d ' ')"
: > "$CURL_SHIM_LOG"; JIRA_API_TOKEN="$(printf 'tok\rabc')" run PROJ-1
check "J-35 token with carriage return exits 20" 20 "$RC"
check "J-35 no curl call for CR" 0 "$(wc -l < "$CURL_SHIM_LOG" | tr -d ' ')"
if printf '%s\n%s' "$OUT" "$ERR" | grep -q 'SENTINELZQ'; then bad "J-35 no token text in output"; else ok "J-35 no token text in output"; fi

# J-36 the contract names the Jira reasons, jq, and the once-per-request 429 retry
JB="$(awk '/^- Jira tracker/{f=1;next} f&&/^- /{f=0} f' "$REPO_ROOT/SCRIPT_CONTRACT.md")"
DB="$(awk '/^## The `read-ticket` verb/{f=1;next} /^- Jira tracker/{f=0} f' "$REPO_ROOT/SCRIPT_CONTRACT.md")"
for w in insecure-site bad-credential; do
  printf '%s' "$JB" | grep -q "\`$w\`"; check "J-36 Jira bullet lists $w" 0 $?
done
printf '%s' "$JB" | grep -q 'once per HTTP request'; check "J-36 Jira bullet: retry once per HTTP request" 0 $?
printf '%s' "$JB" | grep -q '`jq`'; check "J-36 Jira bullet lists jq" 0 $?
for w in no-credentials unauthorized rate-limited insecure-site bad-credential; do
  printf '%s' "$DB" | grep -q "\`$w\`"; check "J-36 dispatcher exit-20 list has $w" 0 $?
done

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
