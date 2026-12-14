#!/usr/bin/env bash
# Commit gate: bin/m2-verify records evidence, hooks/guard.sh lets `git commit` through only when
# the current change set matches it. Fake Magento project, host PHP.
# Each run creates tests/.work/<timestamp>-gate/ and leaves it there (gitignored); delete it by hand.
# Usage: tests/gate.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/.." && pwd)
work="$here/.work/$(date +%Y%m%d-%H%M%S)-$$-gate"
proj="$work/magento"
mod="$proj/app/code/Acme/Demo"
mkdir -p "$proj/bin" "$proj/app/etc" "$mod/etc" "$mod/Model"
cat > "$proj/bin/magento" <<'PHP'
#!/usr/bin/env php
<?php
$fail = getenv('FAKE_DI_FAIL');
if ($fail && $fail !== '0' && ($argv[1] ?? '') === 'setup:di:compile') {
    echo "Compilation was started.\n" . rand(1, 9) . "/9 [==>  ] " . rand(10, 99) . "% 1 sec 200.0 MiB\n";
    echo $fail === '1' ? "di broken\n" : "di broken: $fail\n";
    exit(1);
}
echo "fake magento\n";
PHP
chmod +x "$proj/bin/magento"
printf '<?xml version="1.0"?>\n<config/>\n' > "$proj/app/etc/di.xml"
printf '<?php\nclass Foo {}\n' > "$mod/Model/Foo.php"
( cd "$proj" && git init -q -b feature/T-1 && git add -A && git -c user.name=t -c user.email=t@t commit -qm init )

export CLAUDE_PLUGIN_ROOT="$plugin" CLAUDE_PROJECT_DIR="$proj" HARNESS_GUARD_LOG="$work/guard-log.jsonl"
unset M2_EXEC HARNESS_ALLOW_COMMIT FAKE_DI_FAIL M2_SKIP_DI_COMPILE
cd "$proj" || exit 1

