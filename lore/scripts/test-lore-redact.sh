#!/usr/bin/env bash
# Tests redaction and caps at `lore fold` (#425): line cap, per-source cap,
# local-only names, one fixture per redaction pattern, #401 derived outputs.
# Plain bash 3.2; fixture vaults only.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-redact TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2] in [$3])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off
LORE="$REPO_ROOT/lore/hooks/lore"

mkvault() {
  mkdir -p "$1/projects/p" "$1/projects/secret-client"
  git -C "$1" init -q
  git -C "$1" config user.name t; git -C "$1" config user.email t@t
  printf '# Status\n\n## Last checkpoint\n\n## Context refs\n- x\n' > "$1/projects/p/status.md"
  printf '# Status\n\n## Last checkpoint\n' > "$1/projects/secret-client/status.md"
  printf 'projects/secret-client/\n' >> "$1/.git/info/exclude"
  echo seed > "$1/seed.md"; git -C "$1" add -A; git -C "$1" commit -qm init
}
ev() { SECOND_BRAIN_PATH="$V" bash "$LORE" event "$@"; }
fold() { SECOND_BRAIN_PATH="$V" bash "$LORE" fold "$@"; }
LOG() { cat "$V/projects/p/.lore/session.log" 2>/dev/null; }

# --- 300-character cap ---
V="$TMP/v1"; mkvault "$V"
long="$(printf 'a%.0s' $(seq 1 500))"
ev --project p --source s --kind progress --line "$long" >/dev/null
fold >/dev/null 2>&1
got="$(cat "$V/projects/p/.lore/progress.txt")"
check "500-char line committed as 300" 300 "${#got}"
has "truncation marker present" "[truncated]" "$got"

# --- per-source cap ---
V="$TMP/v2"; mkvault "$V"
for i in $(seq 1 25); do ev --project p --source noisy --kind log --line "n$i" >/dev/null; done
ev --project p --source quiet --kind log --line "q1" >/dev/null
out="$(fold 2>&1)"
has "CAPPED=5" "CAPPED=5" "$out"
check "20 noisy lines applied" 20 "$(LOG | grep -c '\[noisy\]')"
has "newest kept" "n25" "$(LOG)"
check "oldest dropped" 0 "$(LOG | grep -c "\] n[1-5]$")"
has "other source untouched" "q1" "$(LOG)"

# --- local-only names ---
V="$TMP/v3"; mkvault "$V"
ev --project p --source s --kind log --line "worked on secret-client billing" >/dev/null
fold >/dev/null 2>&1
has "name replaced by client-project" "worked on client-project billing" "$(LOG)"
hasnt "name absent from the log" "secret-client" "$(LOG)"
check "name absent from tracked history" 0 "$(git -C "$V" log -p | grep -c 'secret-client billing')"

# --- one fixture per pattern ---
V="$TMP/v4"; mkvault "$V"
samples=(
  "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
  "github_pat_11ABCDEFG0123456789_abcdefghijklmn"
  "sk-ant-api03-abcdefghijklmnop0123"
  "AKIAABCDEFGHIJKLMNOP"
  "Bearer abcdef0123456789xyz"
  "password=hunter2hunter2"
  "token=zzzzzzzz1234"
  "-----BEGIN RSA PRIVATE KEY-----"
  "-----BEGIN PRIVATE KEY-----"
)
for s in "${samples[@]}"; do ev --project p --source s --kind log --line "found $s here" >/dev/null; done
out="$(fold 2>&1)"
has "REDACTED counts every sample" "REDACTED=${#samples[@]}" "$out"
for s in "${samples[@]}"; do
  case "$(LOG)" in *"$s"*) bad "unmasked: $s" ;; *) ok "masked: ${s:0:14}" ;; esac
done
check "events still committed" "${#samples[@]}" "$(LOG | grep -c '\[REDACTED\]')"
V="$TMP/v5"; mkvault "$V"
ev --project p --source s --kind log --line "nothing secret, just tokens counted" >/dev/null
out="$(fold 2>&1)"
has "clean line: REDACTED=0" "REDACTED=0" "$out"

