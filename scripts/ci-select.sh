#!/usr/bin/env bash
# Choose the test groups for a pull request from its changed files (#893).
# Usage: git diff --no-renames --name-only BASE...HEAD | scripts/ci-select.sh
# Prints two lines:
#   LORE=true|false             run the Lore shards
#   SQUAD=all|lore-users|none   run all squad tests, only those that use Lore, or none
# Anything this script does not know, and an empty list, selects everything.
set -u
lore=false; squad=none; seen=0
all() { lore=true; squad=all; }
while IFS= read -r f || [ -n "$f" ]; do
  [ -n "$f" ] || continue
  seen=1
  case "$f" in
    scripts/lib/*|scripts/fixtures/*|scripts/ci-*) all ;;
    claude/*|scripts/test-*.sh|LABEL_STATE_MACHINE.md) squad=all ;;
    lore/*) lore=true; [ "$squad" = all ] || squad=lore-users ;;
    # Documentation that no test reads. squad-lint.yml still checks it.
    docs/*|README.md|CHANGELOG.md|JOURNAL.md|CLAUDE.md|LICENSE|PATH_RESOLUTION.md|PLATFORM_DIFFERENCES.md|SCRIPT_CONTRACT.md) ;;
    *) all ;;
  esac
done
[ "$seen" -eq 1 ] || all
printf 'LORE=%s\nSQUAD=%s\n' "$lore" "$squad"