pass=0; failn=0
ok()   { pass=$((pass+1)); echo "ok   $1"; }
bad()  { failn=$((failn+1)); echo "FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/     | /' | head -12; }
commit_decision() { # -> "deny commit" | "none"
  local out
  out=$(jq -nc '{tool_name:"Bash", tool_input:{command:"git add -A && git commit -m x"}}' | "$plugin/hooks/guard.sh")
  [ -z "$out" ] && { echo none; return; }
  jq -r '.hookSpecificOutput | "\(.permissionDecision) \(.permissionDecisionReason | capture("guard: (?<g>[a-z]+)").g)"' <<<"$out"
}
expect_commit() { local got; got=$(commit_decision); [ "$got" = "$1" ] && ok "commit -> [$1]: $2" || bad "commit -> got [$got], expected [$1]: $2"; }
verify() { "$plugin/bin/m2-verify" "$@" 2>&1; }

expect_commit "none" "clean tree needs no evidence"

printf '<?php\nclass Foo { public function __construct() {} }\n' > "$mod/Model/Foo.php"
expect_commit "deny commit" "changed file, no evidence"

export FAKE_DI_FAIL=1
out=$(verify); rc=$?
[ "$rc" = 1 ] && grep -q "di broken" <<<"$out" && ok "m2-verify fails when di:compile fails (constructor changed)" || bad "m2-verify with failing di:compile: exit $rc" "$out"
[ ! -f "$proj/.git/magento-harness/evidence.json" ] && ok "failed verification records no evidence" || bad "evidence written after a failure"
expect_commit "deny commit" "after failed verification"
unset FAKE_DI_FAIL

out=$(verify); rc=$?
[ "$rc" = 0 ] && grep -q "OK" <<<"$out" && ok "m2-verify passes and records evidence" || bad "m2-verify: exit $rc" "$out"
jq -e '.checks | index("php-l") and index("di-compile")' "$proj/.git/magento-harness/evidence.json" >/dev/null \
  && ok "evidence lists the checks that ran (php-l, di-compile)" || bad "evidence checks" "$(cat "$proj/.git/magento-harness/evidence.json")"
expect_commit "none" "evidence matches"

out=$(verify); grep -q "already verified" <<<"$out" && ok "unchanged change set is not re-verified" || bad "second m2-verify" "$out"

out=$(FAKE_DI_FAIL=1 verify --force); rc=$?
[ "$rc" = 1 ] && ok "forced re-run fails when the environment broke" || bad "forced failing re-run: exit $rc" "$out"
expect_commit "deny commit" "a failed re-run invalidates evidence for the same change set"
out=$(verify); rc=$?
[ "$rc" = 0 ] && ok "passing re-run restores the evidence" || bad "re-run after failure: exit $rc" "$out"
expect_commit "none" "evidence restored"

printf '<?php\nclass Foo { public function __construct() {} public function x() {} }\n' > "$mod/Model/Foo.php"
expect_commit "deny commit" "edit after verification (test, fix, commit no longer works)"
got=$(jq -nc '{tool_name:"Bash", tool_input:{command:"git commit -m x"}}' | "$plugin/hooks/guard.sh" | jq -r .hookSpecificOutput.permissionDecisionReason)
grep -q "changed after the last successful verification" <<<"$got" && ok "message says files changed after verification" || bad "message" "$got"

printf '<?xml version="1.0"?>\n<config/>\n' > "$mod/etc/di.xml"
expect_commit "deny commit" "new untracked file counts as a change"

out=$(HARNESS_ALLOW_COMMIT=1 bash -c "jq -nc '{tool_name:\"Bash\", tool_input:{command:\"git commit -m x\"}}' | '$plugin/hooks/guard.sh'")
[ -z "$out" ] && ok "HARNESS_ALLOW_COMMIT=1 lets the commit through" || bad "override" "$out"

out=$("$plugin/hooks/stop-verify.sh" </dev/null 2>&1); rc=$?
[ "$rc" = 0 ] && ok "Stop hook verification passes" || bad "stop-verify exit $rc" "$out"
expect_commit "none" "evidence from the Stop hook is accepted by the gate"

git add -A && git -c user.name=t -c user.email=t@t commit -qm change
expect_commit "none" "after the commit the tree is clean again"

printf '<?php\nclass Foo {\n' > "$mod/Model/Foo.php"
out=$(verify); rc=$?
[ "$rc" = 1 ] && grep -q "php -l" <<<"$out" && ok "m2-verify reports a PHP syntax error" || bad "m2-verify syntax: exit $rc" "$out"
expect_commit "deny commit" "broken PHP cannot be committed"

out=$(cd "$work" && export CLAUDE_PROJECT_DIR="$work" && "$plugin/bin/m2-verify" 2>&1); rc=$?
[ "$rc" = 2 ] && ok "m2-verify outside a Magento project exits 2" || bad "outside: exit $rc" "$out"

# phpcs: a missing coding standard is an environment warning, a violation blocks.
mkdir -p "$proj/vendor/bin"
cat > "$proj/vendor/bin/phpcs" <<'SH'
#!/bin/sh
case "$FAKE_PHPCS" in
  missing) [ "$1" = "-i" ] && { echo "The installed coding standards are PSR12"; exit 0; }
           echo 'ERROR: the "Magento2" coding standard is not installed. The installed coding standards are PSR12'; exit 3 ;;
  violation) echo "x.php:1:1: error - Magento2.Security.LanguageConstruct.DirectOutput"; exit 2 ;;
  at:*) for f; do :; done; echo "$PWD/$f:${FAKE_PHPCS#at:}:1: error - Fake.Sniff.Found"; exit 2 ;;
  *) [ "$1" = "-i" ] && echo "The installed coding standards are Magento2"; exit 0 ;;
esac
SH
chmod +x "$proj/vendor/bin/phpcs"
printf '<?php\nclass Foo { public function y(): int { return 2; } }\n' > "$mod/Model/Foo.php"
edit_hook() { jq -nc --arg f "$mod/Model/Foo.php" '{tool_name:"Edit", tool_input:{file_path:$f}}' | "$plugin/hooks/post-edit.sh" 2>&1; }

out=$(FAKE_PHPCS=missing verify --force); rc=$?
[ "$rc" = 0 ] && jq -e '.checks | index("phpcs-unavailable")' .git/magento-harness/evidence.json >/dev/null \
  && ok "missing phpcs standard: m2-verify passes and records phpcs-unavailable" || bad "phpcs missing: exit $rc" "$out"
out=$(FAKE_PHPCS=missing edit_hook); rc=$?
[ "$rc" = 0 ] && ok "missing phpcs standard: per-edit hook does not block" || bad "post-edit with missing standard: exit $rc" "$out"
out=$(FAKE_PHPCS=missing "$plugin/hooks/session-start.sh" </dev/null 2>&1)
grep -q "coding-standard checks are SKIPPED" <<<"$out" && ok "missing phpcs standard: session-start tells the user" || bad "session-start note" "$out"

