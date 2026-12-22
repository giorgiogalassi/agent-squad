#!/usr/bin/env bash
# Tests for claude/modules/readiness/hooks/chisel-areas.py (check-config), the
# chisel.areas keys in chisel-config-validate.py and lint check 27. Fixture-only.
# Usage: scripts/test-chisel-areas.sh   (bash 3.2, needs python3)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-chisel-areas TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
CA="$REPO_ROOT/claude/modules/readiness/hooks/chisel-areas.py"
FX="$REPO_ROOT/scripts/fixtures/areas/config-13.json"

# mut <python statement on c (the config dict)> -> path of the mutated fixture copy
mut() {
  python3 -I - "$FX" "$TMP/m.json" "$1" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
exec(sys.argv[3])
json.dump(c, open(sys.argv[2], "w"))
PY
  echo "$TMP/m.json"
}
# refuses <name> <python stmt> <stderr substring>
refuses() {
  local f out rc
  f="$(mut "$2")"
  out="$(python3 -I "$CA" check-config --config "$f" 2>&1 >/dev/null)"; rc=$?
  if [ "$rc" = 10 ] && printf '%s' "$out" | grep -qF -- "$3"; then ok "$1"; else bad "$1: rc=$rc out=$out"; fi
}

out="$(python3 -I "$CA" check-config --config "$FX" 2>&1)"; rc=$?
if [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx 'AREAS=13' && printf '%s\n' "$out" | grep -qx 'MAX_PER_ISSUE=2'; then ok "13-area fixture: exit 0, AREAS=13, MAX_PER_ISSUE=2"; else bad "13-area fixture: rc=$rc $out"; fi

printf '{"chisel":{"mode":"detached"}}' > "$TMP/off.json"
out="$(python3 -I "$CA" check-config --config "$TMP/off.json" 2>&1)"; rc=$?
if [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx 'AREAS=0'; then ok "absent areas block: feature off, AREAS=0"; else bad "absent block: rc=$rc $out"; fi

refuses "label 'bug' refused" 'c["chisel"]["areas"]["items"][0]["label"]="bug"' "items[0].label"
refuses "label 'enhancement' refused" 'c["chisel"]["areas"]["items"][0]["label"]="enhancement"' "enhancement"
refuses "label 'breaking-change' refused" 'c["chisel"]["areas"]["items"][0]["label"]="breaking-change"' "breaking-change"
refuses "label equal to review_label refused" 'c["chisel"]["review_label"]="area:okf"; c["chisel"]["areas"]["items"][1]["label"]="area:okf"; c["chisel"]["areas"]["items"][0]["label"]="area:other"' "reserved label name"
refuses "label equal to a state label refused" 'c["chisel"]["areas"]["items"][0]["label"]="in-progress"' "in-progress"
refuses "label without the area: prefix refused" 'c["chisel"]["areas"]["items"][0]["label"]="decisions"' "area:"
refuses "duplicate label (case-insensitive) refused" 'c["chisel"]["areas"]["items"][1]["label"]=c["chisel"]["areas"]["items"][0]["label"].upper()' "duplicate"
refuses "color with # refused" 'c["chisel"]["areas"]["items"][0]["color"]="#5319e7"' "#5319e7"
refuses "101-character description refused" 'c["chisel"]["areas"]["items"][0]["description"]="x"*101' "items[0].description"
refuses "max_per_issue 0 refused" 'c["chisel"]["areas"]["max_per_issue"]=0' "max_per_issue"
refuses "max_per_issue string refused" 'c["chisel"]["areas"]["max_per_issue"]="2"' "max_per_issue"
refuses "empty title refused" 'c["chisel"]["areas"]["items"][0]["title"]=""' "items[0].title"
refuses "missing apply_when refused" 'del c["chisel"]["areas"]["items"][0]["apply_when"]' "items[0].apply_when"
refuses "missing description refused" 'del c["chisel"]["areas"]["items"][0]["description"]' "items[0].description"
refuses "unknown item key refused" 'c["chisel"]["areas"]["items"][0]["colour"]="x"' "colour"
refuses "areas not an object refused" 'c["chisel"]["areas"]=[]' "chisel.areas"
refuses "areas null refused" 'c["chisel"]["areas"]=None' "chisel.areas: expected an object"
refuses "label with trailing space refused" 'c["chisel"]["areas"]["items"][0]["label"]="area:x "' "whitespace"
refuses "label with leading space refused" 'c["chisel"]["areas"]["items"][0]["label"]=" area:x"' "whitespace"
refuses "label with internal space refused" 'c["chisel"]["areas"]["items"][0]["label"]="area:x y"' "whitespace"

python3 -I "$CA" check-config --config "$TMP/missing.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 20 ] && ok "unreadable config exits 20" || bad "unreadable config: rc=$rc"
python3 -I "$CA" check-config >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "missing --config exits 2" || bad "missing --config: rc=$rc"
python3 -I "$CA" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "no verb exits 2" || bad "no verb: rc=$rc"

# The validator keeps chisel.areas under --prune and reports unknown keys.
vout="$(python3 -I - "$REPO_ROOT" "$FX" <<'PY'
import importlib.util, json, sys
from pathlib import Path
root, fx = Path(sys.argv[1]), json.load(open(sys.argv[2]))
spec = importlib.util.spec_from_file_location("v", root / "claude/modules/readiness/hooks/chisel-config-validate.py")
v = importlib.util.module_from_spec(spec); spec.loader.exec_module(v)
schema = v.parse_schema(root / "claude/modules/readiness/skills/chisel/SKILL.md")
print("valid:", [x["message"] for x in v.validate_config(fx, schema)[0]])
before = json.dumps(fx, sort_keys=True)
viol, _ = v.validate_config(fx, schema)
v.prune_config(fx, viol)
print("unchanged:", json.dumps(fx, sort_keys=True) == before)
fx["chisel"]["areas"]["items"][0]["colour"] = "x"
fx["chisel"]["areas"]["bogus"] = 1
viol, _ = v.validate_config(fx, schema)
print("msgs:", [x["message"] for x in viol])
print("removed:", v.prune_config(fx, viol))
print("after:", [x["message"] for x in v.validate_config(fx, schema)[0]], "colour" in fx["chisel"]["areas"]["items"][0])
for mode in ("detached", "connected"):
    print(mode, "areas allowed:", "areas" in schema[mode]["allowed"])
PY
)"
echo "$vout" | grep -q '^valid: \[\]$' && ok "validator: valid areas block is clean" || bad "validator valid: $vout"
echo "$vout" | grep -q '^unchanged: True$' && ok "validator: prune leaves a valid areas block unchanged" || bad "validator prune: $vout"
echo "$vout" | grep -q 'items\[0\].colour: unknown key' && ok "validator: unknown item key colour reported" || bad "validator colour: $vout"
echo "$vout" | grep -q 'chisel.areas.bogus: unknown key' && ok "validator: unknown areas key reported" || bad "validator bogus: $vout"
echo "$vout" | grep -q '^after: \[\] False$' && ok "validator: prune removes the unknown item key" || bad "validator after prune: $vout"
echo "$vout" | grep -q 'detached areas allowed: True' && echo "$vout" | grep -q 'connected areas allowed: True' && ok "areas allowed in both modes" || bad "areas allowed: $vout"

# The configuration-flow fences write no areas key.
if python3 -I - "$REPO_ROOT/claude/modules/readiness/skills/chisel/SKILL.md" <<'PY'
import json, re, sys
t = open(sys.argv[1]).read()
sec = re.search(r"^## Configuration flow\n(.*?)(?=^## |\Z)", t, re.S | re.M).group(1)
blocks = re.findall(r"```json\n(.*?)```", sec, re.S)
sys.exit(1 if len(blocks) != 2 or any("areas" in json.loads(b)["chisel"] for b in blocks) else 0)
PY
then ok "configuration flow fences carry no areas key"; else bad "configuration flow fences carry no areas key"; fi

# Lint check 27: pristine passes, a fixture breaking the schema fails.
mkfix() {
  mkdir -p "$1/scripts/fixtures" "$1/.claude-plugin"
  cp -R "$REPO_ROOT/claude" "$1/claude"; cp -R "$REPO_ROOT/lore" "$1/lore"
  cp "$REPO_ROOT/.claude-plugin/marketplace.json" "$1/.claude-plugin/"
  cp "$REPO_ROOT/scripts/lint-allowlist-1b.txt" "$REPO_ROOT"/scripts/test-squad-labels.sh "$REPO_ROOT"/scripts/test-squad-readiness.sh "$1/scripts/"
  cp -R "$REPO_ROOT/scripts/lib" "$1/scripts/lib"; cp -R "$REPO_ROOT/scripts/fixtures/areas" "$1/scripts/fixtures/areas"
  cp "$REPO_ROOT"/*.md "$1/" 2>/dev/null
  return 0
}
sec27() { bash "$REPO_ROOT/scripts/squad-lint.sh" --repo-root "$1" 2>&1 | sed -n -E '/== 27/,/== summary|^$/p'; }
mkfix "$TMP/a"
sec27 "$TMP/a" | grep -q '\[ok\]' && ! sec27 "$TMP/a" | grep -q '\[FAIL\]' && ok "lint 27 passes on the pristine fixture" || bad "lint 27 pristine: $(sec27 "$TMP/a")"
mkfix "$TMP/b"
python3 -I - "$TMP/b/scripts/fixtures/areas/config-13.json" <<'PY'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c["chisel"]["areas"]["items"][0]["title"] = 7
json.dump(c, open(p, "w"))
PY
sec27 "$TMP/b" | grep -q 'does not match' && ok "lint 27 fails when the fixture breaks the schema" || bad "lint 27 broken fixture: $(sec27 "$TMP/b")"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
