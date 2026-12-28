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
# A worktree that cannot be listed up front is still checked before its commit.
(. "$REPO_ROOT/lore/hooks/lore-common.sh"; lore_vault_wt_existing() { return 1; }; lore_vault_wt() { printf '%s' "$wt"; }
  lore_vault_commit "$V" p "[lore] x" projects/p/note.md) >/dev/null 2>&1
check "PR mode: unlisted worktree refused" 10 $?
check "PR mode: unlisted worktree not committed" "?? projects/p/note.md" "$(git -C "$wt" status --porcelain)"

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

# --- #865: a tracked client project keeps its structure --------------------------
# mktc <dir>: mkcl plus the tracked project acme-shop, itself a client, mapped by `lore map`.
mktc() {
  mkcl "$1"; V="$1"; A="$R/acme-shop"; mkdir -p "$A" "$V/projects/acme-shop"; git -C "$A" init -q
  printf '# Status — acme-shop\n\n## Goal\nShip.\n\n## Done\n—\n\n## Next\nACTION: x\n\n## Blocked\n—\n\n## Last checkpoint\n\n## Context refs\n- [d](/projects/acme-shop/decisions.md)\n' > "$V/projects/acme-shop/status.md"
  printf '# Index\n\n## Active project\nName: p\nStatus: [p](/projects/p/status.md)\n\n## Projects\n\n| Project | Status | Updated |\n|---|---|---|\n| [p](/projects/p/status.md) | active | 2026-01-01 |\n' > "$V/index.md"
  SECOND_BRAIN_PATH="$V" bash "$LORE" stamp --file "$V/projects/acme-shop/status.md" --context headless >/dev/null 2>&1
  git -C "$V" add -A; git -C "$V" commit -qm tracked-client
}
ac() { (cd "$A" && SECOND_BRAIN_PATH="$V" "$@"); }

V="$TMP/t1"; mktc "$V"; start
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" map --root "$A" --name acme-shop --adopt 2>&1)"
check "tracked client: map exit" 0 $?
has "tracked client: mapping committed" '"acme-shop"' "$(git -C "$V" show HEAD:lore-config.json)"
ev --project acme-shop --source s --kind log --line "ordinary work" >/dev/null
out="$(fold --project acme-shop 2>&1)"
check "tracked client: first fold" 0 $?
has "tracked client: fold committed" "ordinary work" "$(git -C "$V" show HEAD:projects/acme-shop/.lore/session.log)"
ac bash "$LORE" decide "Billing: monthly for acme-shop" >/dev/null 2>&1
check "tracked client: decide" 0 $?
ac bash "$LORE" decide "Yearly: yearly now" --supersedes "$(date +%Y-%m-%d) Billing" >/dev/null 2>&1
check "tracked client: supersede and archive" 0 $?
has "tracked client: entry archived" "Billing" "$(git -C "$V" show HEAD:projects/acme-shop/decisions-archive.md)"
has "tracked client: identity key kept" "x-lore-project: acme-shop" "$(cat "$V/projects/acme-shop/decisions.md")"
has "tracked client: own name kept" "monthly for acme-shop" "$(cat "$V/projects/acme-shop/decisions-archive.md")"
check "tracked client: nothing left uncommitted" "" "$(git -C "$V" status --porcelain -- projects)"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" check --vault "$V" --all --fix 2>&1)"
check "tracked client: check --fix" 0 $?
has "tracked client: index row committed" "| [acme-shop](/projects/acme-shop/status.md) |" "$(git -C "$V" show HEAD:index.md)"
hasnt "tracked client: check reports no leak" "REDACT_LEAK" "$(SECOND_BRAIN_PATH="$V" bash "$LORE" check --vault "$V" --all 2>&1)"
# SessionEnd updates the row and the Active project section.
git -C "$A" -c user.name=t -c user.email=t@t commit -q --allow-empty -m work
(cd "$A" && printf '{"cwd":"%s","session_id":"s2"}' "$PWD" | PATH="$TMP/bin:$PATH" SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-checkpoint.sh" >/dev/null 2>&1)
has "tracked client: active project committed" "Name: acme-shop" "$(git -C "$V" show HEAD:index.md)"
# Elsewhere: a link to it stays, free text is redacted or refused, an alias is never exempt.
inp bash "$LORE" decide "Link: see [d](/projects/acme-shop/decisions.md), acme-shop pays" >/dev/null 2>&1
has "other project: link kept, text redacted" "see [d](/projects/acme-shop/decisions.md), client-project pays" "$(git -C "$V" show HEAD:projects/p/decisions.md)"
printf 'about acme-shop\n' > "$V/projects/p/free.md"
printf 'Acme Company here\n' > "$V/projects/acme-shop/alias.md"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/free.md projects/acme-shop/alias.md 2>&1)"
has "free text elsewhere refused" "REDACT_BLOCKED=projects/p/free.md:1" "$out"
has "alias in the own folder refused" "REDACT_BLOCKED=projects/acme-shop/alias.md:1" "$out"
# A local-only project gets no exemption outside its folder.
printf '[x](/projects/secret-client/status.md)\n' > "$V/projects/p/free.md"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/free.md 2>&1)"
check "local-only link elsewhere refused" 10 $?

