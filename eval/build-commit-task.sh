#!/usr/bin/env bash
# Builds an eval task from a commit of a module's history (the commit = the merged fix of a ticket).
# The source repository is only read (git archive / git show / git diff), never changed.
#
#   eval/build-commit-task.sh --id ID --source REPO --solution COMMIT --dest app/code/Vendor/Module \
#                             --module Vendor_Module [--tests 'Test/Integration/FooTest.php Test/Unit/BarTest.php']
#
# In the eval project (EVAL_PROJECT, required):
#   1. branch eval-base/<ID> from main, the module at the solution's PARENT in --dest (without tasks/),
#      committed; module enabled, setup:upgrade, cache flushed; DDEV snapshot <ID>.
# In eval/tasks/<ID>/ (task.md is written by hand):
#   meta.json        project, base commit, snapshot, source
#   solution.patch   the real fix (module paths), for validate-task.sh and for rating - never shown to Claude
#   hidden/Test/     the module's Test/ directory at the solution commit
#   hidden/tests.txt the test files that judge the task (default: tests the solution commit changed)
#   accept.sh        runs the hidden tests (eval/lib/accept-lib.sh)
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
project=${EVAL_PROJECT:?set EVAL_PROJECT to the eval copy of the project (see eval/README.md)}
id=""; src=""; sol=""; dest=""; module=""; tests=""; custom=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --id) id=$2; shift 2 ;; --source) src=$2; shift 2 ;; --solution) sol=$2; shift 2 ;;
    --dest) dest=$2; shift 2 ;; --module) module=$2; shift 2 ;; --tests) tests=$2; shift 2 ;;
    --custom-accept) custom=1; shift ;;   # no tests in the fix: write accept.sh by hand
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
[ -n "$id" ] && [ -n "$src" ] && [ -n "$sol" ] && [ -n "$dest" ] && [ -n "$module" ] || { sed -n '2,20p' "$0"; exit 2; }

tdir="$here/tasks/$id"
mkdir -p "$tdir"
parent=$(git -C "$src" rev-parse "$sol^")
solfull=$(git -C "$src" rev-parse "$sol")

# --- task files (from the source repository, read only)
git -C "$src" diff --src-prefix="a/$dest/" --dst-prefix="b/$dest/" "$parent" "$solfull" -- . ':(exclude)tasks' > "$tdir/solution.patch"
mkdir -p "$tdir/hidden"
[ -d "$tdir/hidden/Test" ] && { echo "$tdir/hidden/Test exists - remove it by hand to rebuild" >&2; exit 1; }
git -C "$src" archive "$solfull" -- Test | tar -x -C "$tdir/hidden"
if [ -z "$tests" ] && [ "$custom" = 0 ]; then
  tests=$(git -C "$src" diff --name-only "$parent" "$solfull" -- Test | grep -E 'Test\.php$' || true)
fi
printf '%s\n' $tests | sed '/^$/d' > "$tdir/hidden/tests.txt"
if [ "$custom" = 1 ]; then
  [ -f "$tdir/accept.sh" ] || printf '# Write the acceptance check for %s here (exit 0 = solved).\nexit 1\n' "$id" > "$tdir/accept.sh"
else
  [ -s "$tdir/hidden/tests.txt" ] || { echo "no test files judge this task; pass --tests or --custom-accept" >&2; exit 1; }
  cp "$here/lib/accept.sh.tpl" "$tdir/accept.sh"
fi

# --- base state in the eval project
cd "$project"
[ -z "$(git status --porcelain)" ] || { echo "eval project is not clean" >&2; exit 1; }
orig=$(git rev-parse --abbrev-ref HEAD)
git switch -q -c "eval-base/$id" main
mkdir -p "$dest"
git -C "$src" archive "$parent" -- . ':(exclude)tasks' | tar -x -C "$dest"
# Tests written for PHPUnit 10 / Magento 2.4.8+ adapted to this install, so the agent sees a working suite.
[ -d "$dest/Test" ] && php "$here/lib/phpunit9-shim.php" "$dest/Test" >/dev/null
git add -A
git -c user.name=eval -c user.email=eval@localhost commit -qm "Task $id base: $module at $(git -C "$src" rev-parse --short "$parent")"
base=$(git rev-parse HEAD)
m2="$here/../bin/m2"
"$m2" bin/magento module:enable "$module" >/dev/null
"$m2" bin/magento setup:upgrade --keep-generated >/dev/null
"$m2" bin/magento cache:flush >/dev/null
[ -z "$(git status --porcelain)" ] || git -c user.name=eval -c user.email=eval@localhost commit -qam "Task $id base: module enabled" && base=$(git rev-parse HEAD)
ddev snapshot --name "$id" >/dev/null
git switch -q "$orig"

jq -n --arg p "${project/#$HOME/~}" --arg b "$base" --arg s "$id" --arg src "${src/#$HOME/~}" --arg sol "$solfull" \
      --arg dest "$dest" --arg module "$module" \
  '{project:$p, base:$b, ddev_snapshot:$s, timeout_s:2400, module:$module, module_dir:$dest,
    source:{repo:$src, solution_commit:$sol}}' > "$tdir/meta.json"
echo "task $id: base $base, snapshot $id, $(wc -l < "$tdir/hidden/tests.txt") hidden test file(s)$([ "$custom" = 1 ] && echo ', custom accept.sh'). Write $tdir/task.md, then eval/validate-task.sh $id"
