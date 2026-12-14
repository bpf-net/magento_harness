#!/usr/bin/env bash
# Smoke test of the hooks and m2 against a throwaway fake Magento project (host PHP, no container).
# Each run creates tests/.work/<timestamp>/ and leaves it there (gitignored); delete it by hand.
# Usage: tests/smoke.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/.." && pwd)
work="$here/.work/$(date +%Y%m%d-%H%M%S)-$$"
proj="$work/magento"
outside="$work/not-magento"
mkdir -p "$proj/bin" "$proj/app/etc" "$proj/app/code/Acme/Demo/etc" "$outside"

pass=0; failn=0
check() { # name expected_exit actual_exit [output] [grep-pattern]
  local ok=1
  [ "$2" = "$3" ] || ok=0
  if [ "$ok" = 1 ] && [ -n "${5:-}" ]; then grep -q -- "$5" <<<"$4" || ok=0; fi
  if [ "$ok" = 1 ]; then pass=$((pass+1)); echo "ok   $1"
  else failn=$((failn+1)); echo "FAIL $1 (exit $3, expected $2)"; printf '%s\n' "${4:-}" | sed 's/^/     | /' | head -20; fi
}

printf '#!/usr/bin/env php\n<?php if (getenv("FAKE_DI_FAIL") && ($argv[1] ?? "") === "setup:di:compile") { echo "di broken\\n"; exit(1); } echo "fake magento\\n";\n' > "$proj/bin/magento"
chmod +x "$proj/bin/magento"
printf '<?xml version="1.0"?>\n<config/>\n' > "$proj/app/etc/di.xml"
( cd "$proj" && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -qm init )

export CLAUDE_PLUGIN_ROOT="$plugin"
unset M2_EXEC

# m2
out=$(cd "$proj/app/code" && "$plugin/bin/m2" bin/magento 2>&1); check "m2 finds root from a subdirectory" 0 $? "$out" "fake magento"
out=$(cd "$outside" && CLAUDE_PROJECT_DIR="$outside" "$plugin/bin/m2" bin/magento 2>&1); check "m2 refuses outside Magento" 2 $? "$out" "no Magento 2 project"