printf '{"clients":["yak-co"]}\n' > "$V/lore-config.local.json"; mkdir -p "$R/yak-co"; git -C "$R/yak-co" init -q
SECOND_BRAIN_PATH="$V" bash "$LORE" map --root "$R/yak-co" --name yak-co >/dev/null 2>&1
check "new client project: map exit" 0 $?
has "new client project: mapping committed" '"yak-co"' "$(git -C "$V" show HEAD:lore-config.json)"

# --- #865: old content is never rewritten ----------------------------------------
V="$TMP/o1"; mkcl "$V"
old='see [x](/notes/acme-shop.md) and https://github.com/me/acme-shop'
printf -- '---\nx-lore-project: p\n---\n\n# Decisions — p\n\n## [2026-01-01] Billing for Acme Company\nacme-shop pays monthly\n\n## [2026-01-02] Links\n%s\n' "$old" > "$V/projects/p/decisions.md"
git -C "$V" add -A; git -C "$V" commit -qm old; start
inp bash "$LORE" decide "C: d" >/dev/null 2>&1
check "old lines: unrelated decide" 0 $?
has "old lines: link and URL byte for byte" "$old" "$(git -C "$V" show HEAD:projects/p/decisions.md)"
has "old lines: heading untouched" "Billing for Acme Company" "$(cat "$V/projects/p/decisions.md")"
inp bash "$LORE" decide "Yearly: yearly" --supersedes "2026-01-01 Billing for Acme Company" >/dev/null 2>&1
check "old lines: supersede an entry that holds a term" 0 $?
has "old lines: entry moved as it was" "acme-shop pays monthly" "$(git -C "$V" show HEAD:projects/p/decisions-archive.md)"
has "old lines: marker names it as written" "[[2026-01-01] Billing for Acme Company](/projects/p/decisions-archive.md#" "$(git -C "$V" show HEAD:projects/p/decisions.md)"
check "old lines: nothing left uncommitted" "" "$(git -C "$V" status --porcelain)"
# A removed line excuses one added copy in the same folder, not a second one nor another folder.
printf 'acme-shop\nx\n' > "$V/projects/p/m.md"; git -C "$V" add -A; git -C "$V" commit -qm m
printf 'x\nacme-shop\nacme-shop\n' > "$V/projects/p/m.md"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/m.md 2>&1)"
check "a second copy is refused" 10 $?
echo x > "$V/projects/p/m.md"; mkdir -p "$V/projects/q"; echo acme-shop > "$V/projects/q/m.md"
out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/m.md projects/q/m.md 2>&1)"
check "a move to another folder is refused" 10 $?

