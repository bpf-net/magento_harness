#!/usr/bin/env bash
# Table tests of hooks/guard.sh against a throwaway fake Magento project.
# Each run creates tests/.work/<timestamp>-guards/ and leaves it there (gitignored); delete it by hand.
# Usage: tests/guards.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/.." && pwd)
work="$here/.work/$(date +%Y%m%d-%H%M%S)-$$-guards"
proj="$work/magento"
mkdir -p "$proj/bin" "$proj/app/etc" "$proj/app/code/Acme/Demo"
printf '#!/usr/bin/env php\n<?php echo "fake\\n";\n' > "$proj/bin/magento"
printf '<?xml version="1.0"?>\n<config/>\n' > "$proj/app/etc/di.xml"
( cd "$proj" && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -qm init )

export CLAUDE_PLUGIN_ROOT="$plugin" CLAUDE_PROJECT_DIR="$proj" HARNESS_GUARD_LOG="$work/guard-log.jsonl"
unset HARNESS_ALLOW_GIT HARNESS_ALLOW_RUNTIME HARNESS_PROTECTED_BRANCHES

pass=0; failn=0
run() { # tool json-tool-input -> prints "decision guard" or "none"
  local out
  out=$(cd "$proj" && jq -nc --arg t "$1" --argjson i "$2" '{tool_name:$t, tool_input:$i}' | "$plugin/hooks/guard.sh")
  if [ -z "$out" ]; then echo none; return; fi
  jq -r '.hookSpecificOutput | "\(.permissionDecision) \(.permissionDecisionReason | capture("guard: (?<g>[a-z]+)").g)"' <<<"$out"
}
expect() { # expected tool input-json [label]
  local got; got=$(run "$2" "$3")
  if [ "$got" = "$1" ]; then pass=$((pass+1)); echo "ok   [$1] ${4:-$3}"
  else failn=$((failn+1)); echo "FAIL [$1] got [$got] ${4:-$3}"; fi
}
bash_() { jq -nc --arg c "$1" '{command:$c}'; }
file_() { jq -nc --arg f "$1" '{file_path:$f}'; }
write_() { jq -nc --arg f "$1" --arg c "$2" '{file_path:$f, content:$c}'; }
edit_() { jq -nc --arg f "$1" --arg n "$2" '{file_path:$f, old_string:"x", new_string:$n}'; }

echo "-- runtime"
expect "deny runtime" Bash "$(bash_ 'bin/magento cache:clean')"
expect "deny runtime" Bash "$(bash_ 'php bin/magento cache:clean')"
expect "deny runtime" Bash "$(bash_ 'cd app && php -l x.php')"
expect "deny runtime" Bash "$(bash_ 'FOO=1 composer require x/y')"
expect "deny runtime" Bash "$(bash_ 'vendor/bin/phpunit -c dev/tests/unit/phpunit.xml.dist')"
expect "none" Bash "$(bash_ 'm2 bin/magento cache:clean')"
expect "none" Bash "$(bash_ 'm2 php -l app/code/Acme/Demo/X.php 2>&1 | tail -n 5')"
expect "none" Bash "$(bash_ 'ddev exec bin/magento cache:status')"
expect "none" Bash "$(bash_ 'grep -rn php app/code')"
expect "deny runtime" Bash "$(bash_ '/usr/bin/php -v')" "absolute path"
expect "deny runtime" Bash "$(bash_ 'bash -c "php -v"')" "inside bash -c"
expect "deny runtime" Bash "$(bash_ "sh -ec 'composer install'")" "inside sh -ec"
expect "deny runtime" Bash "$(bash_ 'find app/code -name "*.php" | xargs -n 1 php -l')" "behind xargs"
expect "deny runtime" Bash "$(bash_ 'timeout 60 vendor/bin/phpunit')" "behind timeout"
expect "deny runtime" Bash "$(bash_ '/usr/bin/env FOO=1 php -v')" "behind env with VAR=value"
expect "none" Bash "$(bash_ "m2 sh -c 'cd dev/tests/integration && php ../../../vendor/bin/phpunit'")" "php inside m2 sh -c"
expect "none" Bash "$(bash_ 'm2 vendor/bin/phpstan analyse app/code')"
expect "none" Bash "$(bash_ 'command -v php')"
expect "none" Bash "$(bash_ $'m2-spec save <<\'EOF\'\nphp is mentioned in the spec\nEOF')" "here-document body is data"
expect "deny runtime" Bash "$(bash_ $'m2-spec save <<\'EOF\'\nbody\nEOF\nphp -v')" "command after a here-document"

