#!/usr/bin/env bash
# Flow-knowledge probe: "where do I hook in" questions with answers verified in vendor/magento 2.4.7-p10.
# Measures, per variant, how many answers name the right symbols, and what it cost to find them.
# Read-only: Claude gets no edit tools; the project must stay clean.
#   eval/probe/probe.sh [--variant harness|flows] [--model M] [--only q01-...] [--runs N]
# Results: eval/results/probe-<time>-<variant>/<question>.json; summary on stdout.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(cd "$here/../.." && pwd)
variant=harness; model="${EVAL_MODEL:-}"; only=""; runs=1
while [ "$#" -gt 0 ]; do
  case "$1" in
    --variant) variant=$2; shift 2 ;; --model) model=$2; shift 2 ;; --only) only=$2; shift 2 ;; --runs) runs=$2; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
project=${EVAL_PROJECT:?set EVAL_PROJECT to the eval copy of the project (see eval/README.md)}
vfile="$plugin/eval/variants/$variant.json"
mapfile -t vargs < <(jq -r '.claude_args // [] | .[]' "$vfile")
out="${EVAL_RESULTS_DIR:-$plugin/eval/results}/probe-$(date +%Y%m%d-%H%M%S)-$variant"; mkdir -p "$out"
cd "$project" || exit 2
[ -z "$(git status --porcelain)" ] || { echo "eval project is not clean" >&2; exit 2; }

allowed=(Read Grep Glob Skill "Bash(m2 *)" "Bash(grep *)" "Bash(find *)" "Bash(ls *)" "Bash(cat *)" "Bash(head *)" "Bash(sed -n *)"
         "mcp__plugin_magento-harness_magento__*")
suffix='Answer concisely: name the exact classes (with namespace), methods, events and config files involved, as they are in THIS installation (Magento 2.4.7-p10). Do not change any files.'

for r in $(seq 1 "$runs"); do
jq -c '.[]' "$here/questions.json" | while IFS= read -r q; do
  id=$(jq -r .id <<<"$q"); [ -n "$only" ] && [ "$id" != "$only" ] && continue
  printf '%s\n\n%s\n' "$(jq -r .question <<<"$q")" "$suffix" \
    | timeout 900 claude -p --plugin-dir "$plugin" --output-format json ${model:+--model "$model"} --max-budget-usd 2 \
        --allowedTools "${allowed[@]}" --disallowedTools Edit Write NotebookEdit "${vargs[@]}" > "$out/$id-r$r.raw.json" 2>"$out/$id-r$r.err"
  answer=$(jq -r '.result // ""' "$out/$id-r$r.raw.json" 2>/dev/null)
  jq -n --argjson q "$q" --arg a "$answer" --slurpfile c <(jq -c . "$out/$id-r$r.raw.json" 2>/dev/null || echo '{}') '
    ($c[0] // {}) as $c
    | ($q.all | map(. as $p | $a | test($p; "i"))) as $all
    | ($q.any | map(. as $p | $a | test($p; "i"))) as $any
    | {id: $q.id, correct: (($all | all) and (($q.any | length) == 0 or ($any | any))),
       missing: [ $q.all[] as $p | select(($a | test($p; "i")) | not) | $p ],
       turns: $c.num_turns, cost_usd: $c.total_cost_usd, duration_ms: $c.duration_ms, answer: $a}' > "$out/$id-r$r.json"
  jq -r '"\(.id): correct=\(.correct) cost=$\(.cost_usd // "-") time=\((.duration_ms // 0)/1000|floor)s \(if .missing|length>0 then "missing=\(.missing)" else "" end)"' "$out/$id-r$r.json"
done
done
[ -z "$(git status --porcelain)" ] || echo "WARNING: the project changed during the probe: $(git status --porcelain | head -3)"
jq -s -r --arg v "$variant" '"== \($v): \(map(select(.correct))|length)/\(length) correct, cost $\(map(.cost_usd // 0)|add*100|round/100), avg \((map(.duration_ms // 0)|add/length/1000)|floor)s per question"' "$out"/*-r[0-9].json
echo "results: $out"
