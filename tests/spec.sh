#!/usr/bin/env bash
# m2-spec (per-branch ticket spec in .git) and its loading by session-start. Fake Magento project.
# Each run leaves tests/.work/<timestamp>-spec/ (gitignored); delete it by hand.
# Usage: tests/spec.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/.." && pwd)
work="$here/.work/$(date +%Y%m%d-%H%M%S)-$$-spec"
proj="$work/magento"
mkdir -p "$proj/bin" "$proj/app/etc"
printf '#!/usr/bin/env php\n<?php echo "fake\\n";\n' > "$proj/bin/magento"; chmod +x "$proj/bin/magento"
printf '<?xml version="1.0"?>\n<config/>\n' > "$proj/app/etc/di.xml"
( cd "$proj" && git init -q -b feature/SHOP-42 && git add -A && git -c user.name=t -c user.email=t@t commit -qm init )

export CLAUDE_PLUGIN_ROOT="$plugin" CLAUDE_PROJECT_DIR="$proj"
unset M2_EXEC MAGENTO_HARNESS_DISABLE
cd "$proj" || exit 1

pass=0; failn=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { failn=$((failn+1)); echo "FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/     | /' | head -10; }
spec() { "$plugin/bin/m2-spec" "$@" 2>&1; }
start() { "$plugin/hooks/session-start.sh" </dev/null 2>&1; }

p=$(spec path)
[ "$p" = "$proj/.git/magento-harness/specs/feature__SHOP-42.md" ] && ok "path: per branch, inside .git, slash escaped" || bad "path" "$p"
out=$(spec show); rc=$?
[ "$rc" = 1 ] && ok "show without a spec: exit 1" || bad "show without spec: exit $rc" "$out"
start | grep -q "Spec of this branch" && bad "session-start shows a spec that does not exist" || ok "session-start: no spec, no section"

out=$(printf '' | spec save); rc=$?
[ "$rc" = 1 ] && [ ! -e "$p" ] && ok "save refuses empty input" || bad "empty save: exit $rc" "$out"

out=$(spec save <<'EOF'
# SHOP-42: hide compare link
## Acceptance criteria
- [ ] `it hides the compare link when catalog/acme/compare_link is 0`
EOF
); rc=$?
[ "$rc" = 0 ] && grep -q "saved:" <<<"$out" && ok "save from a heredoc" || bad "save: exit $rc" "$out"
spec show | grep -q "compare_link is 0" && ok "show prints it" || bad "show" "$(spec show)"
[ -z "$(git status --porcelain --ignored)" ] && ok "working tree untouched (spec lives in .git)" || bad "working tree changed" "$(git status --porcelain --ignored)"

out=$(start)
grep -q "Spec of this branch" <<<"$out" && grep -q "compare_link is 0" <<<"$out" \
  && ok "session-start loads the spec of the branch" || bad "session-start" "$out"

git switch -q -c feature/OTHER
out=$(start); grep -q "compare_link is 0" <<<"$out" && bad "spec leaked to another branch" "$out" || ok "another branch: no spec"
spec list | grep -q "feature__SHOP-42.md" && ok "list shows specs of all branches" || bad "list" "$(spec list)"

spec template | grep -q "^## Acceptance criteria" && ok "template prints the spec template" || bad "template" "$(spec template)"

out=$(cd "$work" && CLAUDE_PROJECT_DIR="$work" "$plugin/bin/m2-spec" path 2>&1); rc=$?
[ "$rc" = 2 ] && ok "outside Magento: exit 2" || bad "outside: exit $rc" "$out"

echo
echo "passed: $pass, failed: $failn   (work dir: $work)"
[ "$failn" -eq 0 ]
