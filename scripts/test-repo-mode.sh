#!/usr/bin/env bash
# Tests repo-mode memory (#532): <project>/.squad/config.json read by
# path-resolve.sh, lore-core root/commit in repo mode, squad-labels state_labels.
# Temp dirs, a fake HOME and SECOND_BRAIN_PATH only; never the real repo or vault.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$(dirname "$0")/lib/test-tmp.sh"
test_tmp_init test-repo-mode TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export SQUAD_INCIDENTS=off HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
H="$REPO_ROOT/claude/core/hooks"
PR="$H/path-resolve.sh"; CORE="$H/lore-core"; LABELS="$H/squad-labels.sh"
kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }

mkproj() { mkdir -p "$1"; git -C "$1" init -q -b main; ( cd "$1" && pwd -P ); }
mkvault() {  # mkvault <dir> <mapped-root> <name>
  mkdir -p "$1"; git -C "$1" init -q -b main
  git -C "$1" config user.name t; git -C "$1" config user.email t@t
  printf '{"vault_main":"direct","projects":{"%s":"%s"}}\n' "$2" "$3" > "$1/lore-config.json"
  echo seed > "$1/seed.md"; git -C "$1" add -A; git -C "$1" commit -qm init
}
# res <dir>: sets RC, OUT, ERR for path-resolve.sh run from <dir>.
res() { OUT="$(cd "$1" && bash "$PR" "${@:2}" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }

P="$(mkproj "$TMP/repoproj")"; V="$TMP/vault"
mkvault "$V" "$P" mapped
export SECOND_BRAIN_PATH="$V"
vhead="$(git -C "$V" rev-parse HEAD)"; vstat="$(git -C "$V" status --porcelain)"

# --- client zero: vault mapping, no repo config: byte-identical, six lines
res "$P"
expected="VAULT_PATH=$V
PROJECT_ROOT=$P
DISPLAY_NAME=mapped
SQUAD_DIR=$V/projects/mapped/.squad
TRACKER_MODE=detached
STATE_DIR=$V/projects/mapped/.lore"
check "client zero: exit 0" 0 "$RC"
check "client zero: output unchanged (6 lines)" "$expected" "$OUT"

# --- memory: repo wins over the vault mapping
mkdir -p "$P/.squad"
echo '{"schema_version":0,"memory":"repo","project":"rp"}' > "$P/.squad/config.json"
res "$P"
check "repo: exit 0" 0 "$RC"
check "repo: SQUAD_DIR" "$P/.squad" "$(kv SQUAD_DIR "$OUT")"
check "repo: STATE_DIR" "$P/.squad" "$(kv STATE_DIR "$OUT")"
check "repo: DISPLAY_NAME from project" rp "$(kv DISPLAY_NAME "$OUT")"
check "repo: VAULT_PATH empty" "" "$(kv VAULT_PATH "$OUT")"
check "repo: CONTEXT=repo" repo "$(kv CONTEXT "$OUT")"
check "repo: apply default -> detached" detached "$(kv TRACKER_MODE "$OUT")"
echo '{"memory":"repo","apply":true}' > "$P/.squad/config.json"
res "$P"
check "repo: apply true -> connected" connected "$(kv TRACKER_MODE "$OUT")"
check "repo: project defaults to dir name" "$(basename "$P")" "$(kv DISPLAY_NAME "$OUT")"

# --- invalid config
echo '{not json' > "$P/.squad/config.json"; res "$P"
check "invalid JSON: exit 10" 10 "$RC"
case "$ERR" in *"$P/.squad/config.json"*) ok "invalid JSON names the file" ;; *) bad "invalid JSON names the file ($ERR)" ;; esac
echo '{"memory":"cloud"}' > "$P/.squad/config.json"; res "$P"
check "bad memory: exit 10" 10 "$RC"
case "$ERR" in *memory*) ok "bad memory names the key" ;; *) bad "bad memory names the key ($ERR)" ;; esac
echo '{"apply":true}' > "$P/.squad/config.json"; res "$P"
check "missing memory: exit 10" 10 "$RC"

# --- memory: vault
echo '{"memory":"vault","apply":true}' > "$P/.squad/config.json"; res "$P"
check "memory vault + mapping: output as client zero" "$expected" "$OUT"
P2="$(mkproj "$TMP/unmapped")"; mkdir -p "$P2/.squad"; echo '{"memory":"vault"}' > "$P2/.squad/config.json"
res "$P2"
check "memory vault, no mapping: exit 10" 10 "$RC"
case "$ERR" in *"run /lore start"*) ok "memory vault hint" ;; *) bad "memory vault hint ($ERR)" ;; esac

