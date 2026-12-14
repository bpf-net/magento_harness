#!/usr/bin/env bash
# Summarises eval results as markdown: one row per task x variant (averages over runs).
#   eval/report.sh [results-dir]      default: eval/results
set -uo pipefail
dir=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/results}
shopt -s nullglob
files=("$dir"/*/result.json)
[ "${#files[@]}" -gt 0 ] || { echo "no results in $dir"; exit 0; }

jq -s -r '
  def avg(f): (map(f | select(. != null)) | if length == 0 then null else (add / length) end);
  def r(x; n): if x == null then "-" else ((x * pow(10; n) | round) / pow(10; n) | tostring) end;
  . as $all
  | group_by([.task, .variant]) | map({
    task: .[0].task, variant: .[0].variant, runs: length,
    accepted: (map(select(.accepted)) | length),
    committed: (map(select(.committed)) | length),
    wiring_ok: (map(select(.wiring == "ok" or .wiring == "n/a")) | length),
    reviewed: (map(select((.reviews | length) > 0)) | length),
    rating: avg(.rating), turns: avg(.turns), cost: avg(.cost_usd),
    tokens_k: avg(.tokens.input + .tokens.output | . / 1000), time_min: avg(.wall_s / 60)
  }) as $rows
  | ["| Task | Variant | Runs | Accepted | Committed (gate) | Wiring OK | Reviewed | Rating 1-3 | Turns | Tokens (k) | Cost $ | Time min |",
     "|---|---|---|---|---|---|---|---|---|---|---|---|"]
  + ($rows | map("| \(.task) | \(.variant) | \(.runs) | \(.accepted)/\(.runs) | \(.committed)/\(.runs) | \(.wiring_ok)/\(.runs) | \(.reviewed)/\(.runs) | \(r(.rating; 1)) | \(r(.turns; 1)) | \(r(.tokens_k; 0)) | \(r(.cost; 2)) | \(r(.time_min; 1)) |"))
  + ["", "Per variant:", "",
     "| Variant | Runs | Accepted | Committed | Avg turns | Avg tokens (k) | Avg cost $ |", "|---|---|---|---|---|---|---|"]
  + ($all | group_by(.variant) | map(
       "| \(.[0].variant) | \(length) | \(map(select(.accepted)) | length) | \(map(select(.committed)) | length) | \(r(avg(.turns); 1)) | \(r(avg(.tokens.input + .tokens.output | . / 1000); 0)) | \(r(avg(.cost_usd); 2)) |"))
  | .[]' "${files[@]}"