out=$(FAKE_PHPCS=violation verify --force); rc=$?
[ "$rc" = 1 ] && grep -q "phpcs" <<<"$out" && ok "phpcs violation: m2-verify fails" || bad "phpcs violation: exit $rc" "$out"
out=$(FAKE_PHPCS=violation edit_hook); rc=$?
[ "$rc" = 2 ] && ok "phpcs violation: per-edit hook blocks" || bad "post-edit with violation: exit $rc" "$out"

out=$(FAKE_PHPCS=ok verify --force); rc=$?
[ "$rc" = 0 ] && jq -e '.checks | index("phpcs")' .git/magento-harness/evidence.json >/dev/null \
  && ok "phpcs clean: m2-verify passes with phpcs in the evidence" || bad "phpcs ok: exit $rc" "$out"
out=$(FAKE_PHPCS=ok "$plugin/hooks/session-start.sh" </dev/null 2>&1)
grep -q "coding-standard checks are SKIPPED" <<<"$out" && bad "session-start warns although the standard is installed" || ok "installed standard: no session-start warning"

# phpcs reports only what the change introduced: a violation on an untouched line of a legacy file is not its fault.
printf '<?php\nclass Bar\n{\n    public function a() { return 1; }\n}\n' > "$mod/Model/Bar.php"
git add -A && git -c user.name=t -c user.email=t@t commit -qm "legacy Bar"
printf '<?php\nclass Bar\n{\n    public function a() { return 2; }\n}\n' > "$mod/Model/Bar.php"
out=$(FAKE_PHPCS=at:2 verify --force); rc=$?
[ "$rc" = 0 ] && ok "phpcs: violation on an untouched line (pre-existing) does not fail m2-verify" || bad "pre-existing phpcs violation: exit $rc" "$out"
out=$(FAKE_PHPCS=at:4 verify --force); rc=$?
[ "$rc" = 1 ] && grep -q "Fake.Sniff" <<<"$out" && ok "phpcs: violation on a changed line fails m2-verify" || bad "new phpcs violation: exit $rc" "$out"
bar_hook() { jq -nc --arg f "$mod/Model/Bar.php" '{tool_name:"Edit", tool_input:{file_path:$f}}' | "$plugin/hooks/post-edit.sh" 2>&1; }
out=$(FAKE_PHPCS=at:2 bar_hook); rc=$?
[ "$rc" = 0 ] && ok "phpcs: per-edit hook ignores a pre-existing violation" || bad "post-edit pre-existing: exit $rc" "$out"
out=$(FAKE_PHPCS=at:4 bar_hook); rc=$?
[ "$rc" = 2 ] && ok "phpcs: per-edit hook blocks a violation on a changed line" || bad "post-edit new violation: exit $rc" "$out"
printf '<?php\nclass Baz {}\n' > "$mod/Model/Baz.php"
out=$(FAKE_PHPCS=at:1 verify --force); rc=$?
[ "$rc" = 1 ] && ok "phpcs: every line of a new file counts" || bad "new file phpcs: exit $rc" "$out"

# Deleted files and non-PHP files are part of the change set.
rm -f "$mod/Model/Baz.php"
git checkout -q -- "$mod/Model/Bar.php"
expect_commit "none" "clean tree before the deletion tests"
git rm -q "$mod/Model/Bar.php"
expect_commit "deny commit" "deleting a PHP class needs verification"
out=$(verify); rc=$?
[ "$rc" = 0 ] && jq -e '.checks | index("di-compile")' .git/magento-harness/evidence.json >/dev/null \
  && ok "deleted PHP file: m2-verify runs di:compile" || bad "deleted PHP: exit $rc" "$out $(cat .git/magento-harness/evidence.json)"
expect_commit "none" "deletion verified"
out=$(FAKE_DI_FAIL=1 verify --force); rc=$?
[ "$rc" = 1 ] && ok "deleted PHP file: a broken DI config fails verification" || bad "deleted PHP + di fail: exit $rc" "$out"
git -c user.name=t -c user.email=t@t commit -qm "remove Bar"
printf '{"acme_demo": {"column": {"id": true}}}\n' > "$mod/etc/db_schema_whitelist.json"
expect_commit "deny commit" "a JSON-only change needs verification"
out=$(verify); rc=$?
[ "$rc" = 0 ] && jq -e '.checks | index("json")' .git/magento-harness/evidence.json >/dev/null \
  && ok "valid JSON: m2-verify passes with the json check" || bad "json ok: exit $rc" "$out"