echo "-- secrets"
expect "deny secrets" Read "$(file_ "$proj/app/etc/env.php")"
expect "deny secrets" Read "$(file_ "$proj/auth.json")"
expect "deny secrets" Read "$(file_ "$proj/.env")"
expect "deny secrets" Read "$(file_ "$proj/var/backups/1700000000_db.sql")"
expect "deny secrets" Grep "$(jq -nc --arg p "$proj/app/etc/env.php" '{pattern:"password", path:$p}')"
expect "deny secrets" Bash "$(bash_ 'cat app/etc/env.php')"
expect "deny secrets" Bash "$(bash_ 'zcat dump.sql.gz | head')"
expect "deny secrets" Bash "$(bash_ 'source .env')"
expect "none" Read "$(file_ "$proj/app/etc/config.php")"
expect "none" Read "$(file_ "$proj/.env.sample")"
expect "none" Bash "$(bash_ 'm2 bin/magento config:show web/secure/base_url')"
expect "none" Bash "$(bash_ 'ls .venv')"

echo "-- core"
expect "deny core" Edit "$(edit_ "$proj/vendor/magento/module-quote/Model/Quote.php" 'x')"
expect "deny core" Write "$(write_ "$proj/generated/code/X.php" 'x')"
expect "deny core" Write "$(write_ "$proj/pub/static/x.js" 'x')"
expect "deny core" Bash "$(bash_ 'sed -i s/a/b/ vendor/magento/framework/App/Http.php')"
expect "deny core" Bash "$(bash_ 'echo x > vendor/magento/x.php')"
expect "deny core" Bash "$(bash_ 'cp Fix.php vendor/magento/module-quote/Model/Quote.php')"
expect "none" Edit "$(edit_ "$proj/app/code/Acme/Demo/Model/Foo.php" 'return 1;')"
expect "none" Bash "$(bash_ 'grep -rn foo vendor/magento/module-quote')"
expect "none" Bash "$(bash_ 'm2 bin/magento setup:di:compile && ls generated/code')"
expect "deny core" Bash "$(bash_ 'rm -rf vendor/magento/module-quote')"
expect "deny core" Bash "$(bash_ 'rm -rf ./vendor')"
expect "deny core" Bash "$(bash_ "rm -f $proj/app/etc/config.php")"
expect "deny core" Bash "$(bash_ 'sudo rm -rf vendor')"
expect "none" Bash "$(bash_ 'rm -rf generated/code/* var/cache/*')" "clearing generated/ and var/ caches"
expect "none" Bash "$(bash_ 'rm app/code/Acme/Demo/Model/Old.php')"

echo "-- git (current branch: main)"
expect "deny git" Bash "$(bash_ 'git push')"
expect "deny git" Bash "$(bash_ 'git push origin main')"
expect "deny git" Bash "$(bash_ 'git push origin HEAD:release/1.2')"
expect "deny git" Bash "$(bash_ 'git push --force origin feature/x')"
expect "deny git" Bash "$(bash_ 'git push origin +feature/x')"
expect "deny git" Bash "$(bash_ 'git -C . push -f')"
expect "deny git" Bash "$(bash_ 'git reset --hard HEAD~1')"
expect "none" Bash "$(bash_ 'git push -u origin feature/ABC-123')"
expect "none" Bash "$(bash_ 'git status && git diff HEAD')"
expect "none" Bash "$(bash_ 'git reset --soft HEAD~1')"
expect "deny git" Bash "$(bash_ 'git clean -fdx')"
expect "deny git" Bash "$(bash_ 'git clean --force -d')"
expect "deny git" Bash "$(bash_ 'git checkout -- .')"
expect "deny git" Bash "$(bash_ 'git checkout .')"
expect "deny git" Bash "$(bash_ 'git checkout -f feature/x')"
expect "deny git" Bash "$(bash_ 'git switch --discard-changes feature/x')"
expect "deny git" Bash "$(bash_ 'git restore .')"
expect "deny git" Bash "$(bash_ 'git restore --source=HEAD --staged --worktree :/')"
expect "deny git" Bash "$(bash_ '/usr/bin/git reset --hard')" "absolute path to git"
expect "deny git" Bash "$(bash_ 'm2 git reset --hard')" "git through m2"
expect "none" Bash "$(bash_ 'git clean -n')" "git clean dry run"
expect "none" Bash "$(bash_ 'git checkout -b feature/ABC-2')"
expect "none" Bash "$(bash_ 'git checkout -- app/code/Acme/Demo/Model/Foo.php')" "revert one file"
expect "none" Bash "$(bash_ 'git restore --staged .')" "unstage everything"
expect "none" Bash "$(bash_ 'git switch feature/x')"
( cd "$proj" && git checkout -q -b feature/ABC-1 )
expect "none" Bash "$(bash_ 'git push')" "git push   (on feature/ABC-1)"
expect "deny git" Bash "$(bash_ 'git push origin HEAD:master')" "git push origin HEAD:master   (on feature/ABC-1)"
( cd "$proj" && git checkout -q main )

