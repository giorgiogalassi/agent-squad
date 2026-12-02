#!/usr/bin/env bash
# trackers/github/preflight.sh <config|-> [<owner>/<number>...] (#542)
# Checks before create-ticket creates anything, so a batch never stops halfway for a reason that was
# known up front: gh on the PATH and logged in, gh >= 2.95.0 (`--parent` and `--blocked-by`), and, per
# project given, the `project` token scope and the project reachable. Reads only.
# Stdout REASON= on failure. Exit 0 ready, 20 a check failed.

. "$(dirname "${BASH_SOURCE[0]}")/../../squad-common.sh"
shift
fail20() { squad_emit REASON "$1"; squad_fail 20 "$2"; }

command -v gh >/dev/null 2>&1 || fail20 gh-missing "preflight: gh not found"
AUTH="$(gh auth status 2>&1)" || fail20 gh-not-logged-in "preflight: gh auth status failed; run gh auth login"
VER="$(gh --version 2>/dev/null | sed -n -E '1s/^gh version ([0-9]+\.[0-9]+\.[0-9]+).*/\1/p')"
[ -n "$VER" ] || fail20 gh-version "preflight: cannot read the gh version"
LOW="$(printf '%s\n%s\n' 2.95.0 "$VER" | sort -t. -k1,1n -k2,2n -k3,3n | head -n 1)"
[ "$LOW" = 2.95.0 ] || fail20 gh-version "preflight: gh $VER is older than 2.95.0 (needed for --parent and --blocked-by)"
if [ $# -gt 0 ]; then
  printf '%s\n' "$AUTH" | grep -i 'token scopes' | grep -q "project" \
    || fail20 project-scope "preflight: the gh token lacks the project scope; run gh auth refresh -s project"
fi
for p in "$@"; do
  gh project view "${p#*/}" --owner "${p%%/*}" >/dev/null 2>&1 \
    || fail20 project-unreachable "preflight: project $p not reachable"
done
exit 0
