#!/usr/bin/env bash
# Tests `lore next` (#814) on a fixture vault: active projects only, grouped, owner-marked (owner
# read from lore-config, never hard-coded), the date, --all, --human, the stable key output, the
# generated "Next across the vault" section of index.md (byte-identical when nothing changed, the
# same writer as the index rows) and the orientation focus line. Fixture vaults only.
set -u
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$REPO_ROOT/scripts/lib/test-tmp.sh"
test_tmp_init test-lore-next TMP
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$2], got [$3])"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (missing [$2] in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 (found [$2])" ;; *) ok "$1" ;; esac; }

for _v in $(env | sed -n -E 's/^((SQUAD|LORE)_[A-Z_]*)=.*/\1/p'); do unset "$_v"; done
export HOME="$TMP/home"; mkdir -p "$HOME"
LORE="$REPO_ROOT/lore/hooks/lore"
V="$TMP/vault"
mkpj() {  # name tag [extra Next lines]
  mkdir -p "$V/projects/$1"
  printf -- '---\ntitle: s\ntags: [status, %s]\n---\n# Status\n\n## Done\nACTION: not in Next\n\n## Next\nACTION: [2026-12-01] Ada ships the matcher setup | then more\nACTION: Refactor [the parser](/projects/%s/notes.md) in the agent loop\nRESULT: [2026-12-02] parser refactor green\nACTION: None: finished\n%s\n\n## Blocked\nACTION: Ada not here either\n' "$2" "$1" "${3:-}" > "$V/projects/$1/status.md"
}
mkpj alpha active
mkpj beta active "ACTION: Adamant is not the owner"
mkpj oldie archived
mkpj nap paused
mkpj acme active
printf '{"owner":"Ada","clients":["acme"],"brief":{"critical_path":"knowledge/plan.md"}}\n' > "$V/lore-config.json"
mkdir -p "$V/knowledge"
printf -- '# Plan\n\n- Setup the matcher in [beta](/projects/beta/status.md), then study.\n' > "$V/knowledge/plan.md"

out="$(bash "$LORE" next --vault "$V"; echo "rc=$?")"
has "exit 0" "rc=0" "$out"
has "alpha listed" "NEXT_PROJECT=alpha|3" "$out"
has "beta listed" "NEXT_PROJECT=beta|4" "$out"
hasnt "archived skipped" "oldie" "$out"
hasnt "paused skipped" "nap" "$out"
hasnt "client skipped" "acme" "$out"
has "owner action with date" "NEXT=alpha|ACTION|owner|2026-12-01|Ada ships the matcher setup | then more" "$out"
has "agent action without date" "NEXT=alpha|ACTION|agent||Refactor [the parser](/projects/alpha/notes.md) in the agent loop" "$out"
has "result line" "NEXT=alpha|RESULT|-|2026-12-02|parser refactor green" "$out"
has "owner name is a word, not a prefix" "NEXT=beta|ACTION|agent||Adamant is not the owner" "$out"
hasnt "ACTION: None dropped" "finished" "$out"
hasnt "other sections ignored" "not in Next" "$out"
hasnt "Blocked section ignored" "not here either" "$out"
has "total" "NEXT_TOTAL=2|7" "$out"
bad_lines="$(printf '%s\n' "$out" | grep -v '^[A-Z_]*=' | grep -v '^rc=')"
check "stdout is KEY=value lines only" "" "$bad_lines"
check "grouped: alpha before beta" "alpha beta" "$(printf '%s\n' "$out" | sed -n 's/^NEXT_PROJECT=\([a-z]*\)|.*/\1/p' | paste -sd ' ' -)"

all="$(bash "$LORE" next --all --vault "$V")"
has "--all adds archived" "NEXT_PROJECT=oldie|3" "$all"
has "--all adds paused" "NEXT_PROJECT=nap|3" "$all"
has "--all adds client" "NEXT_PROJECT=acme|3" "$all"

hu="$(bash "$LORE" next --human --vault "$V")"
has "human: project heading" "alpha" "$hu"
has "human: owner mark and date" "  [owner] 2026-12-01 Ada ships" "$hu"
has "human: agent mark" "  [agent] Refactor" "$hu"
has "human: result mark" "  [result] 2026-12-02 parser refactor green" "$hu"

# Without a `clients` key one stderr notice, stdout unchanged.
printf '{"owner":"Ada"}\n' > "$V/lore-config.json.n"; mv "$V/lore-config.json" "$V/lore-config.json.keep"; mv "$V/lore-config.json.n" "$V/lore-config.json"
err="$(bash "$LORE" next --vault "$V" 2>&1 >/dev/null)"
has "no clients key: stderr notice" "no \`clients\` key" "$err"
mv "$V/lore-config.json.keep" "$V/lore-config.json"
check "clients set: no notice" "" "$(bash "$LORE" next --vault "$V" 2>&1 >/dev/null)"

