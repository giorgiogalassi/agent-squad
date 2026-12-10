#!/usr/bin/env bash
# Tests claude/modules/prompt-audit/hooks/prompt-audit.py (verb `load`) on a fixture plugin.
# Usage: scripts/test-prompt-audit.sh   (bash 3.2, needs python3; no network)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/claude/modules/prompt-audit/hooks/prompt-audit.py"
PASS=0; FAIL=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-prompt-audit T

ok()   { PASS=$((PASS+1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL $1"; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: wanted '$3' in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: unexpected '$3'" ;; *) ok "$1" ;; esac; }

R="$T/plugin"
mkdir -p "$R/.claude-plugin" "$R/skills/helper" "$R/agents" "$R/core" "$T/cfg/fixtures/hook-text"
printf '%s\n' '{"skills": [], "agents": []}' > "$R/.claude-plugin/plugin.json"
cat > "$R/core/prompt-budget.json" <<'JSON'
{"listing": {"max_desc_chars": 100, "budget_fraction": 0.5}, "chars_per_token": 4, "calibrated": false}
JSON
# listing: "helper: " (8) + description (20) = 28 chars -> 7 tokens; body 40 chars -> 10 tokens
printf -- '---\nname: helper\ndescription: >\n  twenty chars exactly\n---\n%s\n' "$(printf 'b%.0s' $(seq 1 39))" > "$R/skills/helper/SKILL.md"
# worker preloads helper: description 8 chars -> 2 tokens; body 80 chars -> 20 tokens
printf -- '---\nname: worker\ndescription: do work!\nskills:\n  - helper\n---\n%s\n' "$(printf 'w%.0s' $(seq 1 79))" > "$R/agents/worker.md"
# cody is a Ralph agent (x3): description 4 chars -> 1 token; body 40 chars -> 10 tokens
printf -- '---\nname: cody\ndescription: code\n---\n%s\n' "$(printf 'c%.0s' $(seq 1 39))" > "$R/agents/cody.md"
printf '%s' "$(printf 'h%.0s' $(seq 1 32))" > "$T/cfg/fixtures/hook-text/a.txt"   # 32 chars -> 8 tokens
cat > "$T/cfg/load-classes.json" <<'JSON'
{"class_weights": {"always": 1, "preloaded": 1, "invocation": 1},
 "ralph": {"agents": {"cody": 3}, "source": "ralph.review_rounds default 2"},
 "hooks": [{"script": "hooks/a.sh", "event": "Stop", "text": "fixtures/hook-text/a.txt"},
           {"script": "hooks/rt.sh", "event": "Stop", "text": "runtime"}],
 "near_duplicate_jaccard": 0.8, "shingle_size": 3}
JSON
run() { python3 -I "$SCRIPT" load --plugin-root "$R" --config "$T/cfg/load-classes.json" "$@"; }

OUT="$(run)"; RC=$?
[ "$RC" -eq 0 ] && ok "exit 0" || bad "exit $RC"
has "skill description is always" "$OUT" "FILE=skills/helper/SKILL.md|always|7|1|7"
has "skill body is invocation" "$OUT" "FILE=skills/helper/SKILL.md|invocation|10|1|10"
has "agent description is always" "$OUT" "FILE=agents/worker.md|always|2|1|2"
has "agent body is invocation" "$OUT" "FILE=agents/worker.md|invocation|20|1|20"
has "preload charged to its agent" "$OUT" "FILE=skills/helper/SKILL.md@agents/worker.md|preloaded|10|1|10"
has "ralph body weighted by multiplier" "$OUT" "FILE=agents/cody.md|ralph|10|3|30"
hasnt "ralph agent has no invocation line" "$OUT" "FILE=agents/cody.md|invocation"
has "hook fixture is always" "$OUT" "FILE=hooks/a.sh|always|8|1|8"
has "always total counts hook fixture" "$OUT" "ALWAYS_LOADED=18"
has "ralph weighted total" "$OUT" "RALPH_WEIGHTED=30"
has "runtime hook is unmeasured" "$OUT" "UNMEASURED=hooks/rt.sh"
hasnt "runtime hook adds no FILE line" "$OUT" "FILE=hooks/rt.sh"
has "agent context lists preload" "$OUT" "CTX=agent:worker|skills/helper/SKILL.md"
has "skill context" "$OUT" "CTX=skill:helper|skills/helper/SKILL.md"
has "outcome" "$OUT" "OUTCOME=ok"
BAD="$(printf '%s\n' "$OUT" | grep -vE '^[A-Z_]+=' || true)"
[ -z "$BAD" ] && ok "stdout holds only KEY=value lines" || bad "stray stdout: $BAD"

# cap: description 150 + when_to_use 100 chars, cap 100 -> "helper: " + 100 = 108 chars -> 27 tokens
printf -- '---\nname: helper\ndescription: %s\nwhen_to_use: %s\n---\nbody\n' "$(printf 'd%.0s' $(seq 1 150))" "$(printf 'u%.0s' $(seq 1 100))" > "$R/skills/helper/SKILL.md"
has "listing text cut at the cap" "$(run)" "FILE=skills/helper/SKILL.md|always|27|1|27"

# AC 5: a new skills dir in plugin.json raises ALWAYS_LOADED with no prose change
BEFORE="$(run | grep '^ALWAYS_LOADED=')"
mkdir -p "$R/extra/more"
printf -- '---\nname: more\ndescription: another skill\n---\nbody\n' > "$R/extra/more/SKILL.md"
printf '%s\n' '{"skills": ["./extra"], "agents": []}' > "$R/.claude-plugin/plugin.json"
AFTER="$(run | grep '^ALWAYS_LOADED=')"
[ "${AFTER#ALWAYS_LOADED=}" -gt "${BEFORE#ALWAYS_LOADED=}" ] && ok "plugin.json skills dir raises ALWAYS_LOADED" || bad "ALWAYS_LOADED $BEFORE -> $AFTER"

# exit codes
python3 -I "$SCRIPT" load >/dev/null 2>&1; [ $? -eq 2 ] && ok "missing --plugin-root exits 2" || bad "usage exit"
python3 -I "$SCRIPT" nope >/dev/null 2>&1; [ $? -eq 2 ] && ok "unknown verb exits 2" || bad "verb exit"
printf 'not json' > "$R/.claude-plugin/plugin.json"
run >/dev/null 2>&1; [ $? -eq 20 ] && ok "unreadable plugin.json exits 20" || bad "plugin.json exit"
printf '%s\n' '{"skills": []}' > "$R/.claude-plugin/plugin.json"
python3 -I "$SCRIPT" load --plugin-root "$R" --config "$T/missing.json" >/dev/null 2>&1
[ $? -eq 20 ] && ok "unreadable config exits 20" || bad "config exit"

# real plugin: needs no network, exits 0, budget keys present, no hardcoded cap
python3 -I "$SCRIPT" load --plugin-root "$REPO_ROOT/claude" >/dev/null 2>&1 && ok "real plugin loads" || bad "real plugin load"
BUDGET="$REPO_ROOT/claude/core/prompt-budget.json"
python3 -I - "$BUDGET" <<'PY' && ok "prompt-budget.json keys" || bad "prompt-budget.json keys"
import json, sys
b = json.load(open(sys.argv[1]))
assert b["claude_code_version"] == "2.1.337" and b["docs_checked"] == "2026-12-06"
assert isinstance(b["docs_sources"], list) and all(isinstance(u, str) for u in b["docs_sources"])
assert b["listing"]["max_desc_chars"] == 1536 and b["listing"]["budget_fraction"] == 0.01
assert b["chars_per_token"] == 3.5 and b["calibrated"] is False
assert b["always_loaded_budget_tokens"] == 2000 and b["ralph_weighted_warn"] is None
PY
HARD="$(grep -rnE '1536|0\.01' "$REPO_ROOT/claude/modules/prompt-audit/hooks" || true)"
[ -z "$HARD" ] && ok "no script hardcodes the cap or fraction" || bad "hardcoded: $HARD"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