# --- #401: INDEX, stats, promotion carry no local-only name ---
V="$TMP/v6"; mkvault "$V"
printf '# Index\n\n| Project | Status | Updated | Link |\n|---|---|---|---|\n' > "$V/INDEX.md"
R="$TMP/r6"; mkdir -p "$R/secret-client"; git -C "$R/secret-client" init -q
printf '{"projects":{"%s":"secret-client"}}\n' "$(cd "$R/secret-client" && pwd -P)" > "$V/lore-config.json"
printf 'Last updated: 2026-11-01\n' >> "$V/projects/secret-client/status.md"
(cd "$R/secret-client" && SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-checkpoint.sh" >/dev/null 2>&1 </dev/null)
hasnt "INDEX.md has no local-only name" "secret-client" "$(cat "$V/INDEX.md")"
PROJ="$TMP/claude-projects/-x"; mkdir -p "$PROJ"
printf '{"type":"user","cwd":"%s","sessionId":"s1","timestamp":"2026-11-01T10:00:00Z","message":{"role":"user","content":"hi"}}\n' "$(cd "$R/secret-client" && pwd -P)" > "$PROJ/s1.jsonl"
printf '{"type":"assistant","cwd":"%s","sessionId":"s1","timestamp":"2026-11-01T10:00:01Z","message":{"id":"m1","model":"claude-sonnet-5-5","role":"assistant","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":10,"output_tokens":5}}}\n' "$(cd "$R/secret-client" && pwd -P)" >> "$PROJ/s1.jsonl"
SENV=(env -i HOME="$TMP/h" PATH="$PATH" TMPDIR="$TMP" SECOND_BRAIN_PATH="$V" CLAUDE_PROJECTS_DIR="$TMP/claude-projects")
"${SENV[@]}" python3 -I "$REPO_ROOT/claude/hooks/squad-stats.py" collect >/dev/null 2>&1
st="$("${SENV[@]}" python3 -I "$REPO_ROOT/claude/hooks/squad-stats.py" report --days 400 2>&1)"
rep="$(cat "$V"/squad-stats/reports/*.md 2>/dev/null)"
has "report shows the project as local" "local" "$rep"
hasnt "stats stdout has no local-only name" "secret-client" "$st"
hasnt "stats report has no local-only name" "secret-client" "$rep"
rows="$(cat "$V"/squad-stats/*.tsv 2>/dev/null)"
has "store rows carry the public name" "s1	local" "$rows"
hasnt "stored stats rows have no local-only name" "secret-client" "$rows"

# --- #865: every writer, the commit guard and lore check -------------------------
export LORE_NO_POST_PUSH=1 SQUAD_NOW=""
# mkcl <dir>: vault with shared project p and local-only secret-client, terms in the local
# config (clients + redact), and a checkout mapped to each project ($R/p, $R/secret-client).
mkcl() {
  mkvault "$1"; R="$1.repos"; mkdir -p "$R/p" "$R/secret-client"
  git -C "$R/p" init -q; git -C "$R/secret-client" init -q
  printf '{"projects":{"%s":"p"}}\n' "$(cd "$R/p" && pwd -P)" > "$1/lore-config.json"
  printf '{"projects":{"%s":"secret-client"},"clients":["acme-shop"],"redact":["Acme Company","acme","a.b & c/d","  ",""]}\n' "$(cd "$R/secret-client" && pwd -P)" > "$1/lore-config.local.json"
  printf 'lore-config.local.json\n' >> "$1/.git/info/exclude"
  printf '# Status — p\n\n## Goal\nShip.\n\n## Done\n—\n\n## Next\nACTION: Do the thing\nCONTEXT: none\n\n## Blocked\n—\n\n## Last checkpoint\n\n## Context refs\n—\n' > "$1/projects/p/status.md"
  git -C "$1" add -A; git -C "$1" commit -qm "add config"
}
inp() { (cd "$R/p" && SECOND_BRAIN_PATH="$V" "$@"); }
TERMS_RE='acme-shop|acme company|secret-client'
# leaked: added lines and messages of the history since the fixture that hold a term.
leaked() { git -C "$V" log -p --format=%B "$BASE..HEAD" 2>/dev/null | grep -v '^-' | grep -ciE "$TERMS_RE|(^|[^a-z])acme([^a-z]|\$)"; }
start() { BASE="$(git -C "$V" rev-parse HEAD)"; }

# checkpoint --result: client name (any case) and an alias
V="$TMP/w1"; mkcl "$V"; start
inp bash "$LORE" checkpoint --result "Do the thing" "ACME-Shop and Acme company done, see acme" >/dev/null 2>&1
check "--result exit" 0 $?
has "--result writes the token" "client-project and client-project done, see client-project" "$(cat "$V/projects/p/status.md")"
check "--result committed" 1 "$(git -C "$V" rev-list --count "$BASE..HEAD")"
check "--result commit holds no term" 0 "$(leaked)"

# decide and --supersedes
V="$TMP/w2"; mkcl "$V"; start
out="$(inp bash "$LORE" decide "Billing for Acme Company: acme-shop pays monthly" 2>&1)"
hasnt "decide output has no term" "Acme" "$out"
has "decide writes the token" "Billing for client-project" "$(cat "$V/projects/p/decisions.md")"
inp bash "$LORE" decide "Yearly: ACME pays yearly" --supersedes "$(date +%Y-%m-%d) Billing for Acme Company" >/dev/null 2>&1
check "--supersedes exit" 0 $?
has "--supersedes marker redacted" "Billing for client-project" "$(grep '^Supersedes:' "$V/projects/p/decisions.md")"
check "decide commits hold no term" 0 "$(leaked)"

# notes: the proposed description is redacted before anyone copies it into a note
V="$TMP/w3"; mkcl "$V"; start
printf -- '---\ntitle: n\ntype: note\n---\n\nThe acme-shop rollout plan.\n' > "$V/projects/p/plan.md"
out="$(inp bash "$LORE" notes --propose p 2>&1)"
has "notes proposal holds the token" "The client-project rollout plan." "$out"
hasnt "notes proposal holds no term" "acme" "$out"

# status seed
bash "$REPO_ROOT/lore/hooks/lore-status-seed.sh" --vault "$V" --project fresh --goal "Sell to Acme Company" >/dev/null 2>&1
has "seeded goal redacted" "Sell to client-project" "$(cat "$V/projects/fresh/status.md")"

# status rebuild: the model's text is redacted
V="$TMP/w4"; mkcl "$V"; start
mkdir -p "$TMP/bin"
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '# Status — p\n\n## Goal\nShip for acme-shop.\n\n## Done\n- Met Acme Company.\n\n## Next\nACTION: Do the thing\nCONTEXT: none\n\n## Blocked\n—\n\n## Last checkpoint\n\n## Context refs\n—\n'
STUB
chmod +x "$TMP/bin/claude"
git -C "$R/p" -c user.name=t -c user.email=t@t commit -q --allow-empty -m work
(cd "$R/p" && printf '{"cwd":"%s","session_id":"s9"}' "$PWD" | PATH="$TMP/bin:$PATH" SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-checkpoint.sh" >/dev/null 2>&1)
has "rebuild writes the token" "Ship for client-project." "$(cat "$V/projects/p/status.md")"
check "rebuild commits hold no term" 0 "$(leaked)"

# index.md: the Next section copies ACTION text
V="$TMP/w5"; mkcl "$V"
printf '# Index\n' > "$V/index.md"
sed -i.bak 's/Do the thing/Call Acme Company about the invoice/' "$V/projects/p/status.md"; rm "$V/projects/p/status.md.bak"
(. "$REPO_ROOT/lore/hooks/lore-common.sh"; . "$REPO_ROOT/lore/hooks/lore-next.sh"; index_set_next "$V/index.md" "$V" >/dev/null)
has "index Next holds the token" "Call client-project about the invoice" "$(cat "$V/index.md")"
hasnt "index holds no term" "Acme" "$(cat "$V/index.md")"

# progress append, and the fold
V="$TMP/w6"; mkcl "$V"
inp bash "$LORE" progress append --issue 7 --line "branch feat/acme-shop-billing" >/dev/null 2>&1
has "progress redacted inside a branch name" "feat/client-project-billing" "$(cat "$V/projects/p/.lore/progress.txt")"
ev --project p --source s --kind log --line "word acmeology, a.b & c/d, AcMe." >/dev/null
fold >/dev/null 2>&1
has "boundaries, literal punctuation and case" "word acmeology, client-project, client-project." "$(LOG)"
ev --project secret-client --source s --kind log --line "secret-client and acme-shop" >/dev/null
fold --project secret-client >/dev/null 2>&1
has "local-only project: fold unredacted" "secret-client and acme-shop" "$(cat "$V/projects/secret-client/.lore/session.log")"
(cd "$R/secret-client" && SECOND_BRAIN_PATH="$V" bash "$LORE" decide "Acme: acme-shop only" >/dev/null 2>&1)
has "local-only project: decide unredacted" "acme-shop only" "$(cat "$V/projects/secret-client/decisions.md")"

# commit guard, direct mode
V="$TMP/w7"; mkcl "$V"; start
printf 'fine\nwe met Acme Company\n' > "$V/projects/p/note.md"
idx="$(git -C "$V" diff --cached --name-only)"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/note.md 2>&1)"
check "guard exit" 10 $?
has "guard names file and line" "REDACT_BLOCKED=projects/p/note.md:2" "$out"
hasnt "guard message has no term" "cme" "$out"
check "guard: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"
check "guard: index as before" "$idx" "$(git -C "$V" diff --cached --name-only)"
has "guard: file kept" "we met Acme Company" "$(cat "$V/projects/p/note.md")"
echo ok > "$V/projects/p/acme-shop.md"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/acme-shop.md 2>&1)"
check "guard refuses a new path holding a term" 10 $?
has "guard prints that path redacted" "REDACT_BLOCKED=projects/p/client-project.md:0" "$out"
echo clean > "$V/projects/p/ok.md"
SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --message "[lore] acme-shop notes" --paths projects/p/ok.md >/dev/null 2>&1
check "commit message redacted" "[lore] client-project notes" "$(git -C "$V" log -1 --format=%s)"
# A leak already in history can be removed.
printf 'fine\nacme-shop\n' > "$V/projects/p/old.md"; git -C "$V" add projects/p/old.md; git -C "$V" commit -qm old
echo fine > "$V/projects/p/old.md"
SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/old.md >/dev/null 2>&1
check "removing a term is committed" 0 $?

