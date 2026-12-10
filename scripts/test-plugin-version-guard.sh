#!/usr/bin/env bash
# Tests for scripts/plugin-version-guard.sh with fixture repos. Plain bash 3.2.
set -u
SUT="${1:-$(cd "$(dirname "$0")" && pwd)/plugin-version-guard.sh}"
fail=0; n=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-plugin-version-guard tmp
M=claude/.claude-plugin/plugin.json

setver() { # version (empty = no version key)
  mkdir -p claude/.claude-plugin
  if [ -n "$1" ]; then printf '{"name":"x","version":"%s"}\n' "$1" > "$M"
  else printf '{"name":"x"}\n' > "$M"; fi
}
mkrepo() { # dir initial-version
  mkdir -p "$1"
  ( cd "$1" && git init -q -b main && git config user.email t@t && git config user.name t \
    && setver "$2" && git add . && git commit -qm init )
}
run() { # dir args...
  local d="$1"; shift
  out="$(cd "$d" && bash "$SUT" "$@" 2>/dev/null)"; rc=$?
  out="$(printf '%s\n' "$out" | tr '\n' ' ')"
}
check() { # name expected-outcome expected-rc
  n=$((n + 1))
  case "$out" in *"OUTCOME=$2 "*) ok=1 ;; *) ok=0 ;; esac
  if [ "$ok" = 1 ] && [ "$rc" = "$3" ]; then echo "ok $n - $1"
  else echo "not ok $n - $1 (rc=$rc out='$out')"; fail=1; fi
}

# PR branched before a bump landed on main, never touches version -> pass
d="$tmp/a"; mkrepo "$d" 1.0.0
( cd "$d" && git checkout -q -b pr && echo hi > f && git add f && git commit -qm pr \
  && git checkout -q main && setver 1.1.0 && git commit -qam bump )
run "$d" --base main --head pr
check "PR branched before a bump, version untouched: pass" pass 0

# PR edits version -> fail
d="$tmp/b"; mkrepo "$d" 1.0.0
( cd "$d" && git checkout -q -b pr && setver 9.9.9 && git commit -qam hand )
run "$d" --base main --head pr
check "PR edits version: fail" fail 10

# chore/plugin-v head -> skip (even though it edits the version)
run "$d" --base main --head pr --head-branch chore/plugin-v9.9.9
check "bump branch: skip" skip 0

# base without version -> skip
d="$tmp/c"; mkrepo "$d" ""
( cd "$d" && git checkout -q -b pr && setver 1.0.0 && git commit -qam add )
run "$d" --base main --head pr
check "base without version: skip" skip 0

# manifest absent at merge-base -> skip
d="$tmp/e"; mkrepo "$d" 1.0.0
( cd "$d" && git rm -q "$M" && git commit -qm rm && git checkout -q -b pr \
  && setver 1.0.0 && git add . && git commit -qm add )
run "$d" --base main --head pr
check "manifest absent at merge-base: skip" skip 0

# usage error
run "$tmp/a"
n=$((n + 1))
if [ "$rc" = 2 ]; then echo "ok $n - missing --base: usage"; else echo "not ok $n - rc=$rc"; fail=1; fi
# --- per plugin (#600) ---
L=lore/.claude-plugin/plugin.json
# lore manifest created by a PR (absent on the base): allowed
d="$tmp/l1"; mkrepo "$d" 1.0.0
( cd "$d" && git checkout -q -b pr && mkdir -p lore/.claude-plugin && printf '{"name":"lore","version":"1.0.0"}\n' > "$L" \
  && git add . && git commit -qm lore )
run "$d" --base main --head pr --plugin lore
check "lore manifest created: skip" skip 0
# later hand edit of the lore version: refused
( cd "$d" && git checkout -q main && git merge -q pr && git checkout -q -b pr2 \
  && printf '{"name":"lore","version":"1.0.1"}\n' > "$L" && git commit -qam hand )
run "$d" --base main --head pr2 --plugin lore
check "lore version hand edit: fail" fail 10
# editing the claude version is not a lore finding
run "$d" --base main --head pr2 --plugin agent-squad
check "lore edit is not an agent-squad finding: pass" pass 0
run "$d" --base main --head pr --plugin bogus
n=$((n + 1)); if [ "$rc" = 2 ]; then echo "ok $n - unknown plugin: usage"; else echo "not ok $n - rc=$rc"; fail=1; fi

# --- tag check (#600) ---
mktag() { # dir manifest-version marketplace-json [tag...]
  local dd="$1" v="$2" mk="$3"; shift 3
  mkdir -p "$dd"
  ( cd "$dd" && git init -q -b main && git config user.email t@t && git config user.name t \
    && mkdir -p lore/.claude-plugin .claude-plugin \
    && printf '{"name":"lore","version":"%s"}\n' "$v" > "$L" && printf '%s\n' "$mk" > .claude-plugin/marketplace.json \
    && git add . && git commit -qm init && for t in "$@"; do git tag "$t"; done )
}
MK_OK='{"plugins":[{"name":"agent-squad","source":"./claude"},{"name":"lore","source":"./lore"}]}'
tagcheck() { out="$(cd "$1" && bash "$SUT" --check-tag --plugin lore 2>/dev/null)"; rc=$?; out="$(printf '%s\n' "$out" | tr '\n' ' ')"; }
mktag "$tmp/t1" 1.0.1 "$MK_OK" lore--v1.0.0
tagcheck "$tmp/t1"
case "$out" in *"OUTCOME=fail "*"1.0.0"*"1.0.1"*|*"OUTCOME=fail "*"1.0.1"*"1.0.0"*) ok=1 ;; *) ok=0 ;; esac
n=$((n + 1)); if [ "$rc" = 1 ] && [ "$ok" = 1 ]; then echo "ok $n - tag 1.0.0 vs manifest 1.0.1: fail naming both"; else echo "not ok $n - rc=$rc out='$out'"; fail=1; fi
mktag "$tmp/t2" 1.0.0 "$MK_OK" lore--v1.0.0
tagcheck "$tmp/t2"
n=$((n + 1)); if [ "$rc" = 0 ]; then case "$out" in *"OUTCOME=pass "*) echo "ok $n - tag, manifest and marketplace agree: pass" ;; *) echo "not ok $n - $out"; fail=1 ;; esac; else echo "not ok $n - rc=$rc out='$out'"; fail=1; fi
mktag "$tmp/t3" 1.0.0 "$MK_OK" lore--v1.0.0 lore--v0.9.0 lore--v1.0.10
tagcheck "$tmp/t3"
n=$((n + 1)); if [ "$rc" = 1 ]; then echo "ok $n - latest tag is the highest version (1.0.10), not the lexical one"; else echo "not ok $n - rc=$rc out='$out'"; fail=1; fi
mktag "$tmp/t4" 1.0.0 '{"plugins":[{"name":"agent-squad","source":"./claude"}]}' lore--v1.0.0
tagcheck "$tmp/t4"
n=$((n + 1)); if [ "$rc" = 1 ]; then echo "ok $n - marketplace without lore entry: fail"; else echo "not ok $n - rc=$rc out='$out'"; fail=1; fi
mktag "$tmp/t5" 1.0.0 "$MK_OK"
tagcheck "$tmp/t5"
n=$((n + 1)); if [ "$rc" = 1 ]; then echo "ok $n - no tag at all: fail"; else echo "not ok $n - rc=$rc out='$out'"; fail=1; fi
exit "$fail"
