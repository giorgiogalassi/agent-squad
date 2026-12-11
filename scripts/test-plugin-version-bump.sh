#!/usr/bin/env bash
# Tests for scripts/plugin-version-bump.sh. Plain bash 3.2.
set -u
SUT="${1:-$(cd "$(dirname "$0")" && pwd)/plugin-version-bump.sh}"
fail=0; n=0
check() { # name expected-stdout expected-exit version labels
  n=$((n + 1))
  out="$(bash "$SUT" --version "$4" --labels "$5" 2>/dev/null)"; rc=$?
  out="$(printf '%s\n' "$out" | tr '\n' ' ')"
  if [ "$rc" = "$3" ] && [ "$out" = "$2" ]; then echo "ok $n - $1"
  else echo "not ok $n - $1 (rc=$rc out='$out')"; fail=1; fi
}
check "breaking-change -> major"   "BUMP=major NEW_VERSION=2.0.0 CHANGED=yes OUTCOME=applied " 0 1.4.7 breaking-change
check "enhancement -> minor"       "BUMP=minor NEW_VERSION=1.5.0 CHANGED=yes OUTCOME=applied " 0 1.4.7 enhancement
check "bug -> patch"               "BUMP=patch NEW_VERSION=1.4.8 CHANGED=yes OUTCOME=applied " 0 1.4.7 bug
check "breaking wins over all"     "BUMP=major NEW_VERSION=2.0.0 CHANGED=yes OUTCOME=applied " 0 1.4.7 "bug,enhancement,breaking-change"
check "enhancement wins over bug"  "BUMP=minor NEW_VERSION=1.5.0 CHANGED=yes OUTCOME=applied " 0 1.4.7 "bug,enhancement"
check "documentation only: none"   "BUMP=none NEW_VERSION=1.4.7 CHANGED=no OUTCOME=unchanged " 0 1.4.7 documentation
check "no labels: none"            "BUMP=none NEW_VERSION=1.4.7 CHANGED=no OUTCOME=unchanged " 0 1.4.7 ""
check "docs plus bug -> patch"     "BUMP=patch NEW_VERSION=1.4.8 CHANGED=yes OUTCOME=applied " 0 1.4.7 "documentation,bug"
check "no substring match"         "BUMP=none NEW_VERSION=1.0.0 CHANGED=no OUTCOME=unchanged " 0 1.0.0 "bugfix,enhancements"
check "patch reaches double digits" "BUMP=patch NEW_VERSION=1.0.10 CHANGED=yes OUTCOME=applied " 0 1.0.9 bug
check "minor resets patch"         "BUMP=minor NEW_VERSION=0.3.0 CHANGED=yes OUTCOME=applied " 0 0.2.9 enhancement
check "malformed: two parts" " " 10 1.0 bug
check "malformed: four parts" " " 10 1.0.0.1 bug
check "malformed: prerelease" " " 10 1.0.0-rc1 bug
check "malformed: empty" " " 10 "" bug
n=$((n + 1))
bash "$SUT" --labels bug >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then echo "ok $n - missing --version: usage"; else echo "not ok $n - usage rc=$rc"; fail=1; fi
n=$((n + 1))
bash "$SUT" --version 1.0.0 --labels bug --bogus >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then echo "ok $n - unknown arg: usage"; else echo "not ok $n - unknown rc=$rc"; fail=1; fi

