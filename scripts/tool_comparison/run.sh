#!/usr/bin/env bash
set -euo pipefail
source_dir=$(cd "$(dirname "$0")" && pwd -P)
cd "$source_dir"
mode=${1:-check}
case "$mode" in check|renew) ;; *) echo "Expected check or renew" >&2; exit 2 ;; esac
shasum -a 256 -c SHA256SUMS
scratch=$(mktemp -d "${TMPDIR:-/tmp}/comparison.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
source "$source_dir/tools.sh"
install_comparison_tools
cd "$source_dir"
export CRYSTAL_CACHE_DIR="$scratch/cache"
crystal-alpha tool format --check ./*.cr
crystal-alpha spec --error-on-warnings comparison_spec.cr
for program in measure collect render; do
  crystal-alpha build "$program.cr" --threads 2 --error-on-warnings --no-debug -o "$scratch/$program"
done
workers=2
if [[ $target == linux-x86_64 ]]; then workers=4; fi
for ((worker=0; worker<workers; worker++)); do
  CRYSTAL_CACHE_DIR="$scratch/cache-$worker" "$scratch/measure" "$worker" "$workers" "$scratch" "$mode" &
  pids[$worker]=$!
done
failed=0
for pid in "${pids[@]}"; do
  wait "$pid" || failed=1
done
if (( failed )); then exit 1; fi

"$scratch/collect" "$scratch" "$mode" "$scratch"/part-*.json
"$scratch/render" "$scratch/results.json" "$scratch/tool-comparison.md"
page=../../docs/tool-comparison.md
if [[ $mode == renew ]]; then
  cp "$scratch/results.json" results.json
  cp "$scratch/tool-comparison.md" "$page"
else
  diff -u "$page" "$scratch/tool-comparison.md"
  diff -u results.json "$scratch/results.json"
fi
echo "Compared every pair in ${SECONDS}s"