expect_commit "none" "JSON change verified"
printf '{"acme_demo": \n' > "$mod/etc/db_schema_whitelist.json"
out=$(verify); rc=$?
[ "$rc" = 1 ] && grep -q "=== json ===" <<<"$out" && ok "broken JSON fails m2-verify" || bad "broken json: exit $rc" "$out"

# The commit must take the whole verified change set (m2-verify checked the working tree).
git checkout -q -- . 2>/dev/null; git clean -fdq app/code
printf '<?php\nclass Foo { public function q(): int { return 1; } }\n' > "$mod/Model/Foo.php"
printf '<?php\nclass Qux {}\n' > "$mod/Model/Qux.php"
verify >/dev/null
cd_commit() {
  local o; o=$(jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c}}' | "$plugin/hooks/guard.sh")
  [ -z "$o" ] && echo ALLOW || jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$o"
}
got=$(cd_commit 'git commit -m "first part"')
grep -q "leave out part of the verified change set.*Qux.php (untracked).*Foo.php (not staged)" <<<"$got" && ok "scope: commit without staging is denied and names what is left out" || bad "scope unstaged" "$got"
got=$(cd_commit 'git commit -am "tracked only"')
grep -q "Qux.php (untracked)" <<<"$got" && ! grep -q "Foo.php" <<<"$got" && ok "scope: commit -a still leaves the untracked file out" || bad "scope -a" "$got"
got=$(cd_commit "git add $mod/Model/Foo.php && git commit -m 'only Foo'")
grep -q "Qux.php (untracked)" <<<"$got" && ok "scope: git add of one file, then commit, is denied (partial)" || bad "scope partial add" "$got"
got=$(cd_commit "git commit -m x $mod/Model/Foo.php")
grep -q "Qux.php (untracked)" <<<"$got" && ok "scope: pathspec commit of one file is denied" || bad "scope pathspec" "$got"
[ "$(cd_commit 'git add -A && git commit -m "all of it"')" = ALLOW ] && ok "scope: git add -A && git commit is allowed" || bad "scope add -A" "$(cd_commit 'git add -A && git commit -m x')"
[ "$(cd_commit 'git add app/code && git commit -m x')" = ALLOW ] && ok "scope: git add of the verified path, then commit, is allowed" || bad "scope add path"
git add "$mod/Model/Qux.php"
[ "$(cd_commit "git commit -m x -- app/code")" = ALLOW ] && ok "scope: pathspec covering the whole change set is allowed" || bad "scope covering pathspec" "$(cd_commit 'git commit -m x -- app/code')"
git add -A
[ "$(cd_commit 'git commit -m "staged by hand"')" = ALLOW ] && ok "scope: everything staged -> allowed" || bad "scope all staged"
git -c user.name=t -c user.email=t@t commit -qm "scope tests"

# Baseline: failures that were there before the change (m2-verify --baseline on a clean tree) do not block.
rm -f "$mod/etc/db_schema_whitelist.json"
mkdir -p "$proj/dev/tests/unit" "$mod/Test/Unit"
printf '<phpunit/>\n' > "$proj/dev/tests/unit/phpunit.xml.dist"
printf '<?php\nclass FooTest {}\n' > "$mod/Test/Unit/FooTest.php"
cat > "$proj/vendor/bin/phpunit" <<'SH'
#!/bin/sh
echo "PHPUnit 9.6.0 by Sebastian Bergmann and contributors."
echo "Time: 00:00.$(od -An -N2 -tu2 /dev/urandom | tr -d ' '), Memory: 6.00 MB"
case "$FAKE_PHPUNIT" in
  "") echo "OK (1 test)"; exit 0 ;;
  fatal) echo "PHP Fatal error:  Uncaught Error: Class Gone not found in /x/Legacy.php:3"; exit 255 ;;
esac
echo "There were failures:"; i=0
for t in $(echo "$FAKE_PHPUNIT" | tr ',' ' '); do i=$((i+1)); echo; echo "$i) $t"; echo "Failed asserting that false is true."; done
echo "FAILURES!"; exit 1
SH
chmod +x "$proj/vendor/bin/phpunit"
git add -A && git -c user.name=t -c user.email=t@t commit -qm "unit tests"
base="$proj/.git/magento-harness/baseline.json"
old='Acme\Demo\Test\Unit\FooTest::testOld'
new='Acme\Demo\Test\Unit\FooTest::testNew'

