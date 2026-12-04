#!/usr/bin/env bash
# Compatibility stub (#590): path-resolve.sh moved to lore/hooks/. Runs it with the same
# arguments. Removed by D7.
exec "$(cd "$(dirname "$0")/../../lore/hooks" && pwd)/path-resolve.sh" "$@"
