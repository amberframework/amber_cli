#!/usr/bin/env bash
set -euo pipefail
folder=$(cd "$(dirname "$0")" && pwd)
source "$folder/tools.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
fail_comparison() { echo "$1" >&2; exit 1; }
source_dir=$work
cp "$folder/amber.pin" .
read_comparison_pin
for field in 1 2 3; do
  awk -v field="$field" '{$field="invalid"; print}' "$folder/amber.pin" > amber.pin
  status=0
  message=$(read_comparison_pin 2>&1) || status=$?
  [[ $status == 2 && $message == "Expected a release tag and two SHA-256 digests" ]] ||
    fail_comparison "Accepted invalid release field $field"
done
mkdir -p alpha/bin stock/mac/{embedded/{bin,lib},src} stock/crystal-1.22.3-1/{bin,share/crystal/src,lib/crystal}
touch alpha/bin/crystal-alpha stock/mac/embedded/bin/crystal stock/crystal-1.22.3-1/bin/crystal
chmod +x alpha/bin/crystal-alpha stock/mac/embedded/bin/crystal stock/crystal-1.22.3-1/bin/crystal
touch stock/mac/src/prelude.cr stock/crystal-1.22.3-1/share/crystal/src/prelude.cr
for platform in darwin-arm64 linux-x86_64; do
  select_compiler_paths "$platform"
  case "$platform" in
    darwin-arm64)
      [[ $stock_bin == "$PWD/stock/mac/embedded/bin/crystal" && $stock_src == "$PWD/stock/mac/src" ]] || fail_comparison "Wrong paths for $platform" ;;
    linux-x86_64)
      [[ $stock_bin == "$PWD/stock/crystal-1.22.3-1/bin/crystal" && $stock_lib == "$PWD/stock/crystal-1.22.3-1/lib/crystal" ]] || fail_comparison "Wrong paths for $platform" ;;
  esac
  for path in "$stock_bin" "$stock_lib" "$stock_src/prelude.cr" alpha/bin/crystal-alpha; do
    mv "$path" held
    status=0
    message=$(select_compiler_paths "$platform" 2>&1) || status=$?
    [[ $status == 1 && $message == "Incomplete compiler archive for $platform" ]] ||
      fail_comparison "Missing $path must stop $platform with the archive error"
    mv held "$path"
    select_compiler_paths "$platform"
  done
done
echo "Both stock archive layouts and eight missing paths passed"