echo "-- destructive"
expect "ask destructive" Bash "$(bash_ 'm2 bin/magento module:uninstall Acme_Demo')"
expect "ask destructive" Bash "$(bash_ 'm2 bin/magento setup:rollback --code-file=x.tgz')"
expect "deny secrets" Bash "$(bash_ 'm2 bin/magento setup:rollback -d x.sql')" "setup:rollback with an SQL dump: secrets (deny) wins over ask"
expect "ask destructive" Bash "$(bash_ 'ddev exec bin/magento deploy:mode:set production')"
expect "ask destructive" Bash "$(bash_ 'm2 n98-magerun2 db:drop --force')"
expect "ask baseline" Bash "$(bash_ 'm2-verify --baseline')"
expect "ask baseline" Bash "$(bash_ 'git stash -u && m2-verify --baseline; git stash pop')"
expect "none" Bash "$(bash_ 'm2-verify --force')"
expect "none" Bash "$(bash_ 'm2 bin/magento deploy:mode:show')"
expect "none" Bash "$(bash_ 'm2 bin/magento deploy:mode:set developer')"

echo "-- debug"
expect "deny debug" Write "$(write_ "$proj/app/code/Acme/Demo/Model/Foo.php" $'<?php\nvar_dump($x);\n')"
expect "deny debug" Edit "$(edit_ "$proj/app/code/Acme/Demo/view/frontend/templates/x.phtml" 'print_r($block->getData())')"
expect "deny debug" Edit "$(edit_ "$proj/app/code/Acme/Demo/Model/Foo.php" 'dd($order); die("x");')"
expect "none" Edit "$(edit_ "$proj/app/code/Acme/Demo/Model/Foo.php" '$this->logger->debug(print_r($data, true));')"
expect "none" Edit "$(edit_ "$proj/app/code/Acme/Demo/Model/Foo.php" '$this->add($item);')"
expect "none" Write "$(write_ "$proj/app/code/Acme/Demo/README.md" 'never use var_dump() here')"

