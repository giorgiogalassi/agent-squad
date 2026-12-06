#!/usr/bin/env bash
# lore-shim.sh -- a working Lore shim for scripts/test-*.sh fixtures (#594). Source it.
#   . "$(dirname "$0")/lib/lore-shim.sh"
#   test_lore_shim <plugin-dir> [<xdg-dir>]   plugin-dir holds hooks/lore (and lore/hooks/)
# Exports XDG_DATA_HOME so `squad-lore` finds <xdg-dir>/lore/bin/lore. Plain bash 3.2.
test_lore_shim() {
  local pd="$1" xdg="${2:-${TMPDIR:-/tmp}/lore-xdg.$$}"
  mkdir -p "$xdg/lore/bin"
  printf '#!/bin/sh\nLORE_PLUGIN_DIR='"'%s'"'\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$pd" > "$xdg/lore/bin/lore"
  chmod 755 "$xdg/lore/bin/lore"
  export XDG_DATA_HOME="$xdg"
}
