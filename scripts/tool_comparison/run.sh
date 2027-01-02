#!/usr/bin/env bash
set -euo pipefail
source_dir=$(cd "$(dirname "$0")" && pwd -P)
cd "$source_dir"
mode=${1:-check}
case "$mode" in check|renew|even|odd|combine) ;; *) echo "Unknown comparison mode" >&2; exit 2 ;; esac
shasum -a 256 -c SHA256SUMS
scratch=$(mktemp -d "${TMPDIR:-/tmp}/comparison.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
source "$source_dir/tools.sh"
install_comparison_tools "$mode"
cd "$source_dir"
export CRYSTAL_CACHE_DIR="$scratch/cache"
crystal-alpha tool format --check ./*.cr
build_comparison() {
  crystal-alpha build "$1.cr" --threads 2 --error-on-warnings --no-debug -o "$scratch/$1"
}
case "$mode" in
  combine)
    for part in even odd; do
      cmp -s amber.pin "reports/$part/amber.pin" ||
        { echo "Release pin mismatch for $part" >&2; exit 1; }
      for file in "reports/$part"/part-*.json; do
        cp "$file" "$scratch/part-$part-${file##*/}"
      done
    done
    mode=check ;;
  *)
    # The two hosted halves use the same comparison program and proof.
    case "$mode" in
      odd) ;;
      *) crystal-alpha spec --error-on-warnings comparison_spec.cr ;;
    esac
    build_comparison measure
    workers=2
    if [[ $target == linux-x86_64 ]]; then workers=4; fi
    ruby workers.rb "$scratch" "$workers" "$mode" 60
    case "$mode" in
      even|odd)
        mkdir -p reports
        mkdir "reports/$mode"
        cp amber.pin "$scratch"/part-*.json "reports/$mode/"
        exit 0 ;;
    esac ;;
esac

build_comparison collect
build_comparison render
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