echo "-- harness"
expect "deny harness" Edit "$(edit_ "$proj/.claude/settings.local.json" '{}')"
expect "deny harness" Bash "$(bash_ 'echo {} > .claude/settings.local.json')"
# the gate's state and the plugin's code
mkdir -p "$proj/.git/magento-harness"
expect "deny harness" Write "$(write_ "$proj/.git/magento-harness/evidence.json" '{"hash":"x"}')"
expect "deny harness" Write "$(write_ ".git/magento-harness/reviews.json" '{}')" "relative path to reviews.json"
expect "deny harness" Edit "$(edit_ "$proj/app/code/../../.git/magento-harness/baseline.json" '{}')" "path with .. to baseline.json"
expect "deny harness" Bash "$(bash_ 'echo {} > .git/magento-harness/evidence.json')"
expect "deny harness" Bash "$(bash_ 'd=$(git rev-parse --git-dir)/magento-harness; cp /tmp/x "$d/evidence.json"')"
expect "deny harness" Bash "$(bash_ 'jq ".x=1" reviews.json > r && mv r reviews.json')"
expect "deny harness" Bash "$(bash_ 'rm .git/magento-harness/tries')"
expect "deny harness" Edit "$(edit_ "$plugin/hooks/guard.sh" 'exit 0')" "plugin hook"
expect "deny harness" Write "$(write_ "$HOME/.claude/plugins/cache/m/magento-harness/1.0/hooks/guard.sh" 'exit 0')" "installed plugin copy"
expect "deny harness" Bash "$(bash_ "sed -i 's/deny/allow/' $plugin/hooks/guard.sh")"
expect "deny harness" Bash "$(bash_ "echo 'exit 0' > $plugin/hooks/guard.sh")"
expect "deny harness" Bash "$(bash_ 'cp /tmp/g.sh ~/.claude/plugins/cache/m/magento-harness/1.0/hooks/guard.sh')"
expect "none" Bash "$(bash_ "$plugin/bin/m2-verify 2>&1 | tail -n 5")" "running a plugin script by full path"
expect "none" Bash "$(bash_ "cat $plugin/README.md >/dev/null")" "reading a plugin file"
expect "none" Read "$(file_ "$plugin/hooks/guard.sh")" "Read of a plugin file"
expect "none" Write "$(write_ "$proj/app/code/Acme/Demo/registration.php" '<?php')" "project file (the test project sits under the plugin checkout)"
expect "none" Bash "$(bash_ 'cat .claude/settings.json')"

echo "-- bricklayer (MCP)"
mcp=mcp__plugin_magento-harness_magento__
expect "none" "${mcp}check-class" '{"class_name":"Magento\\Quote\\Model\\QuoteManagement"}'
expect "none" "${mcp}eav-attributes" '{"entity_type":"catalog_product"}'
expect "none" "${mcp}database-query" '{"query":"SELECT 1"}'
expect "deny pii" "${mcp}database-query" '{"query":"SELECT email FROM customer_entity LIMIT 5"}'
expect "deny pii" "${mcp}database-query" '{"sql":"select * from `m2_sales_order_grid`"}' "other parameter name, table prefix"
expect "deny pii" "${mcp}database-query" '{"query":"SELECT password FROM admin_user"}'
expect "deny pii" "${mcp}database-query" '{"query":"SELECT token FROM oauth_token"}'
expect "deny pii" "${mcp}batch-execute" '{"operations_json":"[{\"tool\":\"database-query\",\"arguments\":{\"query\":\"SELECT * FROM quote_address\"}}]"}' "batch-execute hiding database-query"
expect "none" "${mcp}database-query" '{"query":"SELECT * FROM customer_eav_attribute"}' "attribute metadata"
expect "none" "${mcp}database-query" '{"query":"SELECT * FROM sales_order_status"}' "status metadata"
expect "none" "${mcp}database-query" '{"query":"SELECT * FROM catalog_product_entity LIMIT 5"}'
expect "deny mcpwrite" "${mcp}product-update" '{"sku":"x"}'
expect "deny mcpwrite" "${mcp}generate-module" '{"name":"Acme_X"}'
expect "deny mcpwrite" "${mcp}order-create" '{}'
expect "deny mcpwrite" "${mcp}customer-address-delete" '{"id":1}' "write tool (pii would also deny; mcpwrite comes first)"
expect "deny mcpwrite" "${mcp}invoice-create" '{"order_id":1}'
expect "none" "${mcp}product-get" '{"sku":"x"}' "read tool sharing a prefix with write tools"
# m2-mcp switches off the same write tools in Bricklayer itself (one list in lib.sh)
mkdir -p "$proj/vendor/bin"
printf '#!/bin/sh\nenv | grep "^BRICKLAYER_TOOLS_" | sort\n' > "$proj/vendor/bin/bricklayer"; chmod +x "$proj/vendor/bin/bricklayer"
mcpenv=$(cd "$proj" && unset M2_EXEC && "$plugin/bin/m2-mcp" </dev/null 2>&1)
. "$plugin/hooks/lib.sh"
missing=""
for t in $HARNESS_BRICKLAYER_WRITE_TOOLS; do
  v="BRICKLAYER_TOOLS_$(tr 'a-z-' 'A-Z_' <<<"$t")_ENABLED=false"
  grep -qx "$v" <<<"$mcpenv" || missing+=" $t"
