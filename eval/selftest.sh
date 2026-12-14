#!/usr/bin/env bash
# End-to-end self-test of the eval pipeline (not of Magento knowledge): builds a fake Magento
# project and a tiny task outside the plugin directory, runs eval/run.sh on it with a cheap model,
# then eval/report.sh. Costs a few cents.
#   eval/selftest.sh [--model haiku]
# Leaves its work directory (printed at the end) for inspection; delete it by hand.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
model=haiku
[ "${1:-}" = "--model" ] && model=${2:-haiku}
work="${TMPDIR:-/tmp}/magento-harness-eval-selftest-$(date +%Y%m%d-%H%M%S)"
proj="$work/project"; tasks="$work/tasks"; results="$work/results"
mkdir -p "$proj/bin" "$proj/app/etc" "$proj/app/code/Acme/Demo/Model" "$tasks/selftest" "$results"

printf '#!/usr/bin/env php\n<?php echo "fake magento\\n";\n' > "$proj/bin/magento"; chmod +x "$proj/bin/magento"
printf '<?xml version="1.0"?>\n<config/>\n' > "$proj/app/etc/di.xml"
printf '<?php\n\nnamespace Acme\\Demo\\Model;\n\nclass Greeter\n{\n}\n' > "$proj/app/code/Acme/Demo/Model/Greeter.php"
( cd "$proj" && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -qm base \
  && mkdir -p .git/magento-harness && touch .git/magento-harness/eval-allowed )
base=$(git -C "$proj" rev-parse HEAD)

cat > "$tasks/selftest/task.md" <<'EOF'
In app/code/Acme/Demo/Model/Greeter.php add a public method `greet(string $name): string`
that returns "Hello, <name>!" (for example greet("Ala") returns "Hello, Ala!").
EOF
jq -n --arg p "$proj" --arg b "$base" '{project:$p, base:$b, timeout_s:600, tags:["selftest"]}' > "$tasks/selftest/meta.json"
cat > "$tasks/selftest/accept.sh" <<'EOF'
# Accepted when greet("Ala") returns "Hello, Ala!".
php -r 'require "app/code/Acme/Demo/Model/Greeter.php"; $g = new Acme\Demo\Model\Greeter(); exit($g->greet("Ala") === "Hello, Ala!" ? 0 : 1);'
EOF

for v in harness flows; do
  EVAL_TASKS_DIR="$tasks" EVAL_RESULTS_DIR="$results" "$here/run.sh" selftest --variant "$v" --model "$model" --budget 1
done
echo
"$here/report.sh" "$results"
echo
jq . "$results"/*/result.json
echo "work dir (delete by hand): $work"
