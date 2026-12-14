# Shared acceptance helpers. Environment: M2 (bin/m2), HARNESS (plugin dir), TASK_DIR, BASE.
# The caller (run.sh / validate-task.sh) commits whatever this leaves in the tree on its throwaway branch.

# Copies the task's hidden Test/ over the module's Test/ (the real fix's tests win), then runs every test
# file in hidden/tests.txt: Test/Unit/* with the unit config, Test/Integration/* with the integration
# config, reinstalling the integration database so it matches this branch's modules and schema.
run_hidden_tests() {
  local dir rc=0 unit=() integ=() t
  dir=$(jq -r '.module_dir' "$TASK_DIR/meta.json")
  cp -r "$TASK_DIR/hidden/Test/." "$dir/Test/"
  php "$HARNESS/eval/lib/phpunit9-shim.php" "$dir/Test" >/dev/null   # PHPUnit 10 -> 9 (Magento 2.4.7)
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$t" in
      Test/Unit/*) unit+=("$dir/$t") ;;
      Test/*) integ+=("$t") ;;   # Test/Integration/*, and modules that keep integration tests elsewhere
      *) echo "accept: unknown test kind $t" >&2; rc=1 ;;
    esac
  done < "$TASK_DIR/hidden/tests.txt"
  if [ "${#unit[@]}" -gt 0 ]; then
    for t in "${unit[@]}"; do
      echo "== unit $t"
      "$M2" php -d memory_limit=-1 vendor/bin/phpunit -c dev/tests/unit/phpunit.xml.dist "$t" || rc=1
    done
  fi
  if [ "${#integ[@]}" -gt 0 ]; then
    # Integration sandbox: reinstalled each time (phpunit.reinstall.xml = TESTS_CLEANUP enabled), ~1.5 min.
    local first=1
    for t in "${integ[@]}"; do
      echo "== integration $t"
      local cfg=phpunit.xml; [ "$first" = 1 ] && cfg=phpunit.reinstall.xml; first=0
      "$M2" sh -c 'cd dev/tests/integration && php -d memory_limit=-1 ../../../vendor/bin/phpunit -c "$1" "../../../$2"' sh "$cfg" "$dir/$t" || rc=1
    done
  fi
  return $rc
}
