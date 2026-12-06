#!/usr/bin/env bash
# squad-progress.sh -- forwarding stub (deleted in #595; callers switch in D6/D7). Contract:
# SCRIPT_CONTRACT.md. Bash 3.2 compatible.
#   append|log|where --file progress|log  ->  lore-progress.sh (`lore progress`, #591)
#   run-*|where --file run|env            ->  squad-run.sh (#593), same arguments
_SP_DIR="$(dirname "${BASH_SOURCE[0]}")"
_SP_LORE="$_SP_DIR/../../lore/hooks/lore-progress.sh"
case "${1:-}" in
  run-write|run-row|run-rename|run-status) exec bash "$_SP_DIR/squad-run.sh" "$@" ;;
  where) case " $* " in *" --file run "*|*" --file env "*) exec bash "$_SP_DIR/squad-run.sh" "$@" ;; esac ;;
esac
case "${1:-}" in
  append|log|where)
    if [ -f "$_SP_LORE" ]; then exec bash "$_SP_LORE" "$@"; fi
    echo "REASON=lore-missing"
    echo "lore not installed beside core; squad-progress.sh needs it" >&2; exit 10 ;;
esac
echo "usage: squad-progress.sh append|log|run-write|run-row|run-rename|run-status|where ..." >&2
exit 2
