#!/usr/bin/env bash
# lore-status-seed.sh -- scaffolds a new project's status.md for /seed (#465).
# The `lore stamp` it runs records the update (`generated.at`), so the INDEX row /seed adds
# the same day agrees with status.md (vault-check INDEX_ROW_BEHIND). Contract:
# SCRIPT_CONTRACT.md (KEY=value lines on stdout).
#
# Usage: lore-status-seed.sh --vault <dir> --project <name> [--goal <one line>]
# Creates projects/<name>/ if absent. An existing status.md is never touched. Does not commit: /seed's
# `lore commit` lists status.md. Done/Next/... stay `—`.
# Stdout: OUTCOME=applied|unchanged  CHANGED=yes|no
# Exit: 0 ok, 2 usage, 20 I/O failure or `lore stamp` failure (status.md stays written).
set -u
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=lore-common.sh
. "$HOOK_DIR/lore-common.sh"

VAULT=""; NAME=""; GOAL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --vault) [ $# -ge 2 ] || lore_fail 2 "--vault needs a value"; VAULT="$2"; shift 2 ;;
    --project) [ $# -ge 2 ] || lore_fail 2 "--project needs a value"; NAME="$2"; shift 2 ;;
    --goal) [ $# -ge 2 ] || lore_fail 2 "--goal needs a value"; GOAL="$2"; shift 2 ;;
    *) lore_fail 2 "lore-status-seed.sh: unknown option $1" ;;
  esac
done
[ -n "$VAULT" ] && [ -n "$NAME" ] || lore_fail 2 "--vault and --project are required"

PROJ="$(lore_vault_rroot "$VAULT" "$NAME")/projects/$NAME"
STA="$PROJ/status.md"
if [ -f "$STA" ]; then
  lore_emit OUTCOME unchanged; lore_emit CHANGED no
  exit 0
fi

# One line only: a multi-line Goal would break the section layout.
mkdir -p "$PROJ" || lore_fail 20 "cannot create $PROJ"
GOAL="$(printf '%s' "$GOAL" | tr '\n\r' '  ' | sed 's/^ *//; s/ *$//')"
[ -n "$GOAL" ] || GOAL="—"
GOAL="$(lore_redact_text "$VAULT" "$NAME" "$GOAL")"

cat > "$STA" <<DOC || lore_fail 20 "cannot write status.md"
---
title: $NAME — Status
tags: [status, active]
x-lore-project: $NAME
---

# Status — $NAME

## Goal
$GOAL

## Done
—

## Next
—

## Blocked
—

## Last checkpoint
—

## Context refs
—
DOC
lore_emit OUTCOME applied; lore_emit CHANGED yes
# OKF provenance (#652): a failed stamp keeps status.md, prints its stderr, exits 20.
bash "$HOOK_DIR/lore" stamp --file "$STA" --context in-session >/dev/null || exit 20
exit 0
