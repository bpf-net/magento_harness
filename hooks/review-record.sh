#!/usr/bin/env bash
# SubagentStop for magento-harness:magento-reviewer and magento-harness:magento-security-reviewer:
# records the verdict for the current change set in .git/magento-harness/reviews.json, where the
# Stop hook (blockers stop the turn) and the commit gate (SHIP required) read it.
# A report without a VERDICT line is sent back to the reviewer once to add it.
# A run whose transcript shows no `git diff` did not look at the change: it is sent back once to read it,
# and if it still has not, its verdict is recorded as UNREAD, which the commit gate does not accept.

input=$(cat)
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
harness_init || exit 0
command -v jq >/dev/null 2>&1 || exit 0
harness_git_ok || exit 0
state=$(harness_state_dir) || exit 0

agent=$(jq -r '.agent_type // empty' <<<"$input")
case "$agent" in
  magento-harness:magento-reviewer|magento-harness:magento-security-reviewer) ;;
  *) exit 0 ;;
esac

msg=$(jq -r '.last_assistant_message // ""' <<<"$input")
line=$(grep -oE 'VERDICT:[[:space:]]*(SHIP|BLOCKERS[[:space:]]*\([0-9]+\))' <<<"$msg" | tail -n 1)

if [ -z "$line" ]; then
  if [ "$(jq -r '.stop_hook_active // false' <<<"$input")" != "true" ]; then
    jq -n '{decision:"block", reason:"End your report with exactly one line: VERDICT: SHIP or VERDICT: BLOCKERS (<n>). The harness reads it."}'
  fi
  exit 0
fi

verdict=SHIP; blockers=0
if [[ "$line" == *BLOCKERS* ]]; then
  verdict=BLOCKERS
  blockers=$(grep -oE '[0-9]+' <<<"$line")
  [ "$blockers" = 0 ] && verdict=SHIP
fi

# Did the reviewer read the diff itself? The transcript is written asynchronously, but the diff is read
# at the start of a review, long before the end; without a transcript (older Claude Code) it is unknown.
diff_read=unknown
tpath=$(jq -r '.agent_transcript_path // empty' <<<"$input"); tpath=${tpath/#\~/$HOME}
if [ -n "$tpath" ] && [ -r "$tpath" ]; then
  if jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Bash") | .input.command // empty' "$tpath" 2>/dev/null \
       | grep -qE '(^|[^[:alnum:]_-])git([[:space:]]+(-C[[:space:]]+[^[:space:]]+|--no-pager|-c[[:space:]]+[^[:space:]]+))*[[:space:]]+diff'; then
    diff_read=yes
  else
    diff_read=no
  fi
fi
if [ "$diff_read" = no ]; then
  if [ "$(jq -r '.stop_hook_active // false' <<<"$input")" != "true" ]; then
    jq -n '{decision:"block", reason:"You gave a verdict without reading the change. Run git status and git diff HEAD (Bash), read the changed files, then give your report and VERDICT line again."}'
    exit 0
  fi
  verdict=UNREAD
fi

mapfile -t files < <(harness_changed_files)
hash=$(harness_state_hash "${files[@]}")
reviews="$state/reviews.json"
ts=$(date -u +%FT%TZ)

# Both reviewers can finish at the same time: read-modify-write under a lock, through a temp file of
# its own, or one verdict overwrites the other.
record() {
  local tmp
  jq -e 'type == "object"' "$reviews" >/dev/null 2>&1 || echo '{}' > "$reviews"
  tmp=$(mktemp "$reviews.XXXXXX") || return 1
  if jq --arg a "$agent" --arg h "$hash" --arg v "$verdict" --argjson b "$blockers" --arg ts "$ts" --arg d "$diff_read" '.[$a] = {hash:$h, verdict:$v, blockers:$b, diff_read:$d, ts:$ts}' "$reviews" > "$tmp"; then
    mv "$tmp" "$reviews"
  else
    rm -f "$tmp"; return 1
  fi
}
harness_locked "$state/reviews.lock" record \
  || echo "[magento-harness] the $agent verdict could not be recorded in $reviews; run the reviewer again." >&2
exit 0
