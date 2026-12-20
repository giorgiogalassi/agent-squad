#!/usr/bin/env bash
# Tests `lore brief` (#826) on a fixture vault: no config works (no critical-path section),
# exclude never leaks, the window and overdue items, owner actions on the critical path, the
# over-budget status, and the --check line budget. Fixture vaults only.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-brief TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMP/vault"
mkpj() {  # name tag [extra Next lines]
  mkdir -p "$V/projects/$1"
  printf -- '---\ntitle: s\ntags: [status, %s]\n---\n# Status\n\n## Next\nACTION: [2026-12-25] Ada decides on %s\nACTION: [2027-03-01] Ada far future for %s\nACTION: undated work\n%s\n' "$2" "$1" "$1" "${3:-}" > "$V/projects/$1/status.md"
}
mkpj alpha active "ACTION: [2026-12-01] Ada overdue thing"
mkpj beta active
mkpj secret active
mkpj oldie archived
mkpj acme active
T="--today 2026-12-20 --no-gh"

# No config at all.
out="$(bash "$LORE" brief --vault "$V" $T; echo "rc=$?")"
has "no config: exit 0" "rc=0" "$out"
has "defaults" "BRIEF_MAX_LINES=15" "$out"
has "default window" "BRIEF_WINDOW_DAYS=21" "$out"
hasnt "no critical-path section" "BRIEF_CRITICAL_PATH" "$out"
has "due in window" "BRIEF_DUE=alpha|ACTION|agent|2026-12-25|Ada decides on alpha" "$out"
has "overdue included" "BRIEF_DUE=alpha|ACTION|agent|2026-12-01|Ada overdue thing" "$out"
hasnt "outside the window left out" "far future" "$out"
hasnt "undated left out" "undated work" "$out"
hasnt "archived left out" "oldie" "$out"
bad_lines="$(printf '%s\n' "$out" | grep -v '^[A-Z_]*=' | grep -v '^rc=')"
check "KEY=value lines only" "" "$bad_lines"

# Config: exclude, window, critical path, max_lines.
mkdir -p "$V/knowledge"
printf -- '# Map\n\n- Finish the matcher in [beta](/projects/beta/status.md)\n- Study\n' > "$V/knowledge/map.md"
printf '{"owner":"Ada","clients":["acme"],"brief":{"critical_path":"knowledge/map.md","exclude":["secret"],"window_days":3,"max_lines":5}}\n' > "$V/lore-config.json"
out="$(bash "$LORE" brief --vault "$V" $T)"
hasnt "excluded project never appears" "secret" "$out"
hasnt "client never appears" "acme" "$out"
has "max_lines from config" "BRIEF_MAX_LINES=5" "$out"
has "window from config" "BRIEF_WINDOW_DAYS=3" "$out"
hasnt "window 3 days: 12-25 left out" "BRIEF_DUE=alpha|ACTION|agent|2026-12-25" "$out"
has "overdue stays inside a short window" "2026-12-01" "$out"
has "critical path note" "BRIEF_CRITICAL_PATH=knowledge/map.md" "$out"
has "critical path item" "BRIEF_CP_ITEM=Finish the matcher in [beta](/projects/beta/status.md)" "$out"
has "owner action on the critical path" "BRIEF_CP_OWNER=beta|2026-12-25|Ada decides on beta" "$out"
hasnt "owner action off the critical path" "BRIEF_CP_OWNER=alpha" "$out"
printf '{"brief":{"critical_path":"../etc/passwd"}}\n' > "$V/lore-config.local.json"
hasnt "path escape ignored" "BRIEF_CRITICAL_PATH" "$(bash "$LORE" brief --vault "$V" $T)"
rm "$V/lore-config.local.json"

# Over-budget status.
awk 'BEGIN { for (i = 0; i < 320; i++) printf "word " ; print "" }' >> "$V/projects/beta/status.md"
has "over-budget status" "BRIEF_OVER_BUDGET=beta|" "$(bash "$LORE" brief --vault "$V" $T)"

