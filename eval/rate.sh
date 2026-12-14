#!/usr/bin/env bash
# Records your rating of a run's diff: 1 = unusable, 2 = usable after fixes, 3 = would merge as is.
#   eval/rate.sh <results/run-dir> <1|2|3> [note]
# Read the diff first: <run-dir>/diff.patch
set -euo pipefail
dir=${1:?usage: eval/rate.sh <run-dir> <1|2|3> [note]}; score=${2:?rating 1-3}; note=${3:-}
case "$score" in 1|2|3) ;; *) echo "rating must be 1, 2 or 3" >&2; exit 2 ;; esac
f="$dir/result.json"; [ -f "$f" ] || { echo "no $f" >&2; exit 2; }
jq --argjson s "$score" --arg n "$note" '.rating = $s | .rating_note = (if $n == "" then null else $n end)' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
jq -c '{task, variant, ts, rating, rating_note}' "$f"