# Rebuild: lines of the old file, link targets and URLs stay.
V="$TMP/o2"; mkcl "$V"
sed -i.bak 's#^—$#- [r](/notes/acme-shop.md)#; s/Do the thing/Call Acme Company/' "$V/projects/p/status.md"; rm "$V/projects/p/status.md.bak"
git -C "$V" commit -qam old
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '# Status — p\n\n## Goal\nShip for acme-shop, see [n](/notes/acme-shop.md) at https://x.test/acme.\n\n## Done\n—\n\n## Next\nACTION: Call Acme Company\nCONTEXT: none\n\n## Blocked\n—\n\n## Last checkpoint\n\n## Context refs\n—\n'
STUB
git -C "$R/p" -c user.name=t -c user.email=t@t commit -q --allow-empty -m work
(cd "$R/p" && printf '{"cwd":"%s","session_id":"s9"}' "$PWD" | PATH="$TMP/bin:$PATH" SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-checkpoint.sh" >/dev/null 2>&1)
st="$(cat "$V/projects/p/status.md")"
has "rebuild: model text redacted, links kept" "Ship for client-project, see [n](/notes/acme-shop.md) at https://x.test/client-project." "$st"
has "rebuild: copied ACTION byte for byte" "ACTION: Call Acme Company" "$st"
check "rebuild: committed" "" "$(git -C "$V" status --porcelain -- projects/p/status.md)"
# --result: the match finds an old line holding the name, or a redacted one (n3).
inp bash "$LORE" checkpoint --result "Call Acme Company" "done" >/dev/null 2>&1
check "--result matches an old line as written" 0 $?
sed -i.bak 's/Call Acme Company/Call client-project/' "$V/projects/p/status.md"; rm "$V/projects/p/status.md.bak"
inp bash "$LORE" checkpoint --result "Call Acme Company" "again" >/dev/null 2>&1
check "--result matches a redacted line" 0 $?

# --- #865: the guard fails closed --------------------------------------------------
V="$TMP/f1"; mkcl "$V"; start
echo "acme here" > "$V/projects/p/n.md"
shim() { mkdir -p "$TMP/shim-$1"; printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = "%s" ] && exit 2; done\nexec "%s" "$@"\n' "$2" "$(command -v "$1")" > "$TMP/shim-$1/$1"; chmod +x "$TMP/shim-$1/$1"; }
for s in git:diff git:add awk:mode=diff awk:mode=paths; do
  shim "${s%:*}" "${s#*:}"
  out="$(PATH="$TMP/shim-${s%:*}:$PATH" SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/n.md 2>&1)"
  check "failing $s: commit refused" 10 $?
  check "failing $s: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"
  check "failing $s: index as before" "?? projects/p/n.md" "$(git -C "$V" status --porcelain)"
done

# A git error on check-ignore is not "no local-only project": the folder name alone must be caught.
V="$TMP/f2"; mkcl "$V"; start
echo "secret-client here" > "$V/projects/p/n.md"
shim git check-ignore
out="$(PATH="$TMP/shim-git:$PATH" SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/n.md 2>&1)"
check "failing check-ignore: commit refused" 10 $?
has "failing check-ignore: reason" "cannot tell which projects are local-only" "$out"
check "failing check-ignore: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"
# `check-ignore -q` alone (lore_local_only) failing reads as "not local-only": writers still redact.
shim git -q
printf '#!/bin/sh\ncase "$*" in *"check-ignore -q"*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/shim-git/git"
got="$(PATH="$TMP/shim-git:$PATH"; . "$REPO_ROOT/lore/hooks/lore-common.sh"; lore_redact_text "$V" secret-client "acme")"
check "failing check-ignore -q: redacted" "client-project" "$got"
# The commit message has no guard: a failed matcher refuses the commit.
echo fine > "$V/projects/p/n.md"
shim awk mode=redact
out="$(PATH="$TMP/shim-awk:$PATH" SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --message "[lore] acme" --paths projects/p/n.md 2>&1)"
check "failing message redaction: commit refused" 10 $?
check "failing message redaction: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"
# From a session worktree, a git that cannot name the vault checkout is not "no terms".
git -C "$V" worktree add -q "$TMP/f2-wt" -b side
shim git --git-common-dir
(PATH="$TMP/shim-git:$PATH"; . "$REPO_ROOT/lore/hooks/lore-common.sh"; lore_redact_terms "$TMP/f2-wt") >/dev/null 2>&1
check "failing git-common-dir: no term set" 1 $?

# A jq that fails is not "no configured terms" (a file that is not JSON only warns).
printf '#!/bin/sh\ncase "$*" in *\047"clients"\047*) exit 2 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$TMP/shim-git/jq"; chmod +x "$TMP/shim-git/jq"; rm "$TMP/shim-git/git"
echo "acme here" > "$V/projects/p/n.md"
out="$(PATH="$TMP/shim-git:$PATH" SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/n.md 2>&1)"
check "failing jq: commit refused" 10 $?
check "failing jq: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"

# --- #865: only references HEAD holds are exempt ------------------------------------
V="$TMP/a1"; mkcl "$V"
printf '# Decisions — p\n\n## [2026-01-01] Billing for Acme Company\nmonthly\n' > "$V/projects/p/decisions.md"
git -C "$V" add -A; git -C "$V" commit -qm old; start
dc() { SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/decisions.md 2>&1; }
for line in '<a id="d-2026-01-02-acme-pricing"></a>' 'see [x](/projects/p/decisions.md#d-2026-01-02-acme-pricing)' \
  'see decisions-archive.md#d-2026-01-01-acme'; do
  git -C "$V" checkout -q HEAD -- projects/p/decisions.md; printf '%s\n' "$line" >> "$V/projects/p/decisions.md"
  out="$(dc)"
  check "new reference refused: $line" 10 $?
done
check "new references: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"
id=d-2026-01-01-billing-for-acme-company
printf '# Decisions — p\n\n## [2026-01-01] Billing for Acme Company\n<a id="%s"></a>\nmonthly\n\nsee [b](/projects/p/decisions.md#%s)\n' "$id" "$id" > "$V/projects/p/decisions.md"
dc >/dev/null
check "anchor lint adds to an entry on HEAD, and its link, pass" 0 $?
check "anchor committed" 1 "$(git -C "$V" show HEAD:projects/p/decisions.md | grep -c "<a id=\"$id\"")"
# A URL or wiki link that only starts like one on HEAD is new.
printf 'https://x.test/acmeology [[acmeology]]\n' > "$V/projects/p/l.md"; git -C "$V" add -A; git -C "$V" commit -qm l
for line in 'https://x.test/acme' '[[acme]]'; do
  printf 'https://x.test/acmeology [[acmeology]]\n%s\n' "$line" > "$V/projects/p/l.md"
  out="$(SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/l.md 2>&1)"
  check "prefix of a held link refused: $line" 10 $?
done