# --- no config, no mapping, no vault: exit 10, no HOME fallback
P3="$(mkproj "$TMP/bare")"
OUT="$(cd "$P3" && env -u SECOND_BRAIN_PATH bash "$PR" 2>/dev/null)"; RC=$?
check "no config, SECOND_BRAIN_PATH unset, no HOME vault: exit 10" 10 "$RC"
check "no stdout on exit 10" "" "$OUT"
ERR="$(cd "$P3" && env -u SECOND_BRAIN_PATH bash "$PR" 2>&1 >/dev/null)"
case "$ERR" in *"run /lore start (vault)"*"create .squad/config.json"*"memory"*"repo"*) ok "hint names vault and repo options" ;; *) bad "hint names vault and repo options ($ERR)" ;; esac
[ -e "$HOME/second-brain" ] && bad "HOME vault was created" || ok "never falls back to HOME/second-brain"
OUT="$(cd "$P3" && env -u SECOND_BRAIN_PATH SQUAD_ALLOW_UNMAPPED=1 bash "$PR" 2>/dev/null)"; RC=$?
check "first-contact callers (SQUAD_ALLOW_UNMAPPED) still resolve" 0 "$RC"

# --- --project-root
res "$P3" --project-root
check "--project-root exit 0" 0 "$RC"
check "--project-root output" "PROJECT_ROOT=$P3" "$OUT"
OUT="$(cd "$P3" && env -u SECOND_BRAIN_PATH bash "$PR" --project-root)"
check "--project-root needs no mapping or vault" "PROJECT_ROOT=$P3" "$OUT"

# --- lore-core in repo mode
echo '{"memory":"repo"}' > "$P/.squad/config.json"; rm -f "$P/.gitignore"
OUT="$(cd "$P" && bash "$CORE" commit --paths x 2>/dev/null)"; RC=$?
check "commit: exit 0" 0 "$RC"
check "commit: REASON=repo-mode" repo-mode "$(kv REASON "$OUT")"
check "commit: OUTCOME=unchanged" unchanged "$(kv OUTCOME "$OUT")"
check "commit: CHANGED=no" no "$(kv CHANGED "$OUT")"
OUT="$(cd "$P" && bash "$CORE" root 2>/dev/null)"; RC=$?
check "root: exit 0" 0 "$RC"
check "root: .gitignore created with .squad/" ".squad/" "$(cat "$P/.gitignore")"
check "root: CHANGED=yes first call" yes "$(kv CHANGED "$OUT")"
check "root: SQUAD_DIR" "$P/.squad" "$(kv SQUAD_DIR "$OUT")"
OUT="$(cd "$P" && bash "$CORE" root 2>/dev/null)"
check "root: repeat call changes nothing" "1" "$(grep -c . "$P/.gitignore")"
check "root: repeat CHANGED=no" no "$(kv CHANGED "$OUT")"
printf 'node_modules' > "$P/.gitignore"; ( cd "$P" && bash "$CORE" root >/dev/null 2>&1 )
check "root: appends after a file without trailing newline" "node_modules
.squad/" "$(cat "$P/.gitignore")"
printf '.squad\n' > "$P/.gitignore"; ( cd "$P" && bash "$CORE" root >/dev/null 2>&1 )
check "root: bare .squad line counts" ".squad" "$(cat "$P/.gitignore")"

# --- the vault was never touched
check "vault: no new commit" "$vhead" "$(git -C "$V" rev-parse HEAD)"
check "vault: tree untouched" "$vstat" "$(git -C "$V" status --porcelain)"
[ -d "$V/projects" ] && bad "vault: projects/ created" || ok "vault: no projects/ created"

# --- squad-labels reads state_labels from the repo config
mkdir -p "$TMP/bin"; : > "$TMP/writes.log"
cat > "$TMP/bin/gh" <<'EOP'
#!/usr/bin/env bash
case "$1 $2" in
  "repo view") echo '{"nameWithOwner":"o/r"}' ;;
  "issue view") echo '{"labels":[{"name":"wip"}]}' ;;
  *) echo "gh $*" >> "$GH_LOG" ;;
esac
EOP
chmod +x "$TMP/bin/gh"; export GH_LOG="$TMP/writes.log"
echo '{"memory":"repo","apply":true,"state_labels":{"in_progress":"wip","blocked":"stuck"}}' > "$P/.squad/config.json"
OUT="$(cd "$P" && PATH="$TMP/bin:$PATH" bash "$LABELS" blocked --issue 7 2>"$TMP/err")"; RC=$?
check "labels blocked: exit 0" 0 "$RC"
check "labels blocked: custom label used" "gh issue edit 7 -R o/r --add-label stuck" "$(cat "$GH_LOG")"
: > "$GH_LOG"
OUT="$(cd "$P" && PATH="$TMP/bin:$PATH" bash "$LABELS" review --issue 7 2>"$TMP/err")"; RC=$?
check "labels review: partial keys, in_review defaults" "gh issue edit 7 -R o/r --remove-label wip --add-label in-review" "$(cat "$GH_LOG")"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
