#!/usr/bin/env bash
# Runs one evaluation task headless with the harness plugin and records the result.
#
#   eval/run.sh <task-id> [--variant NAME] [--runs N] [--model MODEL] [--budget USD] [--dry-run]
#
# Task: eval/tasks/<task-id>/ with
#   task.md     the ticket text, given to Claude as is (plus eval/prompt-suffix.md)
#   meta.json   {"project": "~/Projects/...", "base": "<commit>", "ddev_snapshot": "<name>" (optional),
#                "timeout_s": 1800 (optional), "tags": [...] (optional)}
#   accept.sh   acceptance check, run from the project root after the run; exit 0 = accepted.
#               Gets M2 (path of bin/m2), BASE (base commit), HARNESS (plugin dir), TASK_DIR in the environment.
# Variant: eval/variants/<name>.json {"description", "claude_args": [...], "env": {...}}
#
# The project must be a dedicated evaluation copy: its own git repo, clean working tree, and the
# opt-in marker .git/magento-harness/eval-allowed (create it by hand). Each run:
#   1. creates branch eval/<task>/<variant>/<timestamp> at the base commit and switches to it,
#   2. restores the DDEV database snapshot, if the task names one,
#   3. runs `claude -p` with the plugin, in the project, with the task prompt,
#   4. commits anything left uncommitted on the eval branch (so the tree is clean again),
#   5. measures: accept.sh, commits made, wiring of the changed files, reviewer verdicts,
#      turns, tokens, cost, time (from claude's JSON result),
#   6. switches back to the original branch. Eval branches are left for inspection.
# Results: eval/results/<timestamp>-<task>-<variant>/ {result.json, claude.json, diff.patch, accept.log}
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/.." && pwd)

task=""; variant="harness"; runs=1; model="${EVAL_MODEL:-}"; budget="${EVAL_BUDGET_USD:-5}"; dry=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --variant) variant=$2; shift 2 ;;
    --runs) runs=$2; shift 2 ;;
    --model) model=$2; shift 2 ;;
    --budget) budget=$2; shift 2 ;;
    --dry-run) dry=1; shift ;;
    -h|--help) sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) task=$1; shift ;;
  esac
done
[ -n "$task" ] || { echo "usage: eval/run.sh <task-id> [--variant NAME] [--runs N] [--model M] [--budget USD]" >&2; exit 2; }

tdir="${EVAL_TASKS_DIR:-$here/tasks}/$task"
vfile="$here/variants/$variant.json"
for f in "$tdir/task.md" "$tdir/meta.json" "$tdir/accept.sh" "$vfile"; do
  [ -f "$f" ] || { echo "eval: missing $f" >&2; exit 2; }
done