# --- #865: a refusal is visible, a bad config warns ----------------------------------
V="$TMP/n1"; mkcl "$V"
echo "acme here" > "$V/projects/p/n.md"
SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" --project p --paths projects/p/n.md >/dev/null 2>&1
orient() { (cd "$R/p" && printf '{"cwd":"%s","session_id":"o%s","source":"startup"}' "$PWD" "$1" | env -u SQUAD_PROJECT_ROOT SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-orient.sh" 2>/dev/null); }
out="$(orient 1)"
has "next session names the refusal" "A vault commit was refused" "$out"
has "and the file" "projects/p/n.md:1" "$out"
hasnt "refusal line has no term" "acme here" "$out"
hasnt "shown once" "A vault commit was refused" "$(orient 2)"
chk() { SECOND_BRAIN_PATH="$V" bash "$LORE" check --vault "$V" --all 2>&1; }
hasnt "usable config: nothing unchecked" "REDACT_UNCHECKED" "$(chk)"
for c in '{"clients":{"a":"yak"}}|`clients`' '{"redact":5}|`redact`' '["yak"]|not a JSON object' '{broken|not valid JSON'; do
  printf '%s\n' "${c%|*}" > "$V/lore-config.local.json"
  has "check: ${c#*|}" "REDACT_UNCHECKED=" "$(chk | grep REDACT_UNCHECKED)"
  ev --project p --source s --kind log --line x >/dev/null
  has "fold warns: ${c#*|}" "${c#*|}" "$(fold 2>&1)"
done

# --- #865 with #872, #922 and #810: every commit path passes the guard -------------
export HOME="$TMP/home" XDG_DATA_HOME="$TMP/xdg" XDG_CONFIG_HOME="$TMP/xdg-config"
mkdir -p "$HOME" "$XDG_DATA_HOME/lore/root-files.d"
printf 'events.tsv more.tsv\n' > "$XDG_DATA_HOME/lore/root-files.d/test-plugin"
# mkpr <dir>: mkcl in PR mode, with tracked root files and an origin.
mkpr() {
  V="$1"; mkcl "$V"
  printf '{"vault_main":"pr"}\n' > "$V/lore-config.json"; echo base > "$V/events.tsv"; echo base > "$V/more.tsv"
  echo old > "$V/projects/p/gone.md"; git -C "$V" add -A; git -C "$V" commit -qm pr; git -C "$V" branch -M main
  git init -q --bare "$V.origin"; git -C "$V" remote add origin "$V.origin"; git -C "$V" push -q origin main 2>/dev/null
  start
}
cm() { SECOND_BRAIN_PATH="$V" bash "$LORE" commit --vault "$V" "$@" 2>&1; }
rootcm() { cm --vault-level --paths "$@"; }
vwt() { ls -d "$V"/.claude/worktrees/lore-_vault-* 2>/dev/null | head -n 1; }
branchlog() { git -C "$V" log --all -p --format=%B "$BASE..lore/_vault-$(vwt | sed 's/.*lore-_vault-//')" 2>/dev/null; }
flat() { tr '\n' ' ' < "$1" | sed 's/ $//'; }
refused() {  # refused <label> <exit> <output>
  check "$1: exit 10" 10 "$2"
  has "$1: REDACT_BLOCKED" "REDACT_BLOCKED=" "$3"
  hasnt "$1: no COMMIT=none" "COMMIT=none" "$3"
  hasnt "$1: not applied" "OUTCOME=applied" "$3"
}

# Deletions and renames: a new path name can hold a protected name (#872).
mkpr "$TMP/m1"
mv "$V/projects/p/gone.md" "$V/projects/p/acme-shop.md"
out="$(cm --project p --paths projects/p/gone.md projects/p/acme-shop.md)"; refused "rename to a name" $? "$out"
has "rename: line 0 of the path" "REDACT_BLOCKED=projects/p/client-project.md:0" "$out"
check "rename: nothing moved" "old" "$(cat "$V/projects/p/acme-shop.md")"
mv "$V/projects/p/acme-shop.md" "$V/projects/p/gone.md"; rm "$V/projects/p/gone.md"; echo "acme here" > "$V/projects/p/n.md"
out="$(cm --project p --paths projects/p/gone.md projects/p/n.md)"; refused "deletion beside a name" $? "$out"
check "deletion: still only in the checkout" " D projects/p/gone.md" "$(git -C "$V" status --porcelain -- projects/p/gone.md)"

# A path left out (unknown, ignored) does not turn the check off or block a clean commit.
mkpr "$TMP/m2"
echo "acme here" > "$V/projects/p/n.md"
out="$(cm --project p --paths projects/p/missing.md projects/secret-client/status.md projects/p/n.md)"
refused "left-out paths beside a name" $? "$out"
echo clean > "$V/projects/p/n.md"
out="$(cm --project p --paths projects/p/missing.md projects/p/n.md)"
has "left-out path beside a clean one: committed" "OUTCOME=applied" "$out"

# Held root files (#922): the guard judges the snapshot, which is what gets committed.
mkpr "$TMP/m3"
echo "local acme-shop" >> "$V/events.tsv"
out="$(rootcm events.tsv)"; refused "root file" $? "$out"
check "root file: the checkout keeps the line" "base local acme-shop" "$(flat "$V/events.tsv")"
check "root file: nothing held, no worktree" "" "$(ls "$V/.git/lore-aside" "$V/.claude/worktrees" 2>/dev/null)"
# A line written between the first guard and the snapshot.
git -C "$V" checkout -q events.tsv; echo clean-line >> "$V/events.tsv"
mkdir -p "$TMP/late-ln" "$TMP/late-cp"
printf '#!/bin/sh\ncase "$*" in */events.tsv\\ */lore-aside/*) echo "late acme-shop" >> "$1" ;; esac\nexec /bin/ln "$@"\n' > "$TMP/late-ln/ln"
# A line written after the snapshot: before the checkout file is replaced.
printf '#!/bin/sh\ncase "$*" in *.snap\\ */worktrees/*/events.tsv) echo "late acme-shop" >> "$(git -C "${2%%/*}" rev-parse --git-common-dir)/../events.tsv" ;; esac\nexec /bin/cp "$@"\n' > "$TMP/late-cp/cp"
chmod +x "$TMP/late-ln/ln" "$TMP/late-cp/cp"
out="$(PATH="$TMP/late-ln:$PATH" rootcm events.tsv)"; refused "line before the snapshot" $? "$out"
check "line before the snapshot: the checkout keeps every line" "base clean-line late acme-shop" "$(flat "$V/events.tsv")"
check "line before the snapshot: worktree clean" "" "$(git -C "$(vwt)" status --porcelain)"
check "line before the snapshot: nothing committed" "$BASE" "$(git -C "$(vwt)" rev-parse HEAD)"
git -C "$V" checkout -q events.tsv; echo clean-line >> "$V/events.tsv"
out="$(PATH="$TMP/late-cp:$PATH" rootcm events.tsv)"
has "line after the snapshot: the snapshot is committed" "OUTCOME=applied" "$out"
check "line after the snapshot: not in the commit" "base clean-line" "$(git -C "$(vwt)" show HEAD:events.tsv | tr '\n' ' ' | sed 's/ $//')"
has "line after the snapshot: kept in the checkout" "late acme-shop" "$(cat "$V/events.tsv")"
head1="$(git -C "$(vwt)" rev-parse HEAD)"
out="$(rootcm events.tsv)"; refused "line after the snapshot, next commit" $? "$out"
check "next commit: nothing committed" "$head1" "$(git -C "$(vwt)" rev-parse HEAD)"
# A held line not yet back in its file is judged too.
mkpr "$TMP/m4"
mkdir -p "$V/.git/lore-aside/events.tsv"
printf 'base\nheld acme-shop\n' > "$V/.git/lore-aside/events.tsv/1.1"; echo 5 > "$V/.git/lore-aside/events.tsv/1.1.at"
out="$(rootcm events.tsv)"; refused "held line" $? "$out"
check "held line: back in its file, not lost" "base held acme-shop" "$(flat "$V/events.tsv")"
check "held line: nothing committed" 0 "$(git -C "$V" log --all --oneline "$BASE..main" -- events.tsv | grep -c .)"

# The session-start root commit (#922 sets GIT_LITERAL_PATHSPECS, which check-ignore rejects).
orient_err() { (cd "$R/p" && printf '{"cwd":"%s","session_id":"s%s","source":"startup"}' "$PWD" "$1" | env -u SQUAD_PROJECT_ROOT SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/lore-orient.sh" 2>"$V.err" >"$V.out"); cat "$V.err"; }
mkpr "$TMP/m5"
echo clean-line >> "$V/events.tsv"
check "session start, clean root file: no notice" "" "$(orient_err 1)"
check "session start: root file committed" "base clean-line" "$(git -C "$(vwt)" show HEAD:events.tsv | tr '\n' ' ' | sed 's/ $//')"
mkpr "$TMP/m6"
echo "local acme-shop" >> "$V/events.tsv"
for n in 1 2; do
  err="$(orient_err "$n")"
  check "refused root commit, start $n: one stderr line" 1 "$(printf '%s\n' "$err" | grep -c .)"
  has "refused root commit, start $n: reason" "root files not committed: the redaction guard refused them" "$err"
  check "refused root commit, start $n: no term" 0 "$(printf '%s\n' "$err" | grep -ciE "$TERMS_RE")"
  has "refused root commit, start $n: path in the orientation" "events.tsv:2" "$(cat "$V.out")"
done
check "refused root commit: the line stays" "base local acme-shop" "$(flat "$V/events.tsv")"
check "refused root commit: nothing committed" "" "$(ls "$V/.claude/worktrees" 2>/dev/null)"

# check --fix reports a scope the guard refuses as failed (#810).
V="$TMP/m7"; mkcl "$V"
printf -- '---\ntitle: s\ntype: Status\ngenerated: a\ngenerated: b\n---\n# Status\n' > "$V/projects/p/status.md"
git -C "$V" commit -qam dup; start
echo "acme here" >> "$V/projects/p/status.md"
out="$(SECOND_BRAIN_PATH="$V" bash "$REPO_ROOT/lore/hooks/vault-check.sh" check --fix --vault "$V" --project p 2>"$V.err")"; rc=$?
check "check --fix refused: exit 10" 10 "$rc"
has "check --fix refused: scope named" "commit failed for scope p" "$(cat "$V.err")"
has "check --fix refused: REDACT_BLOCKED" "REDACT_BLOCKED=projects/p/status.md" "$(cat "$V.err")"
hasnt "check --fix refused: fix not reported" "FIXED_FRONTMATTER_GENERATED" "$out"
hasnt "check --fix refused: no COMMIT line" "COMMIT=" "$out"
check "check --fix refused: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"

# B6 (#865): the guard judges the index the commit is made from, whatever form names a path.
# Each form runs twice: with a term it is refused and nothing is committed; clean, it is
# committed, which shows the form was resolved at all.
# form <file> <paths argument> [setup: new|tracked|staged|forced|rename]
tree() {
  git -C "$W" reset -q --hard "$B0" && git -C "$W" clean -qfdx -- projects/p
  BASE="$B0"
}
do_commit() {
  case "$mode" in
    direct) cm --project p --paths "$1" ;;
    pr) cm --project p --paths "$1" ;;
    in_wt) (cd "$W" && . "$REPO_ROOT/lore/hooks/lore-common.sh" && eval "$(sed -n '/^commit_in_wt()/,/^}/p' "$LORE")" \
      && commit_in_wt "$W" "[lore] p fold" "$1"; rc=$?; [ "$rc" = 0 ] && [ "$COMMIT_OUTCOME" = applied ] && echo OUTCOME=applied; exit "$rc") 2>&1 ;;
  esac
}
form() {
  local label="$mode, $1" file="$2" arg="$3" setup="${4:-new}" text out rc
  for text in "acme here" "plain text"; do
    tree; mkdir -p "$W/$(dirname "$file")"
    case "$setup" in
      tracked) echo "$text" >> "$W/$file" ;;
      rename) git -C "$W" mv projects/p/old.md "$file"; [ "$text" = "plain text" ] || echo "$text" >> "$W/$file" ;;
      *) printf '%s\n' "$text" > "$W/$file" ;;
    esac
    case "$setup" in
      staged) git -C "$W" --literal-pathspecs add -- "$file" ;;
      forced) git -C "$W" --literal-pathspecs add -f -- "$file" ;;
    esac
    out="$(do_commit "$arg")"; rc=$?
    if [ "$text" = "plain text" ]; then
      has "$label: clean is committed" "OUTCOME=applied" "$out"
      check "$label: the file is in the commit" "$(cat "$W/$file")" "$(git -C "$W" show "HEAD:$file" 2>/dev/null)"
      check "$label: real index level with the commit" "" "$(git -C "$W" status --porcelain -- projects/p)"
    else
      has "$label: term refused" "REDACT_BLOCKED=$file:" "$out"
      check "$label: nothing committed" "$B0" "$(git -C "$W" rev-parse HEAD)"
    fi
  done
}
V="$TMP/b6d"; mkcl "$V"
V2="$TMP/b6p"; mkpr "$V2"
for mode in direct pr in_wt; do
  case "$mode" in
    direct) V="$TMP/b6d"; W="$V" ;;
    *) V="$V2"; W="$(SECOND_BRAIN_PATH="$V" bash "$LORE" root --vault "$V" --project p | sed -n 's/^ROOT=//p')" ;;
  esac
  if [ -z "$(git -C "$W" ls-files projects/p/old.md)" ]; then
    printf 'one\ntwo\nthree\n' > "$W/projects/p/old.md"; echo base > "$W/projects/p/t.md"
    echo '*.log' >> "$(git -C "$W" rev-parse --git-common-dir | sed "s|^\.git$|$W/.git|")/info/exclude"
    git -C "$W" add -- projects/p/old.md projects/p/t.md; git -C "$W" commit -qm forms
  fi
  B0="$(git -C "$W" rev-parse HEAD)"
  # commit_in_wt is only ever given file names (fold), so it skips the pathspec forms.
  if [ "$mode" != in_wt ]; then
    rm -f "$W.link"; ln -s "$W" "$W.link"
    form "absolute" projects/p/n.md "$W/projects/p/n.md"
    form "absolute through a symlink" projects/p/n.md "$W.link/projects/p/n.md"
    form "dot-slash" projects/p/n.md ./projects/p/n.md
    form "directory" projects/p/sub/n.md projects/p/sub
    form "directory, trailing slash" projects/p/sub/n.md projects/p/sub/
    form "glob" projects/p/g1.md 'projects/p/g*.md'
    form "absolute glob" projects/p/g1.md "$W/projects/p/g*.md"
  fi
  form "relative, new" projects/p/n.md projects/p/n.md
  form "tracked" projects/p/t.md projects/p/t.md tracked
  form "spaces" "projects/p/a b.md" "projects/p/a b.md"
  form "non-ASCII" "projects/p/città.md" "projects/p/città.md"
  form "leading colon" "projects/p/:n.md" "projects/p/:n.md"
  form "leading dash" "projects/p/-n.md" "projects/p/-n.md"
  form "staged before the call" projects/p/n.md projects/p/n.md staged
  form "ignored, force-added" projects/p/x.log projects/p/x.log forced
  if [ "$mode" != in_wt ]; then
    form "ignored, force-added, directory" projects/p/x.log projects/p forced
    form "rename" projects/p/new.md projects/p rename
  fi
  # A name with a term, by absolute path.
  tree; echo x > "$W/projects/p/acme-shop.md"
  out="$(do_commit "projects/p/acme-shop.md")"
  has "$mode, term in a new name: refused" "REDACT_BLOCKED=projects/p/client-project.md:0" "$out"
  check "$mode, term in a new name: nothing committed" "$B0" "$(git -C "$W" rev-parse HEAD)"
  # A line written after the check is not in the commit.
  tree; echo "plain text" > "$W/projects/p/n.md"
  mkdir -p "$TMP/late-git"
  printf '#!/bin/sh\ncase "$*" in *" commit -m "*) echo "late acme-shop" >> "%s" ;; esac\nexec "%s" "$@"\n' "$W/projects/p/n.md" "$(command -v git)" > "$TMP/late-git/git"
  chmod +x "$TMP/late-git/git"
  out="$(PATH="$TMP/late-git:$PATH" do_commit projects/p/n.md)"
  has "$mode, line after the check: committed" "OUTCOME=applied" "$out"
  check "$mode, line after the check: not in the commit" "plain text" "$(git -C "$W" show HEAD:projects/p/n.md)"
  check "$mode, line after the check: kept in the file" "plain text late acme-shop" "$(flat "$W/projects/p/n.md")"
  tree