# status.max_words in lore-config.json is the budget (the one `lore check` uses): 632 words pass 700, 800 do not.
pad_words() { # <file> <target words>
  local have; have="$(wc -w < "$1" | tr -d ' ')"
  awk -v n="$(($2 - have))" 'BEGIN { for (i = 0; i < n; i++) printf "w "; print "" }' >> "$1"
}
cfg_save="$(cat "$V/lore-config.json")"
printf '{"owner":"Ada","clients":["acme"],"status":{"max_words":700},"brief":{"critical_path":"knowledge/map.md","exclude":["secret"],"window_days":3,"max_lines":5}}\n' > "$V/lore-config.json"
pad_words "$V/projects/beta/status.md" 632
out="$(bash "$LORE" brief --vault "$V" $T)"
hasnt "632 words under status.max_words 700" "BRIEF_OVER_BUDGET=beta|" "$out"
pad_words "$V/projects/beta/status.md" 800
has "800 words over status.max_words 700" "BRIEF_OVER_BUDGET=beta|800" "$(bash "$LORE" brief --vault "$V" $T)"
printf '%s\n' "$cfg_save" > "$V/lore-config.json"

# Excluded project: its over-budget row and its critical-path owner row are dropped too.
mkpj api active
printf -- '- Ship the [secret plan](/projects/secret/status.md); the api and web work waits\n' >> "$V/knowledge/map.md"
awk 'BEGIN { for (i = 0; i < 320; i++) printf "word " ; print "" }' >> "$V/projects/secret/status.md"
out="$(bash "$LORE" brief --vault "$V" $T)"
hasnt "excluded: no over-budget row" "BRIEF_OVER_BUDGET=secret" "$out"
hasnt "excluded: no critical-path owner row" "BRIEF_CP_OWNER=secret" "$out"
printf '{"owner":"Ada","clients":["acme"],"brief":{"critical_path":"knowledge/map.md","window_days":3,"max_lines":5}}\n' > "$V/lore-config.json"
out="$(bash "$LORE" brief --vault "$V" $T)"
has "not excluded: over-budget row" "BRIEF_OVER_BUDGET=secret|" "$out"
has "not excluded: critical-path owner row" "BRIEF_CP_OWNER=secret|2026-12-25|" "$out"
# A short common name only counts when the note links projects/api/, not when it says "api".
hasnt "short name in prose is not on the critical path" "BRIEF_CP_OWNER=api" "$out"
printf -- '- The [api](/projects/api/status.md) work\n' >> "$V/knowledge/map.md"
has "short name linked is on the critical path" "BRIEF_CP_OWNER=api|2026-12-25|" "$(bash "$LORE" brief --vault "$V" $T)"
printf '{"owner":"Ada","clients":["acme"],"brief":{"critical_path":"knowledge/map.md","exclude":["secret"],"window_days":3,"max_lines":5}}\n' > "$V/lore-config.json"

# Without jq a config cannot be read: fail closed (exit 20, no brief) instead of leaking an excluded project.
NOJQ="$TMP/nojq"; mkdir -p "$NOJQ"
for d in /usr/bin /bin /usr/local/bin /opt/homebrew/bin; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do b="${f##*/}"; [ "$b" = jq ] || [ -e "$NOJQ/$b" ] || ln -s "$f" "$NOJQ/$b" 2>/dev/null; done
done
out="$(PATH="$NOJQ" bash "$LORE" brief --vault "$V" $T 2>&1)"; rc=$?
check "no jq with a config: exit 20" 20 $rc
hasnt "no jq: no unfiltered brief" "BRIEF_DUE" "$out"
has "no jq: clear error" "jq" "$out"

# --check enforces max_lines (5 here).
printf 'a\nb\n\nc\nd\ne\n' > "$TMP/ok.txt"; printf 'a\nb\nc\nd\ne\nf\n' > "$TMP/long.txt"
bash "$LORE" brief --vault "$V" --check "$TMP/ok.txt" >/dev/null; check "check: 5 lines pass (blank lines free)" 0 $?
r="$(bash "$LORE" brief --vault "$V" --check "$TMP/long.txt")"; rc=$?
check "check: 6 lines exit 10" 10 $rc
has "check reports count" "BRIEF_LINES=6|5" "$r"
bash "$LORE" brief --vault "$V" --bogus >/dev/null 2>&1; check "usage exit 2" 2 $?

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