# Owner is config, not Giorgio: no owner key falls back to the generic "Owner" prefix.
printf '{"clients":["acme"]}\n' > "$V/lore-config.json.n"; mv "$V/lore-config.json" "$V/lore-config.json.keep"; mv "$V/lore-config.json.n" "$V/lore-config.json"
d="$(bash "$LORE" next --vault "$V")"
has "default owner prefix: Ada is agent-doable" "NEXT=alpha|ACTION|agent|2026-12-01|Ada ships" "$d"
mkpj gamma active "ACTION: Owner reviews the draft"
has "default owner prefix: Owner marks owner" "NEXT=gamma|ACTION|owner||Owner reviews the draft" "$(bash "$LORE" next --vault "$V")"
printf '{"owner":["Ada","Bo"]}\n' > "$V/lore-config.local.json"
has "owner list, local config wins" "NEXT=alpha|ACTION|owner|2026-12-01|Ada ships" "$(bash "$LORE" next --vault "$V")"
rm -f "$V/lore-config.local.json"; rm -rf "$V/projects/gamma"
mv "$V/lore-config.json.keep" "$V/lore-config.json"

# Empty vault: nothing active.
E="$TMP/empty"; mkdir -p "$E/projects"
check "no projects: zero total, exit 0" "NEXT_TOTAL=0|0" "$(bash "$LORE" next --vault "$E")"
bash "$LORE" next --bogus --vault "$V" >/dev/null 2>&1; check "unknown flag exits 2" 2 "$?"

# index.md section: written by the index writer, byte-identical when unchanged.
. "$REPO_ROOT/lore/hooks/lore-common.sh"
. "$REPO_ROOT/lore/hooks/vault-check.sh" >/dev/null 2>&1
IDX="$V/index.md"
printf '# Index\n\n## Projects\n\n| Project | Status | Last updated |\n|---------|--------|--------------|\n| [alpha](/projects/alpha/status.md) | active | 2026-12-01 |\n\n## Content\n\n- x\n' > "$IDX"
check "first write reports next" "next" "$(index_set_next "$IDX" "$V")"
sec="$(cat "$IDX")"
has "section heading" "## Next across the vault" "$sec"
has "generated marker" "do not edit by hand" "$sec"
has "owner marked in the section" "  - owner 2026-12-01: Ada ships the matcher setup | then more" "$sec"
has "links reduced to text" "  - agent: Refactor the parser in the agent loop" "$sec"
hasnt "client absent from the index" "acme" "$sec"
hasnt "archived absent from the index" "oldie" "$sec"
has "existing sections kept" "## Content" "$sec"
before="$(cksum < "$IDX")"
check "second write is a no-op" "" "$(index_set_next "$IDX" "$V")"
check "byte-identical when nothing changed" "$before" "$(cksum < "$IDX")"
# A hand edit inside the section is overwritten; text after it is kept.
sed -i.bak 's/^- \[alpha\](\/projects\/alpha\/status.md)$/- HAND EDIT/' "$IDX"; rm -f "$IDX.bak"
index_set_next "$IDX" "$V" >/dev/null
hasnt "hand edit regenerated" "HAND EDIT" "$(cat "$IDX")"
check "content section after it kept" "## Content" "$(grep '^## Content' "$IDX")"
check "heading appears once" 1 "$(grep -c '^## Next across the vault' "$IDX")"
# The section follows a change of a status.md.
printf 'ACTION: Brand new action\n' >> "$V/projects/alpha/status.md"
sed -i.bak 's/^## Blocked/ACTION: Late action\n\n## Blocked/' "$V/projects/alpha/status.md"; rm -f "$V/projects/alpha/status.md.bak"
check "changed status regenerates the section" "next" "$(index_set_next "$IDX" "$V")"
has "new action listed" "Late action" "$(cat "$IDX")"
# No index file: nothing written.
check "no index, no output" "" "$(index_set_next "$V/none.md" "$V")"

# The SessionEnd writer and lore check --fix go through the same function.
grep -q 'index_set_next' "$REPO_ROOT/lore/hooks/lore-checkpoint.sh" && ok "checkpoint sync_index calls index_set_next" || bad "checkpoint sync_index calls index_set_next"
grep -q 'index_set_next' "$REPO_ROOT/lore/hooks/vault-check.sh" && ok "check --fix calls index_set_next" || bad "check --fix calls index_set_next"

# Orientation focus line: only with brief.critical_path.
foc="$(lore_next_focus "$V" beta)"
has "focus names the note and the line" "Vault focus (knowledge/plan.md): Setup the matcher in beta, then study." "$foc"
has "beta is on the critical path" "This project is on the critical path." "$foc"
has "alpha is not" "This project is not on the critical path." "$(lore_next_focus "$V" alpha)"
check "no key, no line" "" "$(lore_next_focus "$E" beta)"
printf '{"brief":{"critical_path":"../outside.md"}}\n' > "$E/lore-config.json"
check "path outside the vault ignored" "" "$(lore_next_focus "$E" beta)"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