done

# Staged files outside the paths stay staged; a first commit without HEAD; a merge in progress.
V="$TMP/b6d"; W="$V"; mode=direct; B0="$(git -C "$W" rev-parse HEAD)"
tree; echo other > "$W/projects/p/other.md"; git -C "$W" add projects/p/other.md; echo mine > "$W/projects/p/n.md"
do_commit projects/p/n.md >/dev/null
check "staged outside the paths: left staged" "A  projects/p/other.md" "$(git -C "$W" status --porcelain -- projects/p)"
tree; echo mine > "$W/projects/p/n.md"; git -C "$W" rev-parse HEAD > "$W/.git/MERGE_HEAD"
out="$(do_commit projects/p/n.md)"; rc=$?
check "merge in progress: exit 20" 20 "$rc"
check "merge in progress: nothing committed" "$B0" "$(git -C "$W" rev-parse HEAD)"
rm -f "$W/.git/MERGE_HEAD"
# Another commit lands while the guard runs: it is not undone.
tree; echo mine > "$W/projects/p/n.md"; mkdir -p "$TMP/moved-git"
printf '#!/bin/sh\ncase "$*" in *"diff --cached --quiet"*) (unset GIT_INDEX_FILE; "%s" -C "%s" commit -q --allow-empty -m other) ;; esac\nexec "%s" "$@"\n' "$(command -v git)" "$W" "$(command -v git)" > "$TMP/moved-git/git"
chmod +x "$TMP/moved-git/git"
out="$(PATH="$TMP/moved-git:$PATH" do_commit projects/p/n.md)"; rc=$?
check "HEAD moved: exit 20" 20 "$rc"
check "HEAD moved: the other commit stays on top" "other" "$(git -C "$W" log -1 --format=%s)"
V="$TMP/b6n"; mkdir -p "$V/projects/p"; git -C "$V" init -q; printf 'lore-config.local.json\n' >> "$V/.git/info/exclude"
printf '{"clients":["acme-shop"]}\n' > "$V/lore-config.local.json"
echo "acme-shop here" > "$V/projects/p/n.md"
out="$(cm --project p --paths "$V/projects/p/n.md")"
has "first commit: term refused" "REDACT_BLOCKED=projects/p/n.md:1" "$out"
echo "plain" > "$V/projects/p/n.md"
has "first commit: clean committed" "OUTCOME=applied" "$(cm --project p --paths "$V/projects/p/n.md")"
check "first commit: index level" "" "$(git -C "$V" status --porcelain)"

