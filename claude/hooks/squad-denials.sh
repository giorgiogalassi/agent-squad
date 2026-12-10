#!/usr/bin/env bash
# squad-denials.sh -- SessionEnd: record auto-mode classifier denials from the session
# transcripts through squad-incidents.sh (source=transcript, kind=denial, dedupe_id=tool_use_id).
# Hook input: JSON on stdin (cwd, transcript_path, session_id).
# CLI: squad-denials.sh scan <transcript> <session_id> <project>
# Needs jq (skipped without). Never fails and never writes the vault.
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

DENIAL_PATTERN="Permission for this action was denied by the Claude Code auto mode classifier"
SQUAD_PATHS='claude/skills|claude/agents|claude/hooks|\.claude/hooks/squad-|\.squad/' # lint:state-dir-ok (in-repo paths, not the vault)

# scan_transcript <jsonl> <component> <all|squad>: record denials. For "squad",
# only denials whose tool input references squad paths count.
scan_transcript() {
  local file="$1" comp="$2" scope="$3" id tool reason pat=""
  [ -f "$file" ] || return 0
  [ "$scope" = squad ] && pat="$SQUAD_PATHS"
  # The squad-path filter runs inside jq and every emitted field is non-empty:
  # tab is IFS whitespace, so an empty field would collapse and shift columns.
  jq -R -s -r --arg pat "$DENIAL_PATTERN" --arg sq "$pat" '
    def txt: if (.content | type) == "array" then ([.content[]? | .text? // ""] | join(" ")) else (.content // "" | tostring) end;
    split("\n") | map(fromjson? // empty) as $l
    | ([$l[] | .message.content? | arrays | .[] | select(.type == "tool_use")
        | {key: .id, value: {name: .name, input: (.input | tojson)}}] | from_entries) as $uses
    | $l[] | .message.content? | arrays | .[]
    | select(.type == "tool_result" and .is_error == true)
    | select(txt | startswith($pat))
    | select($sq == "" or (($uses[.tool_use_id].input // "") | test($sq)))
    | [.tool_use_id, ($uses[.tool_use_id].name // "tool"),
       (txt | capture("Reason: (?<r>\\[[^\\]]*\\])").r // "(no reason given)")] | @tsv' "$file" 2>/dev/null \
  | while IFS="$(printf '\t')" read -r id tool reason; do
      [ -n "$id" ] || continue
      bash "$HOOK_DIR/squad-incidents.sh" record --session "$SESSION" --project "$PROJECT" \
        --source transcript --kind denial --component "$comp" \
        --reason "$tool denied $reason" --dedupe-id "$id" >/dev/null 2>&1
    done
}

scan_session() {
  local transcript="$1" sub subdir kind
  [ -f "$transcript" ] || return 0
  scan_transcript "$transcript" main squad
  subdir="$(dirname "$transcript")/$SESSION/subagents"
  if [ -n "$SESSION" ] && [ -d "$subdir" ]; then
    for sub in "$subdir"/agent-*.jsonl; do
      [ -f "$sub" ] || continue
      kind="$(jq -r '.agentType // empty' "${sub%.jsonl}.meta.json" 2>/dev/null)"
      scan_transcript "$sub" "${kind:-subagent}" all
    done
  fi
}

command -v jq >/dev/null 2>&1 || exit 0
if [ "${1:-}" = scan ]; then
  SESSION="${3:-}"; PROJECT="${4:-}"
  scan_session "${2:-}"
  exit 0
fi

INPUT="$(cat 2>/dev/null)"
[ -n "$INPUT" ] || exit 0
{ IFS= read -r CWD; IFS= read -r TRANSCRIPT; IFS= read -r SESSION; } < <(printf '%s' "$INPUT" \
  | jq -r '(.cwd // ""), (.transcript_path // ""), (.session_id // "")' 2>/dev/null)
[ -n "$TRANSCRIPT" ] || exit 0
[ -n "$CWD" ] && cd "$CWD" 2>/dev/null
PROJECT="$(bash "$HOOK_DIR/../core/hooks/squad-lore" resolve 2>/dev/null | sed -n 's/^DISPLAY_NAME=//p')"
scan_session "$TRANSCRIPT"
exit 0