# A local-only project with only status.md ignored: its own folder is still committed.
printf 'projects/half/status.md\n' >> "$V/.git/info/exclude"; mkdir -p "$V/projects/half/.lore"
echo "half and acme-shop" > "$V/projects/half/.lore/progress.txt"; printf '# s\n' > "$V/projects/half/status.md"
SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project half --paths projects/half/.lore/progress.txt >/dev/null 2>&1
check "own folder of a local-only project passes the guard" 0 $?

# fold: a refused commit keeps the files and the claimed batch
V="$TMP/w8"; mkcl "$V"; start
mkdir -p "$V/projects/p/.lore"; echo "acme-shop by hand" > "$V/projects/p/.lore/progress.txt"
ev --project p --source s --kind log --line kept >/dev/null
out="$(fold 2>&1)"
check "fold reports the refusal" 20 $?
hasnt "fold output has no term" "acme" "$out"
check "fold: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"
has "fold: event applied once, kept on disk" "kept" "$(LOG)"
echo "clean" > "$V/projects/p/.lore/progress.txt"
fold >/dev/null 2>&1
check "next fold commits, no replay" 1 "$(git -C "$V" show HEAD:projects/p/.lore/session.log | grep -c kept)"

# commit guard, PR mode: the checkout's pending change is neither moved nor committed
V="$TMP/w9"; mkcl "$V"
printf '{"vault_main":"pr"}\n' > "$V/lore-config.json"; git -C "$V" commit -qam pr; git -C "$V" branch -M main; start
echo "acme-shop" > "$V/projects/p/note.md"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/note.md 2>&1)"
check "PR mode guard exit" 10 $?
check "PR mode: file stays in the checkout" "acme-shop" "$(cat "$V/projects/p/note.md")"
check "PR mode: no worktree made" "" "$(ls "$V/.claude/worktrees" 2>/dev/null)"
rm "$V/projects/p/note.md"
wt="$(SECOND_BRAIN_PATH="$V" bash "$LORE" root --vault "$V" --project p 2>/dev/null | sed -n 's/^ROOT=//p')"
echo "acme-shop" > "$wt/projects/p/note.md"
SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/note.md >/dev/null 2>&1
check "PR mode: worktree change refused" 10 $?
check "PR mode: worktree file kept, unstaged" "?? projects/p/note.md" "$(git -C "$wt" status --porcelain)"

