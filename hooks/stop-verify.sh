#!/usr/bin/env bash
# Stop: before Claude hands the turn back, verify whatever changed in custom code with bin/m2-verify
# (php -l, phpcs, xml, phpstan, di:compile when DI changed, unit tests of touched modules).
# Then: a reviewer verdict "BLOCKERS" recorded for exactly this change set (hooks/review-record.sh)
# also stops the turn.
# Exit 2 = Claude does not stop; it sees the failures and keeps working.
# Nothing runs when the change set is identical to the last verified one (evidence.json).
# Needs the Magento root to be the top of its own git repository (see lib.sh).
#
# Knobs (env, e.g. in .claude/settings.local.json -> "env"):
#   M2_VERIFY_PATHS       space-separated paths to watch   (default: app/code)
#   M2_SKIP_DI_COMPILE=1  skip setup:di:compile
#   M2_VERIFY_MAX_TRIES   failed rounds in one turn before giving up   (default: 3)
#   M2_VERIFY_STOP_BUDGET seconds m2-verify may take here (default: 540, below the hook's 600 s
#                         timeout): past it the run is stopped and the user is told to run
#                         m2-verify by hand, instead of Claude Code killing the hook silently
#
# m2-verify exit 2 (cannot verify here, e.g. no jq or no state dir) is not a fault in the code: the
# turn ends and the user sees why, instead of Claude being sent to fix something it cannot.

input=""
[ -t 0 ] || input=$(cat)   # empty when run by hand
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
harness_init || exit 0
command -v jq >/dev/null 2>&1 || exit 0   # session-start already says that nothing is checked without jq
harness_git_ok || exit 0
state=$(harness_state_dir) || exit 0

# The round counter is per turn: a Stop that was not caused by this hook (stop_hook_active false)
# starts a new turn, so failures left over from an earlier turn do not count.
[ "$(jq -r '.stop_hook_active' <<<"$input" 2>/dev/null)" = "false" ] && : > "$state/tries"

mapfile -t files < <(harness_changed_files)
[ "${#files[@]}" -gt 0 ] || exit 0

budget=${M2_VERIFY_STOP_BUDGET:-540}
[[ "$budget" =~ ^[0-9]+$ ]] || budget=540
# GNU timeout signals the whole process group (m2-verify, m2, docker exec ...); macOS has it as gtimeout.
to=$(command -v timeout || command -v gtimeout)
if [ -n "$to" ]; then
  out=$("$to" -k 10 "$budget" "$HARNESS_PLUGIN_ROOT/bin/m2-verify" --quiet 2>&1); rc=$?
else
  out=$("$HARNESS_PLUGIN_ROOT/bin/m2-verify" --quiet 2>&1); rc=$?
fi
if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then
  # Not a failure of the change: the checks (di:compile, unit tests) outlast what a Stop hook may take.
  jq -n --arg m "End-of-turn verification did not finish within ${budget} s (setup:di:compile / tests) and was stopped - the changes are NOT verified and commits stay blocked. Run it by hand: ! m2-verify" \
    '{systemMessage: $m}'
  exit 0
fi
if [ "$rc" = 2 ]; then
  jq -n --arg m "End-of-turn verification could not run (this is not a code error): $(head -c 400 <<<"$out")" \
    '{systemMessage: $m}'
  exit 0
fi
if [ "$rc" = 0 ]; then
  # Verified. A reviewer verdict with blockers for exactly this change set still stops the turn.
  hash=$(harness_state_hash "${files[@]}")
  blocked=$(jq -r --arg h "$hash" 'to_entries[] | select(.value.hash == $h and .value.verdict == "BLOCKERS")
            | "\(.key | sub("^magento-harness:"; "")): \(.value.blockers) blocker(s)"' "$state/reviews.json" 2>/dev/null)
  if [ -z "$blocked" ]; then
    : > "$state/tries"
    exit 0
  fi
  out="The reviewer reported blockers for this exact change set:
$blocked
Fix them, then run the reviewer again on the new diff."
fi

tries=$(( $(cat "$state/tries" 2>/dev/null || echo 0) + 1 ))
if [ "$tries" -ge "${M2_VERIFY_MAX_TRIES:-3}" ]; then
  : > "$state/tries"
  jq -n --arg m "Verification still fails after $tries attempts - handing control back. Details: run m2-verify in the project directory." \
    '{systemMessage: $m}'
  exit 0
fi
echo "$tries" > "$state/tries"

printf 'Verification failed (round %s).\n%s\n' "$tries" "$out" >&2
exit 2