# Changelog entry (#579): scripts/plugin-changelog.sh
CL="$(cd "$(dirname "$0")" && pwd)/plugin-changelog.sh"
[ -f "$CL" ] || CL="$(dirname "$SUT")/plugin-changelog.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/plugin-changelog-test.XXXXXX")"; trap 'rm -rf "$T"' EXIT   # lint:tmp-ok
mkcl() { printf '# Changelog\n\nIntro line.\n\n## 1.25.0 \xe2\x80\x94 2026-12-03\n\n### Added\n\n- old (#538)\n' > "$T/CHANGELOG.md"; }
cl() { out="$(bash "$CL" --file "$T/CHANGELOG.md" --date 2026-12-04 "$@" 2>/dev/null)"; rc=$?; }
ok_() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok $n - $1"; else echo "not ok $n - $1 (got '$2' want '$3')"; fail=1; fi; }
mkcl; cl --version 1.25.1 --labels bug --title "Fix the thing" --pr 600 --issues "590,591"
ok_ "changelog bug: applied" "$rc $(printf '%s' "$out" | tr '\n' ' ')" "0 OUTCOME=applied CHANGED=yes SECTION=Fixed"
grep -q '^## 1.25.1 .* 2026-12-04$' "$T/CHANGELOG.md"; ok_ "changelog bug: heading" "$?" 0
sed -n '/^## 1.25.1/,/^## 1.25.0/p' "$T/CHANGELOG.md" | grep -q '^### Fixed'; ok_ "changelog bug: Fixed section" "$?" 0
grep -q '^- Fix the thing (#600; closes #590, #591)$' "$T/CHANGELOG.md"; ok_ "changelog bug: line" "$?" 0
[ "$(grep -n '^## 1.25.1' "$T/CHANGELOG.md" | cut -d: -f1)" -lt "$(grep -n '^## 1.25.0' "$T/CHANGELOG.md" | cut -d: -f1)" ]; ok_ "changelog: newest first" "$?" 0
grep -q '^Intro line.$' "$T/CHANGELOG.md"; ok_ "changelog: intro kept" "$?" 0
mkcl; cl --version 1.26.0 --labels "documentation,enhancement" --title "Add x" --pr 601
ok_ "changelog enhancement: Added" "$(printf '%s' "$out" | tr '\n' ' ')" "OUTCOME=applied CHANGED=yes SECTION=Added"
grep -q '^- Add x (#601)$' "$T/CHANGELOG.md"; ok_ "changelog enhancement: line without issues" "$?" 0
mkcl; cl --version 2.0.0 --labels "bug,breaking-change" --title "Drop y" --pr 602 --issues 5
ok_ "changelog breaking: Changed" "$(printf '%s' "$out" | tr '\n' ' ')" "OUTCOME=applied CHANGED=yes SECTION=Changed"
grep -q '^- \*\*Breaking:\*\* Drop y (#602; closes #5)$' "$T/CHANGELOG.md"; ok_ "changelog breaking: marked" "$?" 0
mkcl; printf '\n## 1.25.1 \xe2\x80\x94 2026-12-04\n\nhand written\n' >> "$T/CHANGELOG.md"; cp "$T/CHANGELOG.md" "$T/before"
cl --version 1.25.1 --labels bug --title "Fix" --pr 603
ok_ "changelog existing heading: unchanged" "$(printf '%s' "$out" | tr '\n' ' ')" "OUTCOME=unchanged CHANGED=no SECTION="
cmp -s "$T/CHANGELOG.md" "$T/before"; ok_ "changelog existing heading: file identical" "$?" 0
mkcl; cp "$T/CHANGELOG.md" "$T/before"; cl --version 1.25.1 --labels documentation --title "Docs" --pr 604
ok_ "changelog no label: unchanged" "$(printf '%s' "$out" | tr '\n' ' ')" "OUTCOME=unchanged CHANGED=no SECTION="
cmp -s "$T/CHANGELOG.md" "$T/before"; ok_ "changelog no label: file identical" "$?" 0
cl --version 1.25.1 --labels bug --title Fix; ok_ "changelog missing --pr: usage" "$rc" 2
cl --version 1.x --labels bug --title Fix --pr 1; ok_ "changelog malformed version" "$rc" 10
bash "$CL" --file "$T/nope.md" --date d --version 1.0.1 --labels bug --title t --pr 1 >/dev/null 2>&1; ok_ "changelog missing file" "$?" 10
# Targets mode (#600)
tg() { out="$(printf '%s\n' "$1" | bash "$SUT" --files-from - "${@:2}" 2>/dev/null)"; rc=$?; out="$(printf '%s' "$out" | tr '\n' ' ')"; }
tg "lore/hooks/lore"; ok_ "targets: only lore/" "$rc $out" "0 TARGETS=lore CHANGED=yes OUTCOME=applied"
tg "claude/skills/x/SKILL.md"; ok_ "targets: only claude/" "$rc $out" "0 TARGETS=agent-squad CHANGED=yes OUTCOME=applied"
tg "$(printf 'claude/a\nlore/b\nREADME.md')"; ok_ "targets: both" "$rc $out" "0 TARGETS=agent-squad lore CHANGED=yes OUTCOME=applied"
tg "README.md"; ok_ "targets: neither" "$rc $out" "0 TARGETS= CHANGED=no OUTCOME=unchanged"
tg "$(printf 'claude/a\nlore/b')" --skip lore; ok_ "targets: lore skipped on first release" "$rc $out" "0 TARGETS=agent-squad CHANGED=yes OUTCOME=applied"
tg "lore/b" --skip lore; ok_ "targets: only lore, skipped" "$rc $out" "0 TARGETS= CHANGED=no OUTCOME=unchanged"
tg "scripts/loremaster.sh"; ok_ "targets: no prefix match" "$rc $out" "0 TARGETS= CHANGED=no OUTCOME=unchanged"
tg "$(printf 'claude/a\nlore/b')" --tags ""; ok_ "targets: no tags yet, nothing bumped" "$rc $out" "0 TARGETS= CHANGED=no OUTCOME=unchanged"
tg "$(printf 'claude/a\nlore/b')" --tags "lore--v1.0.0"; ok_ "targets: only lore tagged, agent-squad skipped" "$rc $out" "0 TARGETS=lore CHANGED=yes OUTCOME=applied"
tg "$(printf 'claude/a\nlore/b')" --tags "$(printf 'lore--v1.0.0\nagent-squad--v1.47.0')"; ok_ "targets: both tagged, both bumped" "$rc $out" "0 TARGETS=agent-squad lore CHANGED=yes OUTCOME=applied"
exit "$fail"