project=$(jq -r '.project' "$tdir/meta.json"); project=${project/#\~/$HOME}
base=$(jq -r '.base' "$tdir/meta.json")
snapshot=$(jq -r '.ddev_snapshot // empty' "$tdir/meta.json")
timeout_s=$(jq -r '.timeout_s // 1800' "$tdir/meta.json")

cd "$project" 2>/dev/null || { echo "eval: project $project not found" >&2; exit 2; }
[ "$(git rev-parse --show-toplevel 2>/dev/null)" = "$(pwd -P)" ] || { echo "eval: $project is not the top of its own git repository" >&2; exit 2; }
[ -f .git/magento-harness/eval-allowed ] || { echo "eval: $project is not marked for evaluation (touch .git/magento-harness/eval-allowed)" >&2; exit 2; }
[ -z "$(git status --porcelain)" ] || { echo "eval: $project has uncommitted or untracked files; evaluation needs a clean tree" >&2; exit 2; }
git rev-parse --verify -q "$base^{commit}" >/dev/null || { echo "eval: base commit $base not found in $project" >&2; exit 2; }

mapfile -t vargs < <(jq -r '.claude_args // [] | .[]' "$vfile")
mapfile -t venv < <(jq -r '.env // {} | to_entries[] | "\(.key)=\(.value)"' "$vfile")
prompt="$(cat "$tdir/task.md")

$(cat "$here/prompt-suffix.md")"

# Tools for an unattended run on a disposable copy. Guards (hooks/guard.sh) still apply; pushes never.
allowed=(Read Edit Write Grep Glob Agent "Bash(m2 *)" "Bash(m2-verify*)" "Bash(m2-wiring*)" "Bash(git *)"
         "Bash(ls *)" "Bash(cat *)" "Bash(grep *)" "Bash(find *)" "Bash(head *)" "Bash(tail *)" "Bash(wc *)"
         "Bash(cd *)" "Bash(env *)" "Bash(command -v *)" "Bash(sort *)" "Bash(uniq *)" "Bash(sed -n *)" "Bash(diff *)"
         "mcp__plugin_magento-harness_magento__*")
disallowed=("Bash(git push*)" "Bash(git remote*)")

orig=$(git rev-parse --abbrev-ref HEAD)
for n in $(seq 1 "$runs"); do
  ts=$(date +%Y%m%d-%H%M%S)
  branch="eval/$task/$variant/$ts"
  out="${EVAL_RESULTS_DIR:-$here/results}/$ts-$task-$variant"
  echo "== $task [$variant] run $n/$runs -> $branch"
  if [ "$dry" = 1 ]; then
    echo "claude -p --plugin-dir $plugin --output-format json --permission-mode acceptEdits ${model:+--model $model} --max-budget-usd $budget ${vargs[*]}"
    echo "env: ${venv[*]:-(none)}"; echo "prompt:"; printf '%s\n' "$prompt" | sed 's/^/  | /'
    continue
  fi
  mkdir -p "$out"
  # Directories that tools outside the harness create in every session (serena MCP, IDEs) must not
  # count as the agent's work.
  for x in .serena/ .idea/ .vscode/; do
    grep -qxF "$x" .git/info/exclude 2>/dev/null || echo "$x" >> .git/info/exclude
  done
  git switch -q -c "$branch" "$base" || { echo "eval: cannot create $branch" >&2; exit 1; }

  if [ -n "$snapshot" ]; then
    ddev snapshot restore "$snapshot" >"$out/snapshot.log" 2>&1 || { echo "eval: ddev snapshot restore $snapshot failed (see $out/snapshot.log)" >&2; git switch -q "$orig"; exit 1; }
  fi

  # The integration test sandbox (DB + dev/tests/integration/tmp) must match this branch's modules, or the
  # agent's own integration test runs fail for reasons that have nothing to do with the task.
  mdir=$(jq -r '.module_dir // empty' "$tdir/meta.json")
  if [ -n "$mdir" ] && [ -d "$mdir/Test/Integration" ] && [ -f dev/tests/integration/phpunit.reinstall.xml ]; then
    "$plugin/bin/m2" sh -c 'cd dev/tests/integration && php -d memory_limit=-1 ../../../vendor/bin/phpunit -c phpunit.reinstall.xml --filter "^NoSuchTest$" "../../../$1"' sh "$mdir/Test/Integration" >"$out/integration-reinstall.log" 2>&1 \
      || echo "eval: integration sandbox reinstall failed (see $out/integration-reinstall.log)" >&2
  fi

  # Each run starts without the harness state of the previous one (evidence, reviewer verdicts, tries):
  # otherwise verdicts from an earlier run show up in this run's result.
  mkdir -p .git/magento-harness
  echo '{}' > .git/magento-harness/reviews.json
  : > .git/magento-harness/evidence.json
  : > .git/magento-harness/tries

  start=$(date +%s)
  # The prompt goes on stdin: --allowedTools / --disallowedTools take several values and would
  # swallow a trailing prompt argument.
  printf '%s\n' "$prompt" | env "${venv[@]}" timeout "$timeout_s" claude -p --plugin-dir "$plugin" --output-format json \
      --permission-mode acceptEdits ${model:+--model "$model"} --max-budget-usd "$budget" \
      --allowedTools "${allowed[@]}" --disallowedTools "${disallowed[@]}" "${vargs[@]}" \
      >"$out/claude.json" 2>"$out/claude.stderr"
  crc=$?
  wall=$(( $(date +%s) - start ))

  # Leave a clean tree: whatever the run did not commit is committed on the eval branch.
  leftover=0; leftover_files=""
  if [ -n "$(git status --porcelain)" ]; then
    leftover=1
    leftover_files=$(git status --porcelain | cut -c4- | head -n 50)
    git add -A && git -c user.name=eval -c user.email=eval@localhost commit -qm "eval: uncommitted at the end of the run" --no-verify
  fi
  commits=$(git rev-list --count "$base..HEAD")
  [ "$leftover" = 1 ] && commits=$((commits - 1))
  git diff "$base..HEAD" > "$out/diff.patch"
  mapfile -t changed < <(git diff --name-only "$base..HEAD")

  M2="$plugin/bin/m2" BASE="$base" HARNESS="$plugin" TASK_DIR="$tdir" bash "$tdir/accept.sh" >"$out/accept.log" 2>&1
  arc=$?
  # The acceptance check may leave files (hidden tests copied in): keep them on the eval branch, clean tree.
  if [ -n "$(git status --porcelain)" ]; then
    git add -A && git -c user.name=eval -c user.email=eval@localhost commit -qm "eval: acceptance check artefacts" --no-verify
  fi
  if [ "${#changed[@]}" -gt 0 ]; then
    "$plugin/bin/m2-wiring" --json "${changed[@]}" >"$out/wiring.jsonl" 2>"$out/wiring.err"; wrc=$?
  else
    : >"$out/wiring.jsonl"; wrc=0
  fi
  reviews=$(cat .git/magento-harness/reviews.json 2>/dev/null || echo '{}')

  jq -n --arg task "$task" --arg variant "$variant" --arg ts "$ts" --arg branch "$branch" --arg base "$base" \
        --arg model "${model:-default}" --argjson crc "$crc" --argjson wall "$wall" --argjson arc "$arc" \
        --argjson wrc "$wrc" --argjson commits "$commits" --argjson leftover "$leftover" \
        --argjson files "${#changed[@]}" --argjson reviews "$reviews" --arg leftover_files "$leftover_files" \
        --slurpfile c <(jq -c . "$out/claude.json" 2>/dev/null || echo '{}') \
    '($c[0] // {}) as $c | {
       task:$task, variant:$variant, ts:$ts, branch:$branch, base:$base, model:$model,
       accepted: ($arc == 0), committed: ($commits > 0), commits:$commits,
       left_uncommitted: ($leftover_files | split("\n") | map(select(. != ""))), files_changed:$files,
       wiring: (if $files == 0 then "n/a" elif $wrc == 0 then "ok" elif $wrc == 1 then "fail" else "error" end),
       reviews: ($reviews | map_values({verdict, blockers})),
       claude_exit:$crc, wall_s:$wall,
       turns: ($c.num_turns // null), duration_ms: ($c.duration_ms // null),
       cost_usd: ($c.total_cost_usd // null),
       tokens: {input: (($c.usage.input_tokens // 0) + ($c.usage.cache_creation_input_tokens // 0) + ($c.usage.cache_read_input_tokens // 0)),
                cache_read: ($c.usage.cache_read_input_tokens // 0), output: ($c.usage.output_tokens // 0)},
       subagents: ($c.subagent_stats.spawned // null),
       permission_denials: (($c.permission_denials // []) | length),
       stop: ($c.terminal_reason // $c.subtype // null),
       rating: null, rating_note: null
     }' > "$out/result.json"

  git switch -q "$orig"
  jq -r '"   accepted=\(.accepted) committed=\(.committed) wiring=\(.wiring) turns=\(.turns) cost=$\(.cost_usd) time=\(.wall_s)s  -> '"$out"'"' "$out/result.json"
done