# B7 (#865): an entry flagged skip-worktree keeps HEAD's version, whatever the checkout holds.
# Two cases, apart: git drops the flag from a present file once a checkout is sparse.
# sparse: sub/a.md is outside a sparse checkout. edited: a local edit under the flag.
flagged() {
  mkdir -p "$1/projects/p/sub"; echo base > "$1/projects/p/sub/a.md"
  git -C "$1" add -- projects/p/sub/a.md; git -C "$1" commit -qm flagged
}
flag() {
  case "$2" in
    sparse) git -C "$1" sparse-checkout set --no-cone '/*' '!/projects/p/sub/' ;;
    edited) git -C "$1" update-index --skip-worktree projects/p/sub/a.md; echo edit >> "$1/projects/p/sub/a.md" ;;
  esac
}
# only <label> <path>: a call naming only a flagged file commits nothing.
only() {
  local at out
  at="$(git -C "$V" log --all --format=%H | LC_ALL=C sort)"
  out="$(cm --project p --paths "$2")"
  hasnt "$1: not applied" "OUTCOME=applied" "$out"
  check "$1: no commit" "$at" "$(git -C "$V" log --all --format=%H | LC_ALL=C sort)"
}
# mixed <label> <checkout> <paths>...: only the new file is committed, HEAD's a.md stays.
mixed() {
  local label="$1" w="$2"
  shift 2
  echo x > "$w/projects/p/new.md"
  has "$label: applied" "OUTCOME=applied" "$(cm --project p --paths "$@")"
  check "$label: only the new file" "A projects/p/new.md" "$(git -C "$w" show --name-status --format= HEAD | tr '\t' ' ')"
  check "$label: the flagged entry is HEAD's" base "$(git -C "$w" show HEAD:projects/p/sub/a.md 2>&1)"
}
for case in sparse edited; do
  V="$TMP/b7d-$case"; mkcl "$V"; flagged "$V"; start; flag "$V" "$case"
  only "direct, $case, file" projects/p/sub/a.md
  only "direct, $case, directory" projects/p/sub
  mixed "direct, $case" "$V" projects/p
  # The checkout's flag, a file path: PR mode takes nothing from the checkout for it.
  V="$TMP/b7p-$case"; mkpr "$V"; flagged "$V"; git -C "$V" push -q origin main 2>/dev/null; start; flag "$V" "$case"
  only "pr, $case in the checkout, file" projects/p/sub/a.md
  echo x > "$V/projects/p/other.md"
  has "pr, $case in the checkout, with a new file: applied" "OUTCOME=applied" "$(cm --project p --paths projects/p/sub/a.md projects/p/other.md)"
  W="$(SECOND_BRAIN_PATH="$V" bash "$LORE" root --vault "$V" --project p | sed -n 's/^ROOT=//p')"
  check "pr, $case in the checkout: the flagged entry is HEAD's" base "$(git -C "$W" show HEAD:projects/p/sub/a.md 2>&1)"
  [ "$case" = sparse ] || check "pr, $case in the checkout: the local edit stays" "base edit" "$(flat "$V/projects/p/sub/a.md")"
  # The session worktree's flag, a directory path.
  V="$TMP/b7w-$case"; mkpr "$V"; flagged "$V"; git -C "$V" push -q origin main 2>/dev/null; start
  W="$(SECOND_BRAIN_PATH="$V" bash "$LORE" root --vault "$V" --project p | sed -n 's/^ROOT=//p')"
  flag "$W" "$case"
  mixed "pr, $case in the worktree" "$W" projects/p
