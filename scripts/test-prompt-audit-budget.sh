#!/usr/bin/env bash
# Tests prompt-audit.py verb `budget`, the committed budget and the CI step.
# Usage: scripts/test-prompt-audit-budget.sh   (bash 3.2, needs python3; no network)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/claude/modules/prompt-audit/hooks/prompt-audit.py"
PASS=0; FAIL=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-prompt-audit-budget T

ok()   { PASS=$((PASS+1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL $1"; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: wanted '$3' in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: unexpected '$3'" ;; *) ok "$1" ;; esac; }

# Fixture: one skill, description of 1200 chars at 1 char per token = 1200 always-loaded tokens.
R="$T/plugin"
mkdir -p "$R/.claude-plugin" "$R/skills/alpha" "$R/agents" "$R/core"
printf '%s\n' '{"skills": [], "agents": []}' > "$R/.claude-plugin/plugin.json"
DESC="$(python3 -c 'print("x" * 1189)')"
printf -- '---\nname: alpha\ndescription: %s\n---\nBody.\n' "$DESC" > "$R/skills/alpha/SKILL.md"
printf -- '---\nname: cody\ndescription: d\n---\nBody of cody.\n' > "$R/agents/cody.md"
cat > "$T/config.json" <<'JSON'
{"class_weights": {"always": 1, "preloaded": 1, "invocation": 1}, "ralph": {"agents": {"cody": 3}}, "hooks": []}
JSON
budget() { printf '{"listing": {"max_desc_chars": 5000, "budget_fraction": 0.5}, "chars_per_token": 1, "always_loaded_budget_tokens": %s, "ralph_weighted_warn": %s}\n' "$1" "$2" > "$T/b.json"; }
run() { python3 -I "$SCRIPT" budget --plugin-root "$R" --config "$T/config.json" --budget "$T/b.json" 2>/dev/null; }

budget 1000 null
OUT="$(run)"; RC=$?
[ "$RC" -eq 10 ] && ok "over budget exits 10" || bad "over exit $RC"
has "over outcome" "$OUT" "OUTCOME=over"
has "over reason" "$OUT" "REASON=over-budget"
has "budget printed" "$OUT" "BUDGET=1000"
has "class totals pass through" "$OUT" "CLASS_TOTAL=always|"
has "ralph weighted printed" "$OUT" "RALPH_WEIGHTED="
hasnt "null warn prints no WARN" "$OUT" "WARN="

budget 1500 null
OUT="$(run)"; RC=$?
[ "$RC" -eq 0 ] && ok "raised budget exits 0" || bad "within exit $RC"
has "within outcome" "$OUT" "OUTCOME=within"

budget 1500 1
OUT="$(run)"; RC=$?
[ "$RC" -eq 0 ] && ok "warning does not fail" || bad "warn exit $RC"
has "warning line" "$OUT" "WARN=ralph-weighted|"

echo '{"listing": {}}' > "$T/b.json"
run >/dev/null; [ $? -eq 20 ] && ok "missing budget key exits 20" || bad "missing key exit"
python3 -I "$SCRIPT" budget --config "$T/config.json" >/dev/null 2>&1; [ $? -eq 2 ] && ok "no plugin root exits 2" || bad "usage exit"

# Committed budget equals the baseline rounded up to the next 500 (a stale budget fails here too).
OUT="$(python3 -I "$SCRIPT" budget --plugin-root "$REPO_ROOT/claude" 2>/dev/null)"; RC=$?
[ "$RC" -eq 0 ] && ok "repo is within its committed budget" || bad "repo over budget (exit $RC)"
AL="$(printf '%s\n' "$OUT" | sed -n 's/^ALWAYS_LOADED=//p')"
BU="$(printf '%s\n' "$OUT" | sed -n 's/^BUDGET=//p')"
[ "$BU" -ge "$AL" ] && [ $((BU - AL)) -lt 500 ] 2>/dev/null && ok "budget is the next 500 above the estimate (or a recorded raise)" || bad "budget $BU vs estimate $AL"

# Workflow: budget step on pull_request to main, no path filter; hook-tests has no path filter and ci-shards.txt lists this test.
WF="$REPO_ROOT/.github/workflows/squad-lint.yml"
grep -q 'prompt-audit.py budget --plugin-root claude' "$WF" && ok "squad-lint runs the budget step" || bad "no budget step"
grep -q 'branches: \[main\]' "$WF" && ok "squad-lint runs on pull_request to main" || bad "no main filter"
grep -q '^    paths' "$WF" && bad "squad-lint has a path filter" || ok "squad-lint has no path filter"
HT="$REPO_ROOT/.github/workflows/hook-tests.yml"
# hook-tests has no `paths:` filter (#737), so a prompt-audit module change always runs the squad shards.
grep -q '^    paths' "$HT" && bad "hook-tests has a path filter" || ok "hook-tests has no path filter (module changes always run it)"
grep -Eq '^squad-[0-9]+ scripts/test-prompt-audit-budget\.sh$' "$REPO_ROOT/scripts/ci-shards.txt" && ok "ci-shards.txt lists this test" || bad "test not wired"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
