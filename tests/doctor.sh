#!/usr/bin/env bash
# m2-doctor and m2-guard-report against a fake Magento project (host PHP, no container).
# Each run creates tests/.work/<timestamp>-doctor/ and leaves it there (gitignored); delete it by hand.
# Usage: tests/doctor.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/.." && pwd)
work="$here/.work/$(date +%Y%m%d-%H%M%S)-$$-doctor"
proj="$work/magento"
mkdir -p "$proj/bin" "$proj/app/etc" "$work/outside"
printf '#!/usr/bin/env php\n<?php echo "Magento CLI fake\\n";\n' > "$proj/bin/magento"
chmod +x "$proj/bin/magento"
printf '<?xml version="1.0"?>\n<config/>\n' > "$proj/app/etc/di.xml"
( cd "$proj" && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -qm init )

export CLAUDE_PLUGIN_ROOT="$plugin" HARNESS_GUARD_LOG="$work/guard-log.jsonl"
unset M2_EXEC MAGENTO_HARNESS_DISABLE M2_SKIP_DI_COMPILE
for v in $(env | grep -oE '^HARNESS_ALLOW_[A-Z]+'); do unset "$v"; done

pass=0; failn=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { failn=$((failn+1)); echo "FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/     | /' | head -20; }
doctor() { (cd "$1" && CLAUDE_PROJECT_DIR="$1" "$plugin/bin/m2-doctor" "${@:2}" 2>&1); }

out=$(doctor "$work/outside"); rc=$?
[ "$rc" = 2 ] && grep -q "no Magento 2 project" <<<"$out" && ok "outside Magento: exit 2" || bad "outside: exit $rc" "$out"

before=$(cd "$proj" && git status --porcelain --ignored)
out=$(doctor "$proj"); rc=$?
[ "$rc" = 0 ] && ok "fake project: no FAIL, exit 0" || bad "fake project: exit $rc" "$out"
grep -q "^OK    magento .*Magento CLI fake" <<<"$out" && ok "runs bin/magento through m2" || bad "magento line" "$out"
grep -q "^OK    git .*own repository" <<<"$out" && ok "own git repository detected" || bad "git line" "$out"
grep -q "^WARN  mcp .*Bricklayer not installed" <<<"$out" && ok "missing Bricklayer is a warning" || bad "mcp line" "$out"
grep -q "^WARN  phpcs" <<<"$out" && ok "missing phpcs is a warning" || bad "phpcs line" "$out"
after=$(cd "$proj" && git status --porcelain --ignored)
[ "$before" = "$after" ] && ok "read-only: the project tree is unchanged" || bad "doctor wrote to the project" "$after"

out=$(HARNESS_ALLOW_GIT=1 M2_SKIP_DI_COMPILE=1 doctor "$proj")
grep -q "^WARN  overrides .*HARNESS_ALLOW_GIT" <<<"$out" && ok "active HARNESS_ALLOW_* is reported" || bad "overrides" "$out"
grep -q "^WARN  di-compile" <<<"$out" && ok "M2_SKIP_DI_COMPILE is reported" || bad "di-compile" "$out"

out=$(MAGENTO_HARNESS_DISABLE=1 doctor "$proj")
grep -q "^WARN  harness .*MAGENTO_HARNESS_DISABLE" <<<"$out" && ok "MAGENTO_HARNESS_DISABLE is reported, checks still run" || bad "disable" "$out"

( cd "$work/outside" && git init -q -b main )
mkdir -p "$work/outside/shop/bin" "$work/outside/shop/app/etc"
cp "$proj/bin/magento" "$work/outside/shop/bin/"; cp "$proj/app/etc/di.xml" "$work/outside/shop/app/etc/"
out=$(doctor "$work/outside/shop")
grep -q "^WARN  git .*commit gate are OFF" <<<"$out" && ok "Magento inside an umbrella repo: gate reported off" || bad "umbrella" "$out"

out=$(doctor "$proj" --json); rc=$?
[ "$rc" = 0 ] && jq -se 'length > 5 and all(.[]; has("level") and has("check"))' <<<"$out" >/dev/null \
  && ok "--json: one object per check" || bad "--json" "$out"

# phpstan / phpunit: reported under the same conditions m2-verify runs them
grep -q "^INFO  phpstan .*not run" <<<"$(doctor "$proj")" && ok "phpstan: no config -> INFO, not run" || bad "phpstan none" "$(doctor "$proj")"
touch "$proj/phpstan.dist.neon"
out=$(doctor "$proj"); grep -q "^WARN  phpstan .*vendor/bin/phpstan is missing" <<<"$out" && ok "phpstan: config without vendor/bin/phpstan is a warning" || bad "phpstan no binary" "$out"
mkdir -p "$proj/vendor/bin" "$proj/dev/tests/unit"; touch "$proj/vendor/bin/phpstan" "$proj/vendor/bin/phpunit"
out=$(doctor "$proj"); grep -q "^OK    phpstan .*phpstan.dist.neon: m2-verify runs phpstan" <<<"$out" && ok "phpstan: phpstan.dist.neon alone counts (only one of three names exists)" || bad "phpstan.dist.neon" "$out"
touch "$proj/dev/tests/unit/phpunit.xml"
out=$(doctor "$proj"); grep -q "^OK    phpunit .*dev/tests/unit/phpunit.xml: m2-verify runs" <<<"$out" && ok "phpunit: phpunit.xml without .dist counts" || bad "phpunit.xml" "$out"
rm -f "$proj/vendor/bin/phpunit"
out=$(doctor "$proj"); grep -q "^WARN  phpunit .*vendor/bin/phpunit is missing" <<<"$out" && ok "phpunit: config without vendor/bin/phpunit is a warning" || bad "phpunit no binary" "$out"
rm -rf "$proj/vendor" "$proj/dev" "$proj/phpstan.dist.neon"

# guard report
cat > "$HARNESS_GUARD_LOG" <<'EOF'
{"ts":"2026-11-30T10:00:00Z","guard":"git","decision":"deny","project":"/p/shop","tool":"Bash","subject":"git push"}
{"ts":"2026-12-01T10:00:00Z","guard":"secrets","decision":"deny","project":"/p/shop","tool":"Read","subject":"app/etc/env.php"}
{"ts":"2026-12-02T10:00:00Z","guard":"secrets","decision":"deny","project":"/p/shop","tool":"Read","subject":"app/etc/env.php"}
{"ts":"2026-12-02T11:00:00Z","guard":"destructive","decision":"ask","project":"/p/other","tool":"Bash","subject":"bin/magento setup:upgrade"}
{"ts":"2026-12-03T10:00:00Z","guard":"git","decision":"allowed-by-env","project":"/p/shop","tool":"Bash","subject":"git push"}
{"ts":"2026-12-03T12:00:00Z","guard":"runtime","decision":"deny","project":"/tmp/x/scratchpad/t","tool":"Bash","subject":"php -l a.php"}
EOF
out=$("$plugin/bin/m2-guard-report" 2026-12)
grep -q "Guard decisions in 2026-12: 4" <<<"$out" && ok "report: month filter and test projects excluded" || bad "report count" "$out"
grep -q "| secrets | 2 | 0 | 0 |" <<<"$out" && grep -q "| git | 0 | 0 | 1 |" <<<"$out" && grep -q "| destructive | 0 | 1 | 0 |" <<<"$out" \
  && ok "report: deny / ask / allowed-by-env per guard" || bad "report table" "$out"
out=$("$plugin/bin/m2-guard-report" all); grep -q "Guard decisions: 5" <<<"$out" && ok "report: all periods" || bad "report all" "$out"
out=$("$plugin/bin/m2-guard-report" 2025-01); grep -q "No guard decisions in 2025-01" <<<"$out" && ok "report: empty period" || bad "report empty" "$out"

echo
echo "passed: $pass, failed: $failn   (work dir: $work)"
[ "$failn" -eq 0 ]
