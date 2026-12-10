#!/usr/bin/env bash
# Tests for scripts/plugin-release-tag.sh with fixture repos. Plain bash 3.2.
set -u
SUT="${1:-$(cd "$(dirname "$0")" && pwd)/plugin-release-tag.sh}"
fail=0; n=0
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-plugin-release-tag tmp
ok_() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok $n - $1"; else echo "not ok $n - $1 (got '$2' want '$3')"; fail=1; fi; }
d="$tmp/r"; mkdir -p "$d/lore/.claude-plugin" "$d/claude/.claude-plugin"
( cd "$d" && git init -q -b main && git config user.email t@t && git config user.name t \
  && printf '{"version":"1.0.0"}\n' > lore/.claude-plugin/plugin.json \
  && printf '{"version":"1.47.0"}\n' > claude/.claude-plugin/plugin.json && git add . && git commit -qm init )
run() { out="$(cd "$d" && bash "$SUT" "$@" 2>/dev/null)"; rc=$?; out="$(printf '%s' "$out" | tr '\n' ' ')"; }

# First release from the current state: lore 1.0.0 is tagged as is, no bump.
run --plugin lore
ok_ "first release: lore--v1.0.0 created" "$rc $out" "0 TAG=lore--v1.0.0 VERSION=1.0.0 CHANGED=yes OUTCOME=applied"
run --plugin agent-squad
ok_ "first release: agent-squad--v1.47.0 created" "$rc $out" "0 TAG=agent-squad--v1.47.0 VERSION=1.47.0 CHANGED=yes OUTCOME=applied"
run --plugin lore
ok_ "re-run: unchanged" "$rc $out" "0 TAG=lore--v1.0.0 VERSION=1.0.0 CHANGED=no OUTCOME=unchanged"
( cd "$d" && git tag -l | sort | tr '\n' ' ' ) > "$tmp/tags"
ok_ "exactly the two tags" "$(cat "$tmp/tags")" "agent-squad--v1.47.0 lore--v1.0.0 "
# After a lore bump only lore gets a new tag.
( cd "$d" && printf '{"version":"1.0.1"}\n' > lore/.claude-plugin/plugin.json && git commit -qam bump )
run --plugin lore
ok_ "lore bump: new lore tag" "$rc $out" "0 TAG=lore--v1.0.1 VERSION=1.0.1 CHANGED=yes OUTCOME=applied"
run --plugin agent-squad
ok_ "agent-squad untouched: unchanged" "$rc $out" "0 TAG=agent-squad--v1.47.0 VERSION=1.47.0 CHANGED=no OUTCOME=unchanged"
run --plugin bogus; ok_ "unknown plugin: usage" "$rc" 2
run; ok_ "missing --plugin: usage" "$rc" 2
( cd "$d" && rm lore/.claude-plugin/plugin.json && git commit -qam rm )
run --plugin lore; ok_ "manifest missing: rc 10" "$rc" 10
exit "$fail"