# lore check
V="$TMP/w10"; mkcl "$V"
chk() { SECOND_BRAIN_PATH="$V" bash "$LORE" check --vault "$V" --all 2>&1; }
hasnt "check quiet on a clean vault" "REDACT_LEAK" "$(chk)"
printf 'a\nACME-SHOP, acmeology\n' > "$V/projects/p/leak.md"; echo x > "$V/projects/p/acme-shop.md"
git -C "$V" add -A; git -C "$V" commit -qm leak
out="$(chk)"
has "check names file and line" "REDACT_LEAK=projects/p/leak.md:2" "$out"
has "check names a path redacted" "REDACT_LEAK=projects/p/client-project.md:0" "$out"
hasnt "check output has no client term" "acme" "$(printf '%s' "$out" | grep REDACT)"

# config: tracked redact ignored with a warning; invalid or missing local config
V="$TMP/w11"; mkcl "$V"; rm "$V/lore-config.local.json"
printf '{"redact":["zebra"],"clients":["yak"]}\n' > "$V/lore-config.json"
ev --project p --source s --kind log --line "zebra yak secret-client" >/dev/null
out="$(fold 2>&1)"
has "tracked redact warns" "\`redact\` in lore-config.json is ignored" "$out"
has "tracked terms not applied, folder names are" "zebra yak client-project" "$(LOG)"
echo '{broken' > "$V/lore-config.local.json"
ev --project p --source s --kind log --line "acme and secret-client" >/dev/null
out="$(fold 2>&1)"
check "invalid local config: fold still works" 0 $?
has "invalid local config warns" "not valid JSON" "$out"
has "invalid local config: folder names only" "acme and client-project" "$(LOG)"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
