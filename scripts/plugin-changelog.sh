#!/usr/bin/env bash
# Add the CHANGELOG.md entry for an automatic plugin bump (#579).
# Used by .github/workflows/plugin-version.yml, in the same PR as the plugin.json bump.
#
# Usage: scripts/plugin-changelog.sh --file CHANGELOG.md --version X.Y.Z --date YYYY-MM-DD \
#          --labels "a,b" --title "<source PR title>" --pr N [--issues "1,2"]
#
# The entry goes under `## X.Y.Z — <date>` (new heading above the newest release), in the
# section the highest label picks: breaking-change -> Changed (marked breaking),
# enhancement -> Added, bug -> Fixed. One line: title, source PR, closing issues.
# A heading for X.Y.Z that already exists (hand-written entry) is left alone, and so is
# a label set with no bump label.
#
# Stdout (SCRIPT_CONTRACT.md): OUTCOME=applied|unchanged, CHANGED=yes|no, SECTION=<name or empty>
# Exit: 0 ok (including unchanged), 2 usage error, 10 file missing or malformed version.
set -u

file="" version="" date="" labels="" title="" pr="" issues=""
while [ $# -gt 0 ]; do
  case "$1" in
    --file|--version|--date|--labels|--title|--pr|--issues)
      [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
      case "$1" in
        --file) file="$2" ;; --version) version="$2" ;; --date) date="$2" ;;
        --labels) labels="$2" ;; --title) title="$2" ;; --pr) pr="$2" ;; --issues) issues="$2" ;;
      esac
      shift 2 ;;
    *) echo "error: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$file" ] && [ -n "$version" ] && [ -n "$date" ] && [ -n "$title" ] && [ -n "$pr" ] \
  || { echo "usage: $0 --file F --version X.Y.Z --date D --labels L --title T --pr N [--issues 1,2]" >&2; exit 2; }
case "$pr" in ''|*[!0-9]*) echo "error: --pr must be a number" >&2; exit 2 ;; esac
case "$version" in
  ''|*[!0-9.]*|.*|*.|*..*) echo "error: malformed version: $version" >&2; exit 10 ;;
esac
[ -f "$file" ] || { echo "error: $file not found" >&2; exit 10; }

# The single mapping from label to changelog section (highest label wins).
section="" marker=""
case ",$labels," in *,breaking-change,*) section=Changed; marker="**Breaking:** " ;; esac
if [ -z "$section" ]; then case ",$labels," in *,enhancement,*) section=Added ;; esac; fi
if [ -z "$section" ]; then case ",$labels," in *,bug,*) section=Fixed ;; esac; fi

unchanged() { echo "OUTCOME=unchanged"; echo "CHANGED=no"; echo "SECTION="; exit 0; }
[ -n "$section" ] || unchanged
grep -q "^## $version\( \|$\)" "$file" && unchanged

refs="#$pr"
for i in $(printf '%s' "$issues" | tr ',' ' '); do
  case "$i" in ''|*[!0-9]*) continue ;; esac
  case "$refs" in *"closes"*) refs="$refs, #$i" ;; *) refs="$refs; closes #$i" ;; esac
done
entry="$(printf '## %s — %s\n\n### %s\n\n- %s%s (%s)\n' "$version" "$date" "$section" "$marker" "$title" "$refs")"

tmp="$(mktemp "${TMPDIR:-/tmp}/plugin-changelog.XXXXXX")" || { echo "error: mktemp failed" >&2; exit 10; }
trap 'rm -f "$tmp"' EXIT   # lint:tmp-ok
first="$(grep -n '^## ' "$file" | head -n 1 | cut -d: -f1)"
if [ -n "$first" ]; then
  { head -n "$((first - 1))" "$file"; printf '%s\n\n' "$entry"; tail -n "+$first" "$file"; } > "$tmp"
else
  { cat "$file"; printf '\n%s\n' "$entry"; } > "$tmp"
fi
cat "$tmp" > "$file"
echo "OUTCOME=applied"; echo "CHANGED=yes"; echo "SECTION=$section"
