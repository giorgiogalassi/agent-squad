#!/usr/bin/env bash
# Tests the public `lore` verbs added in #591: resolve, progress append|log|where, checkpoint --note,
# decide, check, status-seed, journal-pointer, pr. Each verb run through the dispatcher must give
# the same stdout keys and exit code as the script it wraps. Plain bash 3.2; fixture vault; never touches ~/second-brain.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/../../scripts/lib/test-tmp.sh"
test_tmp_init test-lore-cli-verbs
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

export SQUAD_INCIDENTS=off GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@t
mkdir -p "$TMPROOT/lore/hooks" "$TMPROOT/core/hooks"
cp "$REPO_ROOT"/lore/hooks/* "$TMPROOT/lore/hooks/"
cp "$REPO_ROOT"/claude/core/hooks/{squad-run.sh,squad-lore,squad-common.sh} "$TMPROOT/core/hooks/"
# A fixed path-resolve stub: one mapped project "proj" in the fixture vault.
cat > "$TMPROOT/lore/hooks/path-resolve.sh" <<'EOP'
#!/usr/bin/env bash
[ "${1:-}" = "--state-name" ] && { echo .squad; exit 0; }
# STUB_NOPROJ=1: no project mapped (empty PROJECT_ROOT and DISPLAY_NAME).
if [ -n "${STUB_NOPROJ:-}" ]; then echo "VAULT_PATH=$SECOND_BRAIN_PATH"; echo "PROJECT_ROOT="; echo "DISPLAY_NAME="; echo "TRACKER_MODE=detached"; exit 0; fi
echo "VAULT_PATH=$SECOND_BRAIN_PATH"; echo "PROJECT_ROOT=$PWD"
echo "DISPLAY_NAME=proj"; echo "SQUAD_DIR=$SECOND_BRAIN_PATH/projects/proj/.squad"
echo "TRACKER_MODE=connected"; echo "STATE_DIR=$SECOND_BRAIN_PATH/projects/proj/.squad"
EOP

# The Lore shim squad-run.sh reaches the vault through (squad_lore); LORE_PLUGIN_DIR is the fixture tree.
export XDG_DATA_HOME="$TMPROOT/xdg"; mkdir -p "$XDG_DATA_HOME/lore/bin"
printf '#!/bin/sh\nLORE_PLUGIN_DIR='"'%s'"'\nexec "$LORE_PLUGIN_DIR/hooks/lore" "$@"\n' "$TMPROOT/lore" > "$XDG_DATA_HOME/lore/bin/lore"
chmod 755 "$XDG_DATA_HOME/lore/bin/lore"

V="$TMPROOT/vault"
git init -q -b main "$V"; mkdir -p "$V/projects/proj/.squad"
printf -- '---\ntitle: s\n---\n# Status\nLast updated: 2020-01-01 by x\n\n## Goal\ng\n\n## Next\n\n## Blocked\n\n## Last checkpoint\n[2026-01-01 10:00] [agent-squad] first\n\n## Context refs\n' > "$V/projects/proj/status.md"
git -C "$V" add -A && git -C "$V" commit -qm init
LORE="$TMPROOT/lore/hooks/lore"; H="$TMPROOT/lore/hooks"
run() {  # run <args...>: stdout in OUT, exit in RC
  OUT="$(cd "$TMPROOT" && SECOND_BRAIN_PATH="$V" bash "$@" 2>"$TMPROOT/err")"; RC=$?
}

# resolve: line for line equal to path-resolve.sh
run "$H/path-resolve.sh"; want="$OUT"
run "$LORE" resolve
check "resolve: output equals path-resolve.sh" "$want" "$OUT"; check "resolve: exit 0" 0 "$RC"
run "$LORE" resolve --x; check "resolve: any argument exits 2" 2 "$RC"

# progress append: applied then unchanged
run "$LORE" progress append --issue 1 --line "x"
check "progress append: first run" "OUTCOME=applied
CHANGED=yes" "$OUT"
run "$LORE" progress append --issue 1 --line "x"
check "progress append: second run" "OUTCOME=unchanged
CHANGED=no" "$OUT"
run "$LORE" progress append --issue 1; check "progress append: missing --line exits 2" 2 "$RC"
run "$LORE" progress; check "progress: no sub-verb exits 2" 2 "$RC"
run "$LORE" progress run-row; check "progress: run-row is not a lore verb (exit 2)" 2 "$RC"

# progress log
run "$LORE" progress log --line "hello"; check "progress log: no --source exits 2" 2 "$RC"
run "$LORE" progress log --source test --line "hello"
check "progress log: exit 0" 0 "$RC"; check "progress log: keys" "OUTCOME=applied
CHANGED=yes" "$OUT"

# progress append|log with no project mapped: exit 10, nothing written (#441, #623)
before="$(cd "$V" && git status --porcelain; find "$V/projects" -type f | sort | xargs cksum)"
for sub in "append --issue 1 --line noproj" "log --source test --line noproj"; do
  # shellcheck disable=SC2086
  OUT="$(cd "$TMPROOT" && STUB_NOPROJ=1 SECOND_BRAIN_PATH="$V" bash "$LORE" progress $sub 2>"$TMPROOT/err")"; RC=$?
  check "progress ${sub%% *}: no project exits 10" 10 "$RC"
  grep -q 'no project mapped' "$TMPROOT/err" && ok "progress ${sub%% *}: no project reason on stderr" || bad "progress ${sub%% *}: no project reason missing"
done
check "progress: no project writes nothing" "$before" "$(cd "$V" && git status --porcelain; find "$V/projects" -type f | sort | xargs cksum)"

# progress where
run "$LORE" progress where --file progress
case "$OUT" in FILE=*progress.txt*) ok "progress where: progress path" ;; *) bad "progress where: progress path [$OUT]" ;; esac
run "$LORE" progress where --file log; check "progress where: log exit 0" 0 "$RC"
for f in run env bogus; do run "$LORE" progress where --file "$f"; check "progress where --file $f exits 2" 2 "$RC"; done

# checkpoint --note
git init -q -b main "$TMPROOT/projrepo"; git -C "$TMPROOT/projrepo" commit -q --allow-empty -m init
OUT="$(cd "$TMPROOT/projrepo" && SECOND_BRAIN_PATH="$V" bash "$LORE" checkpoint --note "[2099-01-01 00:00] [claude-code] cli-verb-probe" </dev/null 2>/dev/null)"; RC=$?
check "checkpoint --note: exit 0" 0 "$RC"
# --note is an event (same as lore-checkpoint.sh --note): the fold writes it into status.md.
run "$LORE" fold --vault "$V" --project proj
grep -qF "[claude-code] cli-verb-probe" "$V/projects/proj/status.md" \
  && ok "checkpoint --note: line in status.md after the fold" || bad "checkpoint --note: line not in status.md"
run "$LORE" checkpoint; check "checkpoint: no --note exits 2" 2 "$RC"

# Pass-through verbs: same stdout and exit code as the wrapped script, for a usage error
for pair in decide:lore-decide.sh check:vault-check.sh status-seed:lore-status-seed.sh journal-pointer:lore-journal-pointer.sh pr:vault-pr.sh; do
  verb="${pair%%:*}"; scr="${pair#*:}"
  run "$H/$scr" --bogus-flag; w_out="$OUT"; w_rc=$RC
  run "$LORE" "$verb" --bogus-flag
  check "$verb: same stdout and exit as $scr" "$w_rc:$w_out" "$RC:$OUT"
  check "$verb: usage error exits 2" 2 "$RC"
done

# Pass-through verbs, success path (#623): the verb and the wrapped script, each run on its own
# copy of one fixture vault, give the same stdout (vault path normalised), exit code and files.
git init -q -b main "$TMPROOT/jrepo"; : > "$TMPROOT/jrepo/JOURNAL.md"
BASEV="$TMPROOT/basev"; rm -rf "$BASEV"; cp -R "$V" "$BASEV"
printf -- '# Decisions\n' > "$BASEV/projects/proj/decisions.md"
git -C "$BASEV" add -A && git -C "$BASEV" commit -qm decisions
parity() {  # parity <verb> <script> <args...>; the token @V@ in an argument is the vault copy
  local verb="$1" scr="$2" a w_out w_rc w_files d_out d_rc d_files; shift 2
  for side in w d; do
    rm -rf "$TMPROOT/pv-$side"; cp -R "$BASEV" "$TMPROOT/pv-$side"
    set -- "$@"; local args=() ; for a in "$@"; do args+=("${a//@V@/$TMPROOT/pv-$side}"); done
    if [ "$side" = w ]; then
      OUT="$(cd "$TMPROOT/jrepo" && SECOND_BRAIN_PATH="$TMPROOT/pv-w" bash "$H/$scr" "${args[@]}" 2>/dev/null)"; RC=$?
    else
      OUT="$(cd "$TMPROOT/jrepo" && SECOND_BRAIN_PATH="$TMPROOT/pv-d" bash "$LORE" "$verb" "${args[@]}" 2>/dev/null)"; RC=$?
    fi
    eval "${side}_out=\"\${OUT//\$TMPROOT\/pv-$side/VAULT}\"; ${side}_rc=\$RC"
    eval "${side}_files=\"\$(cd \"\$TMPROOT/pv-$side\" && find projects -type f | sort | xargs cat 2>/dev/null | sed -E \"s#at: \\\"[^\\\"]*\\\"#at: T#g; s#\$TMPROOT/pv-$side#VAULT#g\")\""
  done
  check "$verb: success exit 0" 0 "$d_rc"
  check "$verb: same stdout and exit as $scr (success)" "$w_rc:$w_out" "$d_rc:$d_out"
  check "$verb: same files as $scr (success)" "$w_files" "$d_files"
}
parity decide lore-decide.sh "Parity probe: one decision." --project proj
parity check vault-check.sh check --vault @V@ --project proj
parity status-seed lore-status-seed.sh --vault @V@ --project newproj --goal "parity"
parity journal-pointer lore-journal-pointer.sh --vault @V@ --project proj --root "$TMPROOT/jrepo" --context repo
parity pr vault-pr.sh finish

# usage, --help, unknown verb
run "$LORE" frobnicate; check "unknown verb exits 2" 2 "$RC"
grep -q '^usage: lore <' "$TMPROOT/err" && ok "unknown verb: usage line on stderr" || bad "unknown verb: usage line missing"
run "$LORE" --help; check "--help exits 0" 0 "$RC"
for v in resolve progress checkpoint decide check status-seed journal-pointer pr; do
  case "$OUT" in *"$v"*) ok "--help lists $v" ;; *) bad "--help lists $v" ;; esac
done

echo "passed: $PASS failed: $FAIL"
[ "$FAIL" -eq 0 ]
