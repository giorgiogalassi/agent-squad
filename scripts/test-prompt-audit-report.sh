#!/usr/bin/env bash
# Tests claude/modules/prompt-audit/hooks/prompt-audit.py (verb `report`), the plugin registration
# and check 16 of scripts/squad-lint.sh for the module.
# Usage: scripts/test-prompt-audit-report.sh   (bash 3.2, needs python3; no network)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/claude/modules/prompt-audit/hooks/prompt-audit.py"
PASS=0; FAIL=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-prompt-audit-report T

ok()   { PASS=$((PASS+1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL $1"; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: wanted '$3' in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: unexpected '$3'" ;; *) ok "$1" ;; esac; }

# ---- fixture plugin: waste pair in the Ralph agent (x3) and in a skill (x1)
R="$T/plugin"
mkdir -p "$R/.claude-plugin" "$R/skills/alpha" "$R/skills/beta" "$R/agents" "$R/core/hooks" "$T/out"
printf '%s\n' '{"skills": [], "agents": []}' > "$R/.claude-plugin/plugin.json"
echo '{"listing": {"max_desc_chars": 100, "budget_fraction": 0.5}, "chars_per_token": 4, "calibrated": false}' > "$R/core/prompt-budget.json"
cp "$REPO_ROOT/claude/core/hooks/ste-lint.py" "$REPO_ROOT/claude/core/hooks/ste-banned.txt" "$R/core/hooks/"
cat > "$T/config.json" <<'JSON'
{"class_weights": {"always": 1, "preloaded": 1, "invocation": 1}, "ralph": {"agents": {"cody": 3}}, "hooks": [],
 "near_duplicate_jaccard": 0.8, "shingle_size": 1}
JSON
S1="Keep each commit small and name its issue."
printf -- '---\nname: alpha\ndescription: d\n---\nSomething unrelated to either.\n' > "$R/skills/alpha/SKILL.md"
printf -- '---\nname: beta\ndescription: d\n---\n%s\n' "$S1" > "$R/skills/beta/SKILL.md"
printf -- '---\nname: cody\ndescription: d\nskills:\n  - beta\n---\n%s\n' "$S1" > "$R/agents/cody.md"
run() { python3 -I "$SCRIPT" report --plugin-root "$R" --config "$T/config.json" --out "$T/out/r.md" "$@"; }

OUT="$(run --scope --all)"; RC=$?
[ "$RC" -eq 0 ] && ok "all: exit 0" || bad "all: exit $RC"
has "REPORT line" "$OUT" "REPORT=$T/out/r.md"
has "three files" "$OUT" "SUMMARY_FILES=3"
has "no other file written" "$(ls "$T/out")" "r.md"
[ "$(ls "$T/out" | wc -l | tr -d ' ')" = 1 ] && ok "exactly one file written" || bad "extra files written"
REP="$(cat "$T/out/r.md")"
for sec in "## Summary" "## Files" "## Duplicates" "## STE" "## Proposed issues"; do has "section $sec" "$REP" "$sec"; done
has "always total in report" "$REP" "Always-loaded tokens: 5"
has "waste pair has both locations" "$REP" "| waste | agents/cody.md:7 | skills/beta/SKILL.md:5 |"
has "one proposal per pair" "$REP" "### Remove the repeated sentence at skills/beta/SKILL.md:5"
# the waste is charged to beta; the file with savings sorts first
FIRST="$(grep '^| skills\|^| agents' "$T/out/r.md" | head -1)"
has "rows sorted by savings" "$FIRST" "| skills/beta/SKILL.md |"

# repeated pair (a line with two similar sentences) is one proposal
printf -- '---\nname: cody\ndescription: d\nskills:\n  - beta\n---\n%s %s\n' "$S1" "$S1" > "$R/agents/cody.md"
run --scope --all >/dev/null
[ "$(grep -c '^### Remove the repeated sentence at skills/beta/SKILL.md:5' "$T/out/r.md")" = 1 ] && ok "repeated pair gives one proposal" || bad "repeated pair gives several proposals"

# a sentence repeated four times is one proposal, and three copies are savings
printf -- '---\nname: cody\ndescription: d\nskills:\n  - beta\n---\n%s\n\n%s\n\n%s\n' "$S1" "$S1" "$S1" > "$R/agents/cody.md"
run --scope --all >/dev/null
[ "$(grep -c '^### ' "$T/out/r.md")" = 1 ] && ok "repeated sentence gives one proposal" || bad "repeated sentence gives $(grep -c '^### ' "$T/out/r.md") proposals"
has "group proposal names every copy" "$(cat "$T/out/r.md")" "### Remove the repeated sentence at agents/cody.md:9, agents/cody.md:11 and skills/beta/SKILL.md:5"
has "group keeps the first copy" "$(cat "$T/out/r.md")" "Keep it at agents/cody.md:7;"
# S1 = 11 tokens; file weights cody 2.94, beta 1.92: 2*11*2.94 + 11*1.92 = 85.79 (one charge per pair gave 160)
has "savings count each removable copy once" "$(cat "$T/out/r.md")" "Weighted savings available: 85.79"
printf -- '---\nname: cody\ndescription: d\nskills:\n  - beta\n---\n%s\n' "$S1" > "$R/agents/cody.md"

# audit <path>: one file row, class computed from the whole plugin
run --scope agents/cody.md >/dev/null
[ "$(grep -c '^| agents/cody.md ' "$T/out/r.md")" = 1 ] && ok "path scope: one row" || bad "path scope: row count"
[ "$(grep -c '^| skills/' "$T/out/r.md")" = 0 ] && ok "path scope: no other file" || bad "path scope: other file listed"
has "path scope: ralph class" "$(grep '^| agents/cody.md ' "$T/out/r.md")" "ralph"

# exit 20 writes nothing
rm -f "$T/out/r.md"
echo '{"class_weights": 1}' > "$T/bad.json"
python3 -I "$SCRIPT" report --plugin-root "$R" --config "$T/bad.json" --scope --all --out "$T/out/r.md" >"$T/o.txt" 2>/dev/null; RC=$?
[ "$RC" -eq 20 ] && ok "bad config exits 20" || bad "bad config exit $RC"
has "REASON printed" "$(cat "$T/o.txt")" "REASON="
[ ! -e "$T/out/r.md" ] && ok "nothing written on exit 20" || bad "report written on exit 20"

# ---- the real plugin
PLUGIN="$REPO_ROOT/claude"
python3 -I "$SCRIPT" report --plugin-root "$PLUGIN" --scope "$PLUGIN/modules/prompt-audit/" --out "$T/self.md" | grep '^SUMMARY_' > "$T/self.txt"
if diff "$PLUGIN/modules/prompt-audit/tests/expected-self-summary.txt" "$T/self.txt" >/dev/null; then ok "self-test summary matches"; else bad "self-test summary differs: $(diff "$PLUGIN/modules/prompt-audit/tests/expected-self-summary.txt" "$T/self.txt" | tr '\n' ' ')"; fi
python3 -I "$SCRIPT" report --plugin-root "$PLUGIN" --scope agents/cody.md --out "$T/cody.md" >/dev/null
has "cody class is ralph" "$(grep '^| agents/cody.md ' "$T/cody.md")" "ralph"
python3 -I "$SCRIPT" report --plugin-root "$PLUGIN" --scope --all --out "$T/all.md" >/dev/null
has "baseline lists the /prompt-audit description" "$(cat "$T/all.md")" "| modules/prompt-audit/skills/prompt-audit/SKILL.md | always+invocation"
has "plugin.json registers the skills dir" "$(cat "$PLUGIN/.claude-plugin/plugin.json")" "./modules/prompt-audit/skills"

# ---- check 16 over the module (fixture repo copy)
mk() { mkdir -p "$1/scripts"; cp -R "$REPO_ROOT/claude" "$1/claude"; cp "$REPO_ROOT/scripts/lint-allowlist-1b.txt" "$REPO_ROOT/scripts/test-squad-labels.sh" "$REPO_ROOT/scripts/test-squad-readiness.sh" "$1/scripts/"; cp -R "$REPO_ROOT/scripts/lib" "$1/scripts/lib"; cp "$REPO_ROOT"/*.md "$1/" 2>/dev/null; }
c16() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n '/== 16/,/== 17/p'; }
mk "$T/f"
echo 'See claude/core/prompt-budget.json and claude/modules/prompt-audit/CONTRACT.md.' > "$T/f/claude/modules/prompt-audit/fixtures/ref-ok.txt"
has "check 16 passes core and own module" "$(c16 "$T/f")" "[ok]"
echo 'See claude/skills/x.' > "$T/f/claude/modules/prompt-audit/fixtures/ref-bad.txt"
has "check 16 fails claude/skills reference" "$(c16 "$T/f")" "ref-bad.txt references claude/skills/x"

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" -eq 0 ]
