#!/usr/bin/env bash
set -euo pipefail
folder=$(cd "$(dirname "$0")" && pwd)
source "$folder/tools.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir -p alpha/bin stock/mac/{embedded/{bin,lib},src} stock/crystal-1.22.3-1/{bin,share/crystal/src,lib/crystal}
touch alpha/bin/crystal-alpha stock/mac/embedded/bin/crystal stock/crystal-1.22.3-1/bin/crystal
chmod +x alpha/bin/crystal-alpha stock/mac/embedded/bin/crystal stock/crystal-1.22.3-1/bin/crystal
touch stock/mac/src/prelude.cr stock/crystal-1.22.3-1/share/crystal/src/prelude.cr
for platform in darwin-arm64 linux-x86_64; do
  select_compiler_paths "$platform"
  case "$platform" in
    darwin-arm64)
      [[ $stock_bin == "$PWD/stock/mac/embedded/bin/crystal" && $stock_src == "$PWD/stock/mac/src" ]] ;;
    linux-x86_64)
      [[ $stock_bin == "$PWD/stock/crystal-1.22.3-1/bin/crystal" && $stock_lib == "$PWD/stock/crystal-1.22.3-1/lib/crystal" ]] ;;
  esac
  for path in "$stock_bin" "$stock_lib" "$stock_src/prelude.cr" alpha/bin/crystal-alpha; do
    mv "$path" held
    status=0
    message=$(select_compiler_paths "$platform" 2>&1) || status=$?
    [[ $status == 1 && $message == "Incomplete compiler archive for $platform" ]]
    mv held "$path"
    select_compiler_paths "$platform"
  done
done
echo "Both stock archive layouts and eight missing paths passed"
