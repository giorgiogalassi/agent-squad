#!/usr/bin/env bash
# Tests the public name of a local-only project (#401): lore_public_name, the
# INDEX row, squad-stats rows (project + empty branch, collect --fix) and the
# LOCAL_LEAK finding of vault-check. Fixture vaults in a temp dir only, made-up
# names. Plain bash 3.2.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-public-name
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in [$3])" ;; esac; }
lacks() { case "$3" in *"$2"*) bad "$1 (unexpected [$2] in [$3])" ;; *) ok "$1" ;; esac; }
unset SQUAD_STATS_DIR CLAUDE_CONFIG_DIR SQUAD_VAULT_PATH SQUAD_PROJECT_ROOT SQUAD_DIR SQUAD_STATE_DIR
export SQUAD_INCIDENTS=off

HOOKS="$TMPROOT/hooks"; mkdir -p "$HOOKS"
mkdir -p "$HOOKS/" "$HOOKS/../core/hooks"
. "$REPO_ROOT/scripts/lib/lore-shim.sh"; cp "$REPO_ROOT"/claude/hooks/squad-stats.py "$HOOKS/"; test_lore_stub "$HOOKS"
cp "$REPO_ROOT"/claude/core/hooks/{squad-common.sh,squad_pylib.py} "$HOOKS/../core/hooks"; mkdir -p "$HOOKS/../lore/hooks" && cp "$REPO_ROOT"/lore/hooks/* "$HOOKS/../lore/hooks/"
. "$HOOKS/../lore/hooks/lore-common.sh"

V="$TMPROOT/vault"; mkdir -p "$V/projects/zzcorp" "$V/projects/open-app" "$V/squad-stats"
ROOT="$TMPROOT/work/zzcorp-checkout"; mkdir -p "$ROOT"
git -C "$V" init -q
printf 'projects/zzcorp/\nlore-config.local.json\n' >> "$V/.git/info/exclude"
printf '# s\nLast updated: 2026-12-01 09:00 by x\n' > "$V/projects/zzcorp/status.md"
printf '# s\nLast updated: 2026-12-01 09:00 by x\n' > "$V/projects/open-app/status.md"
cat > "$V/INDEX.md" <<'IDX'
# Index

## Projects

| Project | Status | Last updated |
|---------|--------|--------------|
| [open-app](/projects/open-app/status.md) | active | 2026-11-01 |

## Content

- x
IDX
G="git -c user.name=T -c user.email=t@example.com"
$G -C "$V" add INDEX.md projects/open-app && $G -C "$V" commit -q -m seed

# ---- lore_public_name ----
check "open project keeps its name" "open-app" "$(lore_public_name "$V" open-app)"
check "local-only without a public name is local" "local" "$(lore_public_name "$V" zzcorp)"
printf '{"projects":{"%s":"zzcorp"},"public":{"%s":"client-1"}}\n' "$ROOT" "$ROOT" > "$V/lore-config.local.json"
check "local-only with a public name" "client-1" "$(lore_public_name "$V" zzcorp)"

# ---- INDEX row ----
. "$HOOKS/../lore/hooks/vault-check.sh"
check "local row added" "added" "$(index_set_local_row "$V/INDEX.md" zzcorp 2026-12-01)"
row="$(grep 'client-1' "$V/INDEX.md")"
check "row has public name, local status, date, no link" "| client-1 | local | 2026-12-01 |" "$row"
lacks "INDEX holds no real name" "zzcorp" "$(cat "$V/INDEX.md")"
check "same date is a no-op" "" "$(index_set_local_row "$V/INDEX.md" zzcorp 2026-12-01)"
check "newer date updates the row" "date" "$(index_set_local_row "$V/INDEX.md" zzcorp 2026-12-05)"
check "row updated in place" "| client-1 | local | 2026-12-05 |" "$(grep 'client-1' "$V/INDEX.md")"
check "one row only" "1" "$(grep -c 'client-1' "$V/INDEX.md")"
check "open project row untouched" "| [open-app](/projects/open-app/status.md) | active | 2026-11-01 |" "$(grep 'open-app' "$V/INDEX.md")"
check "index_set_row still skips a local-only project" "" "$(index_set_row "$V/INDEX.md" zzcorp active 2026-12-09)"
fixout="$(bash "$HOOKS/../lore/hooks/vault-check.sh" check --fix --vault "$V" --project zzcorp)"
lacks "check --fix: no row-added churn when row is current" "FIXED_INDEX_ROW_ADDED" "$fixout"

# ---- stats ----
export SECOND_BRAIN_PATH="$V" CLAUDE_PROJECTS_DIR="$TMPROOT/projects" SQUAD_STATS_NOW="2026-12-02T00:00:00Z"
PJ="$CLAUDE_PROJECTS_DIR/-work-zz"; mkdir -p "$PJ"
printf '{"type":"assistant","timestamp":"2026-12-01T10:00:00.000Z","sessionId":"s1","cwd":"%s","gitBranch":"feature/secret-branch","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":5},"content":[{"type":"text","text":"x"}]}}\n' "$ROOT" > "$PJ/s1.jsonl"
python3 "$HOOKS/squad-stats.py" collect >/dev/null 2>&1
U="$V/squad-stats/usage.tsv"
row="$(sed -n 2p "$U")"
check "stored project is the public name" "client-1" "$(printf '%s' "$row" | cut -f3)"
check "stored branch is empty" "" "$(printf '%s' "$row" | cut -f16)"
lacks "store has no real name or branch" "zzcorp" "$(cat "$U")"
lacks "store has no branch name" "secret-branch" "$(cat "$U")"
# A row stored the old way is rewritten once by --fix.
printf 'ts\tsession_id\tproject\tagent\tskill\tmodel\tinput\tcache_write_5m\tcache_write_1h\tcache_read\toutput\tmessage_id\ttools\ttool_errors\tcc_version\tbranch\n2026-12-01T09:00:00Z\ts0\tzzcorp\tmain\t\topus\t1\t0\t0\t0\t1\told1\t\t\t\tfeature/old\n' > "$U"
fx="$(python3 "$HOOKS/squad-stats.py" collect --fix 2>/dev/null)"
has "collect --fix reports rewritten rows" "ROWS_REWRITTEN=1" "$fx"
lacks "after --fix no real name or branch" "zzcorp" "$(cat "$U")"
lacks "after --fix no old branch" "feature/old" "$(cat "$U")"
has "after --fix public name present" "client-1" "$(cat "$U")"
# A legacy row stored as `local` still carries a branch: --fix blanks it.
printf 'ts\tsession_id\tproject\tagent\tskill\tmodel\tinput\tcache_write_5m\tcache_write_1h\tcache_read\toutput\tmessage_id\ttools\ttool_errors\tcc_version\tbranch\n2026-12-01T09:00:00Z\ts0\tlocal\tmain\t\topus\t1\t0\t0\t0\t1\told2\t\t\t\tfeature/legacy\n' > "$U"
python3 "$HOOKS/squad-stats.py" collect --fix >/dev/null 2>&1
lacks "after --fix a legacy local row has no branch" "feature/legacy" "$(cat "$U")"
has "legacy local row keeps its project" "local" "$(cat "$U")"
python3 "$HOOKS/squad-stats.py" report >/dev/null 2>&1
has "report shows the public name" "client-1" "$(cat "$V"/squad-stats/reports/*.md 2>/dev/null)"
lacks "report has no real name" "zzcorp" "$(cat "$V"/squad-stats/reports/*.md 2>/dev/null)"

# ---- LOCAL_LEAK ----
$G -C "$V" add -f squad-stats && $G -C "$V" commit -q -m stats
check "clean vault: no LOCAL_LEAK" "" "$(bash "$HOOKS/../lore/hooks/vault-check.sh" check --all --vault "$V" | grep LOCAL_LEAK)"
printf '2026-12-01T09:00:00Z\ts0\tzzcorp\tmain\t\topus\t1\t0\t0\t0\t1\tleak1\t\t\t\t\n' >> "$V/squad-stats/usage.tsv"
$G -C "$V" add squad-stats && $G -C "$V" commit -q -m planted
lk="$(bash "$HOOKS/../lore/hooks/vault-check.sh" check --all --vault "$V" | grep LOCAL_LEAK)"
check "planted real name in usage.tsv is caught" "LOCAL_LEAK=squad-stats/usage.tsv client-1" "$lk"
lacks "the finding does not repeat the real name" "zzcorp" "$lk"
rend="$(printf '%s\n' "VAULT_SCOPE=vault" "$lk" | bash "$HOOKS/../lore/hooks/vault-check.sh" render)"
has "render explains it" "client-1" "$rend"
lacks "render does not repeat the real name" "zzcorp" "$rend"
# A tracked path that carries the real name is not repeated in the finding.
mkdir -p "$V/projects/other/zzcorp" && echo "notes on zzcorp_x" > "$V/projects/other/zzcorp/f.md"
$G -C "$V" add -f projects/other && $G -C "$V" commit -q -m pathleak
lk2="$(bash "$HOOKS/../lore/hooks/vault-check.sh" check --all --vault "$V" | grep 'LOCAL_LEAK=projects/other')"
check "path with the name shows the public name" "LOCAL_LEAK=projects/other/client-1/f.md client-1" "$lk2"
lacks "path finding has no real name" "zzcorp" "$lk2"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