done
if [ -z "$missing" ] && grep -qx "BRICKLAYER_TOOLS_ORDER_CREATE_ENABLED=false" <<<"$mcpenv" && grep -qx "BRICKLAYER_TOOLS_CODE_RUNNER_ALLOW_WRITE=false" <<<"$mcpenv"; then
  pass=$((pass+1)); echo "ok   m2-mcp switches off every write tool of the shared list (order-create included)"
else
  failn=$((failn+1)); echo "FAIL m2-mcp env, missing:$missing"; printf '%s\n' "$mcpenv" | head -5
fi
rm -rf "$proj/vendor"
expect "deny pii" "${mcp}customer-get" '{"id":1}'
expect "deny pii" "${mcp}order-list" '{}'
expect "deny pii" "${mcp}invoice-list" '{}'
expect "ask coderunner" "${mcp}code-runner" '{"code":"return 1;"}'
expect "deny mcpwrite" "${mcp}code-runner" '{"code":"x","allow_write":true}'
expect "deny pii" "${mcp}batch-execute" '{"operations_json":"[{\"tool\":\"check-class\",\"arguments\":{}},{\"tool\":\"customer-list\",\"arguments\":{}}]"}' "batch-execute hiding customer-list"
expect "deny mcpwrite" "${mcp}batch-execute" '{"operations_json":"[{\"tool\":\"product-delete\",\"arguments\":{\"sku\":\"x\"}}]"}' "batch-execute hiding product-delete"
expect "none" "${mcp}batch-execute" '{"operations_json":"[{\"tool\":\"check-class\",\"arguments\":{}},{\"tool\":\"plugin-list\",\"arguments\":{}}]"}' "batch-execute with read tools"
expect "none" "mcp__other_server__customer-get" '{}' "same tool name on another MCP server"
got=$(HARNESS_ALLOW_PII=1 run "${mcp}customer-get" '{"id":1}')
[ "$got" = none ] && { pass=$((pass+1)); echo "ok   HARNESS_ALLOW_PII=1 enables customer/order tools"; } || { failn=$((failn+1)); echo "FAIL HARNESS_ALLOW_PII=1 -> $got"; }

echo "-- overrides and scope"
got=$(HARNESS_ALLOW_GIT=1 run Bash "$(bash_ 'git push origin main')")
[ "$got" = none ] && { pass=$((pass+1)); echo "ok   HARNESS_ALLOW_GIT=1 lets the push through"; } || { failn=$((failn+1)); echo "FAIL HARNESS_ALLOW_GIT=1 -> $got"; }
got=$(HARNESS_PROTECTED_BRANCHES="prod" run Bash "$(bash_ 'git push origin main')")
[ "$got" = none ] && { pass=$((pass+1)); echo "ok   HARNESS_PROTECTED_BRANCHES overrides the list"; } || { failn=$((failn+1)); echo "FAIL HARNESS_PROTECTED_BRANCHES -> $got"; }
got=$(cd "$work" && export CLAUDE_PROJECT_DIR="$work" && jq -nc '{tool_name:"Bash", tool_input:{command:"bin/magento x"}}' | "$plugin/hooks/guard.sh")
[ -z "$got" ] && { pass=$((pass+1)); echo "ok   silent outside a Magento project"; } || { failn=$((failn+1)); echo "FAIL outside project -> $got"; }
nojq=$(mktemp -d "$work/nojq.XXXX")
for b in bash cat dirname git mkdir tr sed grep; do ln -s "$(command -v $b)" "$nojq/$b"; done
got=$(cd "$proj" && printf '{"tool_name":"Read","tool_input":{"file_path":"x"}}' | PATH="$nojq" "$plugin/hooks/guard.sh" 2>&1; echo "rc=$?")
grep -q "rc=2" <<<"$got" && grep -q "jq is not installed" <<<"$got" && { pass=$((pass+1)); echo "ok   without jq the guard blocks (fail closed)"; } || { failn=$((failn+1)); echo "FAIL without jq -> $got"; }
n=$(grep -c '"decision":"allowed-by-env"' "$HARNESS_GUARD_LOG")
[ "$n" = 2 ] && { pass=$((pass+1)); echo "ok   overrides are logged (GIT, PII)"; } || { failn=$((failn+1)); echo "FAIL allowed-by-env log lines: $n"; }

echo
echo "passed: $pass, failed: $failn   (work dir: $work)"
[ "$failn" -eq 0 ]
