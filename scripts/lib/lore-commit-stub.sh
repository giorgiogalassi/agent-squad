# Test helper (#705): put a stub `lore commit` into a copy of the lore hooks dir.
# make_commit_stub <hooks-dir>: the real `lore` becomes lore.real; the stub `lore` answers
# `commit` by $STUB_COMMIT and forwards every other verb to lore.real:
#   none  -> stdout COMMIT=none, exit 10 (PR mode, nothing to commit in the session worktree)
#   other -> exit 10 with no marker (e.g. a carry conflict, no project)
#   fail  -> exit 20
#   (else) exit 0 with OUTCOME=applied.
make_commit_stub() {
  [ -n "${1:-}" ] && [ -f "$1/lore" ] || { echo "make_commit_stub: no lore in '${1:-}'" >&2; return 1; }
  mv "$1/lore" "$1/lore.real"
  cat > "$1/lore" <<'EOS'
#!/usr/bin/env bash
D="$(cd "$(dirname "$0")" && pwd)"
if [ "${1:-}" = commit ]; then
  case "${STUB_COMMIT:-}" in
    none)  echo COMMIT=none; echo "squad: no change to commit (stub)" >&2; exit 10 ;;
    other) echo "squad: carry conflict (stub)" >&2; exit 10 ;;
    fail)  echo "squad: commit failed (stub)" >&2; exit 20 ;;
  esac
  echo OUTCOME=applied; echo CHANGED=yes; exit 0
fi
exec bash "$D/lore.real" "$@"
EOS
}
