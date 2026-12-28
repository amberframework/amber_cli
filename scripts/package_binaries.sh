#!/usr/bin/env bash
# Build one release archive from two checked executables and their API card.
set -euo pipefail
[[ $# == 3 ]] || exit 64
target=$1
source_dir=$2
output=$3
case "$target" in
  darwin-arm64) checksum=(shasum -a 256) ;;
  linux-x86_64|linux-arm64) checksum=(sha256sum) ;;
  *) echo "unsupported release target: $target" >&2; exit 1 ;;
esac
mkdir -p "$output"
mkdir "$output/package" "$output/verify"
mkdir -p "$output/package/share/amber_cli/api"
cp "$source_dir/amber" "$source_dir/amber-lsp" "$output/package/"
cp src/amber_lsp/cards/crystal.yml "$output/package/share/amber_cli/api/"
(cd "$output/package" && "${checksum[@]}" amber amber-lsp > checksums.txt)
name="amber_cli-$target.tar.gz"
archive="$output/$name"
tar -czf "$archive" -C "$output/package" amber amber-lsp checksums.txt share
if [[ $target == darwin-arm64 ]]; then
  python3 -B scripts/check_macos_minimum.py "$(cat scripts/macos_minimum)" archive "$archive" amber amber-lsp
fi
tar -xzf "$archive" -C "$output/verify"
(cd "$output/verify" && "${checksum[@]}" -c checksums.txt)
cmp src/amber_lsp/cards/crystal.yml "$output/verify/share/amber_cli/api/crystal.yml"
(cd "$output" && "${checksum[@]}" "$name" > "$name.sha256")
