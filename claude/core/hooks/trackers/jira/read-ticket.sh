#!/usr/bin/env bash
# trackers/jira/read-ticket.sh <key> <config-file|-> <out-file>
# Jira Cloud implementation of read-ticket (#537): curl against REST API v3, read
# only (GET). Writes an issue-shape JSON to <out-file>; the ADF to text and the
# mapping are done by adf.py. Stdout KEY=value (REASON= on failure).
# Exit 0 read, 2 usage (key not like PROJ-12), 10 not found (HTTP 404), 20
# credential, network, HTTP or config failure.
# Config: jira.site (https URL or bare host) and jira.custom_fields (field id ->
# name). Credentials: JIRA_EMAIL + JIRA_API_TOKEN from the environment, else the
# token from the macOS keychain item `squad-jira` for the account JIRA_EMAIL.
# The credential goes to curl on stdin (-K -), never on argv, and is never
# written to a file, stdout or stderr.
# Site: http:// exits 20 insecure-site unless the host is localhost or 127.0.0.1.
# A credential with a line break exits 20 bad-credential before curl runs.
# HTTP: 404 -> 10; 401, 403, 5xx and other 4xx -> 20; 429 waits Retry-After
# (a number of seconds, at most 30; else 5) and retries once per request, then 20.
# SQUAD_JIRA_SLEEP replaces `sleep` (tests).

. "$(dirname "${BASH_SOURCE[0]}")/../../squad-common.sh"

KEY="${1:-}"; CONFIG="${2:--}"; OUT="${3:-}"
[ -n "$KEY" ] && [ -n "$OUT" ] || squad_fail 2 "usage: read-ticket.sh <key> <config|-> <out-file>"
[[ "$KEY" =~ ^[A-Za-z][A-Za-z0-9_]*-[0-9]+$ ]] || squad_fail 2 "jira ticket key must look like PROJ-12, got '$KEY'"

fail20() { squad_emit REASON "$1"; squad_fail 20 "$2"; }
for b in curl jq python3; do
  command -v "$b" >/dev/null 2>&1 || fail20 "$b-missing" "read-ticket: $b not found"
done

SITE=""; CUSTOM='{}'
if [ "$CONFIG" != "-" ] && [ -f "$CONFIG" ]; then
  SITE="$(jq -r '(.jira.site // empty) | strings' "$CONFIG" 2>/dev/null)"
  CUSTOM="$(jq -c '(.jira.custom_fields // {}) | if type == "object" then . else {} end' "$CONFIG" 2>/dev/null)"
  [ -n "$CUSTOM" ] || CUSTOM='{}'
fi
[ -n "$SITE" ] || fail20 no-site "read-ticket: no jira.site in the config"
case "$SITE" in
  http://*|https://*) ;;
  *://*) fail20 bad-site "read-ticket: jira.site must be an http(s) URL" ;;
  *) SITE="https://$SITE" ;;
esac
SITE="${SITE%/}"
# The site goes into a curl URL and a config-free command line: no spaces or quotes.
case "$SITE" in *[[:space:]\"\'\\]*) fail20 bad-site "read-ticket: jira.site has unsafe characters" ;; esac

# The token goes in Basic auth: refuse cleartext http:// before any request. Only
# the exact host localhost or 127.0.0.1 (optional numeric port) is allowed (tests).
# The host part is cut at the first of / ? #; any @ (userinfo) is refused.
case "$SITE" in
  http://*)
    HOSTPART="${SITE#http://}"; HOSTPART="${HOSTPART%%[/?#]*}"
    if [[ "$HOSTPART" == *@* ]] || ! [[ "$HOSTPART" =~ ^(localhost|127\.0\.0\.1)(:[0-9]+)?$ ]]; then
      fail20 insecure-site "read-ticket: jira.site must use https (an http:// site would send the token in cleartext)"
    fi ;;
esac

# Credentials. The email is always needed (it names the keychain account too).
EMAIL="${JIRA_EMAIL:-}"; TOKEN="${JIRA_API_TOKEN:-}"
if [ -n "$EMAIL" ] && [ -z "$TOKEN" ] && command -v security >/dev/null 2>&1; then
  TOKEN="$(security find-generic-password -s squad-jira -a "$EMAIL" -w 2>/dev/null)"
fi
[ -n "$EMAIL" ] && [ -n "$TOKEN" ] || fail20 no-credentials "read-ticket: set JIRA_EMAIL and JIRA_API_TOKEN, or store the token in the keychain item squad-jira"
# A line break would end the `user = "..."` config line and inject more curl options.
case "$EMAIL$TOKEN" in
  *$'\n'*|*$'\r'*) fail20 bad-credential "read-ticket: the email or token contains a line break" ;;