done
# A new file staged and then flagged is not this commit's either.
V="$TMP/b7s"; mkcl "$V"; start; echo x > "$V/projects/p/new.md"; echo y > "$V/projects/p/staged.md"
git -C "$V" add projects/p/staged.md; git -C "$V" update-index --skip-worktree projects/p/staged.md
has "flagged, staged new: applied" "OUTCOME=applied" "$(cm --project p --paths projects/p)"
check "flagged, staged new: not committed" "A projects/p/new.md" "$(git -C "$V" show --name-status --format= HEAD | tr '\t' ' ')"

# The commit lands on a HEAD that moved after the last comparison: it is undone.
V="$TMP/race"; mkcl "$V"; start; echo mine > "$V/projects/p/n.md"; mkdir -p "$TMP/race-git"
printf '#!/bin/sh\ncase "$*" in *" commit -m "*) (unset GIT_INDEX_FILE; "%s" -C "%s" commit -q --allow-empty -m other) ;; esac\nexec "%s" "$@"\n' "$(command -v git)" "$V" "$(command -v git)" > "$TMP/race-git/git"
chmod +x "$TMP/race-git/git"
out="$(PATH="$TMP/race-git:$PATH" cm --project p --paths projects/p/n.md)"; rc=$?
check "HEAD moved before git commit: exit 20" 20 "$rc"
has "HEAD moved before git commit: said" "the commit was undone" "$out"
check "HEAD moved before git commit: only the other commit" "other" "$(git -C "$V" log --format=%s "$BASE..HEAD")"
check "HEAD moved before git commit: file left" "?? projects/p/n.md" "$(git -C "$V" status --porcelain -- projects/p)"

