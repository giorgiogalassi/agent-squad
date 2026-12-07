#!/usr/bin/env bash
# Tests claude/modules/prompt-audit/hooks/prompt-audit.py (verb `dups`) on a fixture plugin.
# Usage: scripts/test-prompt-audit-dups.sh   (bash 3.2, needs python3; no network)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/claude/modules/prompt-audit/hooks/prompt-audit.py"
PASS=0; FAIL=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-prompt-audit-dups T

ok()   { PASS=$((PASS+1)); echo "ok   $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL $1"; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: wanted '$3' in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1: unexpected '$3'" ;; *) ok "$1" ;; esac; }

R="$T/plugin"
mkdir -p "$R/.claude-plugin" "$R/skills/alpha" "$R/skills/beta" "$R/agents" "$R/core"
printf '%s\n' '{"skills": [], "agents": []}' > "$R/.claude-plugin/plugin.json"
echo '{"listing": {"max_desc_chars": 100, "budget_fraction": 0.5}, "chars_per_token": 4, "calibrated": false}' > "$R/core/prompt-budget.json"
# shingle_size 1: Jaccard of word sets. A and LOW have 8 words, 7 shared (7/9 = 0.78); the HIGH pair has 10 words, 9 shared (9/11 = 0.82).
cat > "$T/config.json" <<'JSON'
{"class_weights": {"always": 1, "preloaded": 1, "invocation": 1}, "ralph": {"agents": {}}, "hooks": [],
 "near_duplicate_jaccard": 0.8, "shingle_size": 1}
JSON
A="Keep each commit small and name its issue."
LOW="Keep each commit small and name its task."
HIGH_A="Keep each commit small and name its issue now please."
HIGH_B="Keep each commit small and name its issue now soon."
run() { python3 -I "$SCRIPT" dups --plugin-root "$R" --config "$T/config.json" "$@"; }
skill() { printf -- '---\nname: %s\ndescription: d\n---\n%s\n' "$1" "$2" > "$R/skills/$1/SKILL.md"; }
agent() { printf -- '---\nname: %s\ndescription: d\n%s---\n%s\n' "$1" "$3" "$2" > "$R/agents/$1.md"; }

# threshold, both sides of 0.8
skill alpha "$A"; skill beta "$LOW"
OUT="$(run)"; RC=$?
[ "$RC" -eq 0 ] && ok "exit 0" || bad "exit $RC"
hasnt "0.78 is not reported" "$OUT" "DUP="
has "no dups counted" "$OUT" "DUPS=0"
skill alpha "$HIGH_A"; skill beta "$HIGH_B"
OUT="$(run)"
has "0.82 is reported" "$OUT" "DUP=drift|skills/alpha/SKILL.md:5|skills/beta/SKILL.md:5|0.82"
has "one dup counted" "$OUT" "DUPS=1"

# waste: skill and the agent that preloads it
skill alpha "$A"; skill beta "Other words entirely here."
agent w "$A" 'skills:
  - alpha
'
OUT="$(run)"
has "preloaded skill pair is waste" "$OUT" "DUP=waste|agents/w.md:7|skills/alpha/SKILL.md:5|1.00"

# drift: two agents that never load together
rm "$R/agents/w.md"
agent one "$A" ''; agent two "$A" ''
skill alpha "Something unrelated to either."
OUT="$(run)"
has "unrelated agents are drift" "$OUT" "DUP=drift|agents/one.md:5|agents/two.md:5|1.00"

# intentional, and annotation without reason
agent two "<!-- prompt-audit:repeat-ok emphasis -->
$A" ''
OUT="$(run)"
has "annotated pair is intentional" "$OUT" "DUP=intentional|agents/one.md:5|agents/two.md:6|1.00"
agent two "<!-- prompt-audit:repeat-ok -->
$A" ''
OUT="$(run)"
has "no reason keeps drift" "$OUT" "DUP=drift|agents/one.md:5|agents/two.md:6|1.00"
has "no reason is reported" "$OUT" "IGNORED_ANNOTATION=agents/two.md:5"

# frontmatter and fenced code are skipped; no file is edited
agent two "\`\`\`
$A
\`\`\`" ''
OUT="$(run)"
hasnt "fenced code skipped" "$OUT" "DUP="
BEFORE="$(find "$R" -type f | sort | xargs cksum)"
run >/dev/null
[ "$BEFORE" = "$(find "$R" -type f | sort | xargs cksum)" ] && ok "no file edited" || bad "files changed"
BAD="$(run | grep -vE '^[A-Z_]+=' || true)"
[ -z "$BAD" ] && ok "stdout holds only KEY=value lines" || bad "stray stdout: $BAD"

# each sentence carries its own line: table rows and continued paragraphs
skill alpha "Other words entirely here."; skill beta "Something unrelated to either."
agent one "| Exit | Action |
|------|--------|
| 10 | Log the stderr reason in your plan comment and continue. |
| 20 | Log the stderr reason in your plan comment and continue. |" ''
rm -f "$R/agents/two.md"
OUT="$(run)"
has "table rows keep their own lines" "$OUT" "DUP=waste|agents/one.md:7|agents/one.md:8|"
agent one "Intro line here.
$A" ''
agent two "$A" ''
OUT="$(run)"
has "continued paragraph sentence keeps its line" "$OUT" "DUP=drift|agents/one.md:6|agents/two.md:5|1.00"
SELF="$(run | awk -F'|' '/^DUP=/ && $2==$3')"
[ -z "$SELF" ] && ok "no line paired with itself" || bad "self pair: $SELF"
rm -f "$R/agents/one.md" "$R/agents/two.md"

# exit codes
python3 -I "$SCRIPT" dups >/dev/null 2>&1
[ $? -eq 2 ] && ok "missing root exits 2" || bad "usage exit"
python3 -I "$SCRIPT" dups --plugin-root "$R" --config "$T/missing.json" >/dev/null 2>&1
[ $? -eq 20 ] && ok "unreadable config exits 20" || bad "config exit"
python3 -I "$SCRIPT" dups --plugin-root "$T/nope" >/dev/null 2>&1
[ $? -eq 20 ] && ok "load failure exits 20" || bad "load exit"

# real plugin runs
python3 -I "$SCRIPT" dups --plugin-root "$REPO_ROOT/claude" 2>&1 | grep -q '^OUTCOME=ok' && ok "real plugin runs" || bad "real plugin"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