# session-start
out=$(CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/session-start.sh" </dev/null 2>&1); check "session-start prints rules" 0 $? "$out" "Find out, don't guess"
out=$(CLAUDE_PROJECT_DIR="$outside" bash -c "cd '$outside' && '$plugin/hooks/session-start.sh'" </dev/null 2>&1); check "session-start silent outside Magento" 0 $? "$out"
[ -z "$out" ] || { failn=$((failn+1)); echo "FAIL session-start printed output outside Magento"; }
out=$(CLAUDE_PROJECT_DIR="$proj" MAGENTO_HARNESS_DISABLE=1 "$plugin/hooks/session-start.sh" </dev/null 2>&1); check "MAGENTO_HARNESS_DISABLE=1 silences hooks" 0 $? "$out"
[ -z "$out" ] || { failn=$((failn+1)); echo "FAIL session-start printed output with MAGENTO_HARNESS_DISABLE=1"; }

# post-edit
edit() { jq -n --arg f "$1" '{tool_name:"Edit", tool_input:{file_path:$f}}' | CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/post-edit.sh" 2>&1; }
printf '<?php\nclass Ok {}\n' > "$proj/app/code/Acme/Demo/Ok.php"
out=$(edit "$proj/app/code/Acme/Demo/Ok.php"); check "post-edit: valid PHP passes" 0 $? "$out"
printf '<?php\nclass Broken {\n' > "$proj/app/code/Acme/Demo/Broken.php"
out=$(edit "$proj/app/code/Acme/Demo/Broken.php"); check "post-edit: broken PHP blocks" 2 $? "$out" "php -l failed"
printf '<config><a></config>\n' > "$proj/app/code/Acme/Demo/etc/bad.xml"
if php -r 'exit(class_exists("DOMDocument") ? 0 : 1);'; then
  out=$(edit "$proj/app/code/Acme/Demo/etc/bad.xml"); check "post-edit: broken XML blocks" 2 $? "$out" "tag mismatch"
else
  out=$(edit "$proj/app/code/Acme/Demo/etc/bad.xml"); check "post-edit: XML check skipped without ext-dom (host PHP)" 0 $? "$out"
fi
out=$(edit "$outside/x.php"); check "post-edit: file outside project ignored" 0 $? "$out"

# stop-verify (no phpstan/phpunit in the fake project; di.xml change runs the fake bin/magento)
mv "$proj/app/code/Acme/Demo/Broken.php" "$work/Broken.php.off"
mv "$proj/app/code/Acme/Demo/etc/bad.xml" "$work/bad.xml.off"
printf '<?xml version="1.0"?>\n<config/>\n' > "$proj/app/code/Acme/Demo/etc/di.xml"
out=$(CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/stop-verify.sh" </dev/null 2>&1); check "stop-verify: passes and records state" 0 $? "$out"
test -s "$proj/.git/magento-harness/evidence.json"; check "stop-verify: state kept inside .git" 0 $?
out=$(cd "$proj" && git status --porcelain --ignored | grep -c magento-harness); check "stop-verify: nothing written to the working tree" 0 "$out"
out=$(CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/stop-verify.sh" </dev/null 2>&1); check "stop-verify: unchanged state runs nothing" 0 $? "$out"
[ -z "$out" ] || { failn=$((failn+1)); echo "FAIL stop-verify printed output for an already verified state"; }

printf '<?xml version="1.0"?>\n<config><!-- v2 --></config>\n' > "$proj/app/code/Acme/Demo/etc/di.xml"
export FAKE_DI_FAIL=1
out=$(CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/stop-verify.sh" </dev/null 2>&1); check "stop-verify: failure blocks the turn (round 1)" 2 $? "$out" "di broken"
out=$(CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/stop-verify.sh" </dev/null 2>&1); check "stop-verify: round 2 still blocks" 2 $? "$out" "round 2"
out=$(CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/stop-verify.sh" </dev/null 2>&1); check "stop-verify: round 3 gives control back" 0 $? "$out" "systemMessage"
unset FAKE_DI_FAIL
out=$(CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/stop-verify.sh" </dev/null 2>&1); check "stop-verify: passes after the fix" 0 $? "$out"

# The round limit is per turn: a turn that ended with failures does not shorten the next one.
stop() { jq -nc --argjson a "$1" '{hook_event_name:"Stop", stop_hook_active:$a}' | CLAUDE_PROJECT_DIR="$proj" "$plugin/hooks/stop-verify.sh" 2>&1; }
printf '<?xml version="1.0"?>\n<config><!-- v3 --></config>\n' > "$proj/app/code/Acme/Demo/etc/di.xml"
export FAKE_DI_FAIL=1
out=$(stop false); check "stop-verify: new turn, round 1" 2 $? "$out" "round 1"
out=$(stop true); check "stop-verify: same turn, round 2" 2 $? "$out" "round 2"
out=$(stop false); check "stop-verify: next turn starts again at round 1" 2 $? "$out" "round 1"
unset FAKE_DI_FAIL

# m2-verify exit 2 (cannot verify) is not a code failure: the turn ends with a note for the user.
fake="$work/fakeplugin"; mkdir -p "$fake/bin"; ln -s "$plugin/hooks" "$fake/hooks"
printf '#!/bin/sh\necho "m2-verify: cannot create the state directory" >&2; exit 2\n' > "$fake/bin/m2-verify"; chmod +x "$fake/bin/m2-verify"
out=$(printf '{"stop_hook_active":false}' | CLAUDE_PLUGIN_ROOT="$fake" CLAUDE_PROJECT_DIR="$proj" "$fake/hooks/stop-verify.sh" 2>&1); rc=$?
check "stop-verify: m2-verify cannot verify (exit 2) -> turn not blocked, user told why" 0 $rc "$out" "could not run.*state directory"
# A run longer than the Stop hook's budget is stopped and reported, not killed silently by Claude Code.
printf '#!/bin/sh\nsleep 31.4159 & wait\n' > "$fake/bin/m2-verify"
start=$(date +%s)
out=$(printf '{"stop_hook_active":false}' | M2_VERIFY_STOP_BUDGET=1 CLAUDE_PLUGIN_ROOT="$fake" CLAUDE_PROJECT_DIR="$proj" "$fake/hooks/stop-verify.sh" 2>&1); rc=$?
took=$(( $(date +%s) - start ))
check "stop-verify: over the time budget -> stopped, turn not blocked, user told to run m2-verify" 0 $rc "$out" "did not finish within 1 s.*m2-verify"
[ "$took" -lt 15 ] && { pass=$((pass+1)); echo "ok   stop-verify: the budget is enforced (${took}s)"; } || { failn=$((failn+1)); echo "FAIL stop-verify took ${took}s with a 1 s budget"; }
left=$(pgrep -f '^sleep 31\.4159$')
[ -n "$left" ] && { failn=$((failn+1)); echo "FAIL the timed-out run left a child process behind"; kill $left; } || { pass=$((pass+1)); echo "ok   stop-verify: the timed-out run's children are stopped too"; }
tries=$(cat "$proj/.git/magento-harness/tries" 2>/dev/null); [ -z "$tries" ] && { pass=$((pass+1)); echo "ok   stop-verify: exit 2 does not count as a failed round"; } || { failn=$((failn+1)); echo "FAIL tries=$tries after exit 2"; }

# umbrella repo: Magento root below the git top level -> end-of-turn verification off, session-start says so
umb="$work/umbrella"; mkdir -p "$umb"; cp -r "$proj" "$umb/shop"; mv "$umb/shop/.git" "$work/shop.git.off"
( cd "$umb" && git init -q -b main )
out=$(CLAUDE_PROJECT_DIR="$umb/shop" "$plugin/hooks/session-start.sh" </dev/null 2>&1); check "session-start: warns in an umbrella repo" 0 $? "$out" "verification .* is OFF"
out=$(CLAUDE_PROJECT_DIR="$umb/shop" "$plugin/hooks/stop-verify.sh" </dev/null 2>&1); check "stop-verify: skips in an umbrella repo" 0 $? "$out"

echo
echo "passed: $pass, failed: $failn   (work dir: $work)"
[ "$failn" -eq 0 ]