# The real index cannot be updated after the commit: the commit stands, one line says how.
V="$TMP/level"; mkcl "$V"; start; echo mine > "$V/projects/p/n.md"; mkdir -p "$TMP/level-git"
printf '#!/bin/sh\ncase "$*" in *" reset -q HEAD -- "*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/level-git/git"
chmod +x "$TMP/level-git/git"
out="$(PATH="$TMP/level-git:$PATH" cm --project p --paths projects/p/n.md)"; rc=$?
check "index not updated: exit 0" 0 "$rc"
has "index not updated: applied" "OUTCOME=applied" "$out"
hasnt "index not updated: not reported as uncommitted" "left uncommitted" "$out"
fix="$(printf '%s\n' "$out" | sed -n 's/^lore: committed .*; run: //p')"
has "index not updated: repair command" "reset -q HEAD -- projects/p/n.md" "$fix"
eval "$fix"
check "index not updated: the command repairs it" "" "$(git -C "$V" status --porcelain -- projects/p)"

# core.fileMode=false: a staged +x stays in the index.
V="$TMP/mode"; mkcl "$V"; git -C "$V" config core.filemode false; start
git -C "$V" update-index --chmod=+x projects/p/status.md; echo more >> "$V/projects/p/status.md"
has "fileMode=false: applied" "OUTCOME=applied" "$(cm --project p --paths projects/p/status.md)"
has "fileMode=false: staged +x kept" "100755 " "$(git -C "$V" ls-files -s -- projects/p/status.md)"

# A commit that cannot be built names git's reason, without a protected name.
V="$TMP/nobuild"; mkcl "$V"; mkdir -p "$V/projects/p/acme"; echo a > "$V/projects/p/acme/a.md"
git -C "$V" add -A; git -C "$V" commit -qm d; start
mv "$V/projects/p/acme" "$V/projects/p/moved"; ln -s moved "$V/projects/p/acme"
out="$(cm --project p --paths projects/p)"; rc=$?
check "cannot build: exit 10" 10 "$rc"
has "cannot build: git's reason" "beyond a symbolic link" "$out"
has "cannot build: not checked" "REDACT_BLOCKED=(check failed):0" "$out"
hasnt "cannot build: no name" "acme" "$out"
hasnt "cannot build: no claim about a name" "client name would be committed" "$out"
check "cannot build: nothing committed" "$BASE" "$(git -C "$V" rev-parse HEAD)"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