esac
USERCFG="$(printf '%s:%s' "$EMAIL" "$TOKEN" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"

W="$(mktemp -d "${TMPDIR:-/tmp}/read-ticket.XXXXXX")" || fail20 write-failed "mktemp failed"
trap 'rm -rf "$W"' EXIT

wait_secs() { "${SQUAD_JIRA_SLEEP:-sleep}" "$1"; }

# http_get <url> <body-file>: sets HTTP_CODE; retries once on 429.
http_get() {
  local url="$1" body="$2" tries=0 ra secs
  while :; do
    HTTP_CODE="$(printf 'user = "%s"\n' "$USERCFG" | curl -sS -K - -H 'Accept: application/json' \
      --connect-timeout 10 --max-time 60 -o "$body" -D "$W/headers" -w '%{http_code}' "$url" 2>/dev/null)" || HTTP_CODE=000
    if [ "$HTTP_CODE" = 429 ] && [ "$tries" -eq 0 ]; then
      tries=1
      ra="$(tr -d '\r' < "$W/headers" 2>/dev/null | sed -n -E 's/^[Rr]etry-[Aa]fter:[[:space:]]*([^[:space:]]*).*$/\1/p' | tail -n 1)"
      case "$ra" in ''|*[!0-9]*) secs=5 ;; *) secs="$ra"; [ ${#secs} -gt 3 ] && secs=30; [ "$secs" -gt 30 ] && secs=30 ;; esac
      wait_secs "$secs"
      continue
    fi
    return 0
  done
}

# check_http <what>: exit per the HTTP code, or return on 2xx.
check_http() {
  case "$HTTP_CODE" in
    2??) return 0 ;;
    404) squad_emit REASON not-found; squad_fail 10 "$1 not found (HTTP 404)" ;;
    401) fail20 unauthorized "$1: Jira rejected the credentials (HTTP 401)" ;;
    403) fail20 forbidden "$1: access denied (HTTP 403)" ;;
    429) fail20 rate-limited "$1: still rate limited after one retry (HTTP 429)" ;;
    5??) fail20 server-error "$1: Jira server error (HTTP $HTTP_CODE)" ;;
    000) fail20 network "$1: could not reach $SITE" ;;
    *)   fail20 http-error "$1: unexpected HTTP $HTTP_CODE" ;;
  esac
}

FIELDS="summary,description,comment,subtasks,issuelinks,status,labels,reporter,assignee"
IDS="$(printf '%s' "$CUSTOM" | jq -r 'keys_unsorted | map(select(test("^[A-Za-z0-9_]+$"))) | join(",")' 2>/dev/null)"
[ -n "$IDS" ] && FIELDS="$FIELDS,$IDS"

http_get "$SITE/rest/api/3/issue/$KEY?fields=$FIELDS" "$W/issue.json"
check_http "ticket $KEY"
jq -e 'type == "object"' "$W/issue.json" >/dev/null 2>&1 || fail20 bad-response "read-ticket: Jira returned unreadable JSON"

# Comments: every page, until startAt reaches total or a page is empty.
PAGES=""; START=0; N=0
while :; do
  PF="$W/comments-$N.json"
  http_get "$SITE/rest/api/3/issue/$KEY/comment?startAt=$START" "$PF"
  check_http "comments of $KEY"
  jq -e '(.comments | type) == "array"' "$PF" >/dev/null 2>&1 || fail20 bad-response "read-ticket: Jira returned unreadable comments"
  PAGES="$PAGES $PF"
  COUNT="$(jq -r '.comments | length' "$PF")"; TOTAL="$(jq -r '.total // 0' "$PF")"
  START=$((START + COUNT)); N=$((N + 1))
  [ "$COUNT" -gt 0 ] && [ "$START" -lt "$TOTAL" ] || break
  [ "$N" -lt 1000 ] || break
done

printf '%s' "$CUSTOM" > "$W/custom.json"
# shellcheck disable=SC2086
python3 "$SQUAD_HOOKS_DIR/trackers/jira/adf.py" map "$W/issue.json" "$SITE" "$W/custom.json" $PAGES > "$OUT" 2>"$W/maperr" \
  || fail20 map-failed "could not map the ticket: $(head -n 1 "$W/maperr")"
exit 0