printf '<?php\nclass Foo { public function __construct(int $a = 1) {} }\n' > "$mod/Model/Foo.php"
out=$(FAKE_DI_FAIL=1 verify); rc=$?
[ "$rc" = 1 ] && grep -q "m2-verify --baseline" <<<"$out" && ok "baseline: without one, a failure says how to record pre-existing failures" || bad "no baseline: exit $rc" "$out"
out=$(verify --baseline); rc=$?
[ "$rc" = 1 ] && grep -q "clean tree" <<<"$out" && [ ! -f "$base" ] && ok "baseline: refused on a dirty tree" || bad "baseline on dirty tree: exit $rc" "$out"
git stash -q -u
out=$(FAKE_DI_FAIL=1 FAKE_PHPUNIT="$old" verify --baseline); rc=$?
[ "$rc" = 0 ] && jq -e '(.failures | has("di-compile") and has("phpunit:app/code/Acme/Demo")) and (.ran | index("phpunit:app/code/Acme/Demo"))' "$base" >/dev/null \
  && ok "baseline: records di:compile and phpunit failures on a clean tree" || bad "baseline: exit $rc" "$out $(cat "$base" 2>/dev/null)"
git stash pop -q

out=$(FAKE_DI_FAIL=1 FAKE_PHPUNIT="$old" verify --force); rc=$?
[ "$rc" = 0 ] && jq -e '.checks | index("di-compile-preexisting") and index("phpunit-preexisting:app/code/Acme/Demo")' .git/magento-harness/evidence.json >/dev/null \
  && grep -q "did NOT check this change's DI" <<<"$out" \
  && ok "baseline: the same di:compile and phpunit failures pass, recorded as pre-existing" || bad "pre-existing: exit $rc" "$out"
expect_commit "none" "change verified against the baseline"
out=$(FAKE_DI_FAIL=1 FAKE_PHPUNIT="$old,$new" verify --force); rc=$?
[ "$rc" = 1 ] && grep -A3 "not in the baseline" <<<"$out" | grep -qF "$new" && ! grep -A3 "not in the baseline" <<<"$out" | grep -qF "$old" \
  && ok "baseline: a new failing test fails, and only it is listed as new" || bad "new phpunit failure: exit $rc" "$out"
out=$(FAKE_DI_FAIL="Foo has a broken argument" FAKE_PHPUNIT="$old" verify --force); rc=$?
[ "$rc" = 1 ] && grep -q "Foo has a broken argument" <<<"$out" && ok "baseline: a different di:compile error fails" || bad "new di error: exit $rc" "$out"
out=$(FAKE_DI_FAIL=1 FAKE_PHPUNIT=fatal verify --force); rc=$?
[ "$rc" = 1 ] && ok "baseline: a PHP fatal instead of the recorded failing test fails" || bad "fatal vs baseline: exit $rc" "$out"
cp "$base" "$work/baseline.json"
jq '.head = "0000000000000000000000000000000000000000"' "$work/baseline.json" > "$base"
out=$(FAKE_DI_FAIL=1 FAKE_PHPUNIT="$old" verify --force); rc=$?
[ "$rc" = 1 ] && ok "baseline: one recorded on a commit that is not an ancestor of HEAD is ignored" || bad "foreign baseline: exit $rc" "$out"
cp "$work/baseline.json" "$base"
git add -A && git -c user.name=t -c user.email=t@t commit -qm "ctor"
printf '<?php\nclass Foo { public function __construct(int $a = 2) {} }\n' > "$mod/Model/Foo.php"
out=$(FAKE_DI_FAIL=1 FAKE_PHPUNIT="$old" verify); rc=$?
[ "$rc" = 0 ] && ok "baseline: still counts after a later commit (recorded on an ancestor)" || bad "ancestor baseline: exit $rc" "$out"
git stash -q -u
out=$(FAKE_DI_FAIL=0 FAKE_PHPUNIT=fatal verify --baseline); rc=$?
git stash pop -q
out=$(FAKE_PHPUNIT=fatal verify --force); rc=$?
[ "$rc" = 0 ] && ok "baseline: a recorded PHP fatal matches although timings differ" || bad "fatal baseline: exit $rc" "$out"

echo
echo "passed: $pass, failed: $failn   (work dir: $work)"
[ "$failn" -eq 0 ]
