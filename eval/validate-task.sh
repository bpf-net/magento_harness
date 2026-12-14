#!/usr/bin/env bash
# Validates a task built by build-commit-task.sh: the hidden tests must FAIL on the base state and
# PASS with the real fix (solution.patch). A task that fails this check measures nothing.
#   eval/validate-task.sh <id>
# Works on throwaway branches validate/<id>/<time>-{base,fix} in the eval project (left for inspection),
# restores the task's DDEV snapshot before each half. Writes eval/tasks/<id>/validation.json.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/.." && pwd)
id=${1:?usage: eval/validate-task.sh <id>}
tdir="$here/tasks/$id"
project=$(jq -r .project "$tdir/meta.json"); project=${project/#\~/$HOME}
base=$(jq -r .base "$tdir/meta.json"); snap=$(jq -r '.ddev_snapshot // empty' "$tdir/meta.json")
cd "$project" || exit 2
[ -z "$(git status --porcelain)" ] || { echo "eval project is not clean" >&2; exit 2; }
orig=$(git rev-parse --abbrev-ref HEAD)
ts=$(date +%Y%m%d-%H%M%S)
logdir="${EVAL_RESULTS_DIR:-$here/results}/validate-$ts-$id"; mkdir -p "$logdir"
commit_all() { [ -z "$(git status --porcelain)" ] || { git add -A && git -c user.name=eval -c user.email=eval@localhost commit -qm "$1" --no-verify; }; }
accept() { M2="$plugin/bin/m2" BASE="$base" HARNESS="$plugin" TASK_DIR="$tdir" bash "$tdir/accept.sh" >"$logdir/$1.log" 2>&1; }

echo "== $id: base must fail"
git switch -q -c "validate/$id/$ts-base" "$base"
[ -n "$snap" ] && ddev snapshot restore "$snap" >/dev/null 2>&1
accept base; brc=$?
commit_all "validate: acceptance artefacts"

echo "== $id: real fix must pass"
git switch -q -c "validate/$id/$ts-fix" "$base"
[ -n "$snap" ] && ddev snapshot restore "$snap" >/dev/null 2>&1
if git apply --index --exclude='*/Test/*' "$tdir/solution.patch" 2>"$logdir/apply.log"; then
  git -c user.name=eval -c user.email=eval@localhost commit -qm "validate: real fix" --no-verify
  "$plugin/bin/m2" bin/magento setup:upgrade --keep-generated >"$logdir/upgrade.log" 2>&1
  "$plugin/bin/m2" bin/magento cache:flush >/dev/null 2>&1
  commit_all "validate: setup:upgrade artefacts"
  accept fix; frc=$?
else
  frc=99; echo "solution.patch does not apply (see $logdir/apply.log)"
fi
commit_all "validate: acceptance artefacts"
git switch -q "$orig"
[ -n "$snap" ] && ddev snapshot restore "$snap" >/dev/null 2>&1

ok=false; [ "$brc" != 0 ] && [ "$frc" = 0 ] && ok=true
jq -n --arg ts "$ts" --argjson brc "$brc" --argjson frc "$frc" --argjson ok "$ok" --arg logs "$logdir" \
  '{ts:$ts, base_fails:($brc != 0), fix_passes:($frc == 0), valid:$ok, logs:$logs}' | tee "$tdir/validation.json"
[ "$ok" = true ]
