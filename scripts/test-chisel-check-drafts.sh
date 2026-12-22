#!/usr/bin/env bash
# Tests for the check-drafts verb of claude/modules/readiness/hooks/chisel-areas.py. Fixture-only.
# Usage: scripts/test-chisel-check-drafts.sh   (bash 3.2, needs python3)
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-chisel-check-drafts TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
CA="$REPO_ROOT/claude/modules/readiness/hooks/chisel-areas.py"
FX="$REPO_ROOT/scripts/fixtures/areas/config-13.json"

# Config: the 13-area fixture plus config, privacy, ci-release.
python3 -I - "$FX" "$TMP/cfg.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
for n in ("config", "privacy", "ci-release"):
    c["chisel"]["areas"]["items"].append({"label": "area:" + n, "title": n, "description": "the " + n + " area", "apply_when": "x", "color": "0e8a16"})
json.dump(c, open(sys.argv[2], "w"))
PY

# mk <dir> <Dn>=<description with \n> ... : write draft files
mk() {
  local d="$1"; shift
  rm -rf "$d"; mkdir -p "$d"
  local a
  for a in "$@"; do
    python3 -I - "$d" "${a%%=*}" "${a#*=}" <<'PY'
import json, sys
d, k, desc = sys.argv[1:4]
json.dump({"key": k, "title": "t " + k, "description": desc.replace("\\n", "\n")}, open("%s/%s.json" % (d, k), "w"))
PY
  done
}
run() { python3 -I "$CA" check-drafts --config "${CFG:-$TMP/cfg.json}" --batch-dir "$1" "${@:2}"; }
nfiles() { find "$1" \( -name '*.areas' -o -name labels.tsv \) | wc -l | tr -d ' '; }
# refused <name> <stderr substring> <dir>
refused() {
  local out rc
  out="$(run "$3" 2>&1 >/dev/null)"; rc=$?
  if [ "$rc" = 10 ] && printf '%s' "$out" | grep -qF -- "$2" && [ "$(nfiles "$3")" = 0 ]; then ok "$1"; else bad "$1: rc=$rc out=$out files=$(nfiles "$3")"; fi
}

B="$TMP/b1"
mk "$B" 'D1=container' 'D2=Kind: behaviour\nArea: okf' 'D3=Kind: fix\nArea: plugin-boundary, ci-release'
out="$(run "$B" 2>&1)"; rc=$?
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx 'OUTCOME=applied' && printf '%s\n' "$out" | grep -qx 'DRAFTS_CHECKED=2' \
  && printf '%s\n' "$out" | grep -qx 'DRAFTS_NONE=0' && printf '%s\n' "$out" | grep -qx 'LABELS=3' && printf '%s\n' "$out" | grep -qx 'CHANGED=yes' \
  && ok "valid batch: applied, 2 checked, 3 labels (container skipped)" || bad "valid batch: rc=$rc $out"
[ "$(cat "$B/D2.areas")" = "area:okf" ] && ok "D2.areas holds area:okf" || bad "D2.areas"
[ "$(cat "$B/D3.areas")" = "$(printf 'area:plugin-boundary\narea:ci-release')" ] && ok "D3.areas holds both labels" || bad "D3.areas"
[ "$(wc -l < "$B/labels.tsv" | tr -d ' ')" = 3 ] && grep -q "$(printf 'area:ci-release\t0e8a16\tthe ci-release area')" "$B/labels.tsv" && ok "labels.tsv has 3 lines with color and description" || bad "labels.tsv: $(cat "$B/labels.tsv")"
[ ! -e "$B/D1.areas" ] && ok "container D1 gets no .areas file" || bad "D1.areas exists"

# The documented order (SKILL.md): Area directly after Kind, then Breaking/Size/Premises/Reason.
B="$TMP/b5"; mk "$B" 'D2=Body\nKind: behaviour\nArea: okf\nBreaking: yes\nSize: large\nPremises: P1 (trigger a:1; state a:2)\nReason: x'
out="$(run "$B" 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$B/D2.areas")" = "area:okf" ] && ok "documented line order passes" || bad "documented order: rc=$rc $out"
B="$TMP/r9"; mk "$B" 'D2=Kind: behaviour\nSize: large\nArea: okf'
refused "Size between Kind and Area refused" "D2: missing" "$B"

B="$TMP/b2"; mk "$B" 'D2=Kind: fix\nArea: area:okf'
run "$B" >/dev/null 2>&1; [ "$(cat "$B/D2.areas")" = "area:okf" ] && ok "full label normalised" || bad "full label"

B="$TMP/b3"; mk "$B" 'D2=Kind: fix\nArea: none' 'D3=Kind: fix\nArea: okf'
out="$(run "$B" --out "$TMP/out3" 2>&1)"
[ -f "$TMP/out3/D2.areas" ] && [ ! -s "$TMP/out3/D2.areas" ] && printf '%s\n' "$out" | grep -qx 'DRAFTS_NONE=1' && [ ! -e "$B/D3.areas" ] && ok "none gives an empty file; --out honoured" || bad "none/out: $out"

B="$TMP/b4"; mk "$B" 'D2=Kind: fix\nArea: none'
out="$(run "$B" 2>&1)"; printf '%s\n' "$out" | grep -qx 'LABELS=0' && [ -f "$B/labels.tsv" ] && [ ! -s "$B/labels.tsv" ] && ok "only none: empty labels.tsv still written" || bad "only none: $out"

B="$TMP/r1"; mk "$B" 'D2=Kind: fix\nArea: okf' 'D3=Kind: fix\nArea: nope'
refused "unknown name refused, names draft and value, no files" "D3: unknown area 'nope'" "$B"
B="$TMP/r2"; mk "$B" 'D2=Kind: fix\nArea: okf, config, privacy'
refused "more than max_per_issue refused" "D2" "$B"
B="$TMP/r3"; mk "$B" 'D2=Kind: fix\nArea: none, okf'
refused "none with another name refused" "none" "$B"
B="$TMP/r4"; mk "$B" 'D2=Kind: fix\nArea: okf, okf'
refused "duplicate refused" "duplicate" "$B"
B="$TMP/r5"; mk "$B" 'D1=container' 'D2=Kind: fix\nbody'
refused "Kind without Area refused" "D2: missing" "$B"
B="$TMP/r6"; mk "$B" 'D2=Kind: fix\nArea: OKF'
refused "uppercase name refused" "'OKF'" "$B"
B="$TMP/r7"; mk "$B" 'D2=Kind: fix\nArea: okf,'
refused "empty name refused" "D2" "$B"
B="$TMP/r8"; mk "$B" 'D2=Kind: fix\nArea: okf'; printf '{bad' > "$B/D3.json"
refused "unparseable draft refused" "D3" "$B"

B="$TMP/c1"; mk "$B" 'D2=Kind: fix\nArea: gone' 'D3=Kind: fix\nArea: okf'
printf '{"batch_id":"c1","created":{"D2":{"key":"#1","url":"u"}}}' > "$B/created.json"
out="$(run "$B" 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ ! -e "$B/D2.areas" ] && [ -f "$B/D3.areas" ] && printf '%s\n' "$out" | grep -qx 'DRAFTS_CHECKED=1' && ok "created draft skipped despite stale Area" || bad "created skip: rc=$rc $out"

B="$TMP/o1"; mk "$B" 'D2=Kind: fix\nArea: whatever'
printf '{"chisel":{"mode":"detached"}}' > "$TMP/off.json"
out="$(CFG="$TMP/off.json" run "$B" 2>&1)"; rc=$?
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx 'DRAFTS_CHECKED=0' && printf '%s\n' "$out" | grep -qx 'OUTCOME=unchanged' && printf '%s\n' "$out" | grep -qx 'CHANGED=no' && [ "$(nfiles "$B")" = 0 ] && ok "areas off: exit 0, nothing written" || bad "areas off: rc=$rc $out"
python3 -I - "$TMP/off.json" <<'PY'
import json, sys
json.dump({"chisel": {"areas": {"items": []}}}, open(sys.argv[1], "w"))
PY
out="$(CFG="$TMP/off.json" run "$B" 2>&1)"; rc=$?
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx 'DRAFTS_CHECKED=0' && [ "$(nfiles "$B")" = 0 ] && ok "items: [] is off" || bad "empty items: rc=$rc $out"

B="$TMP/o2"; mk "$B" 'D1=container'
out="$(run "$B" 2>&1)"; rc=$?
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx 'OUTCOME=unchanged' && [ "$(nfiles "$B")" = 0 ] && ok "no draft with Kind: unchanged, no files" || bad "no kind: rc=$rc $out"

python3 -I - "$TMP/bad.json" <<'PY'
import json, sys
json.dump({"chisel": {"areas": {"items": [{"label": "bug", "title": "t", "description": "d", "apply_when": "w"}]}}}, open(sys.argv[1], "w"))
PY
B="$TMP/e1"; mk "$B" 'D2=Kind: fix\nArea: okf'
CFG="$TMP/bad.json" run "$B" >/dev/null 2>&1; rc=$?
[ "$rc" = 10 ] && ok "invalid config refused first (exit 10)" || bad "invalid config: rc=$rc"
run "$TMP/nodir" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "missing batch dir exits 2" || bad "missing batch dir: rc=$rc"
python3 -I "$CA" check-drafts --config "$TMP/cfg.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "missing --batch-dir exits 2" || bad "missing --batch-dir: rc=$rc"

B="$TMP/e2"; mk "$B" 'D1=Kind: fix\nArea: okf'
printf '{not json' > "$B/D2.json"
printf '{"batch_id":"c1","created":{"D2":{"key":"#2","url":"u"}}}' > "$B/created.json"
run "$B" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "unreadable draft of an already created issue is skipped" || bad "corrupt created draft: rc=$rc"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
