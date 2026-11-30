#!/usr/bin/env bash
# Builds the Minecart that ships with the released CLI through Homebrew
# (amberframework/homebrew-amber_cli Formula/minecart.rb): the published source
# asset of crimson-knight/shards, verified by sha256, built with crystal-alpha
# exactly as the formula builds it (`make bin/minecart bin/shards-alpha release=1`).
#
# usage: install_minecart.sh VERSION SHA256 INSTALL_DIR EVIDENCE_FILE
set -euo pipefail

version="$1"
expected_sha256="$2"
install_dir="$3"
evidence_file="$4"
script_dir="$(cd "$(dirname "$0")" && pwd)"

archive="$install_dir/download/minecart-source-$version.tar.gz"
bash "$script_dir/fetch_verified.sh" "$expected_sha256" "$archive" \
  "https://github.com/crimson-knight/shards/releases/download/v$version/minecart-source-$version.tar.gz"
rm -rf "$install_dir/source"
mkdir -p "$install_dir/source"
tar -xzf "$archive" -C "$install_dir/source" --strip-components 1
cd "$install_dir/source"
export CRYSTAL_CACHE_DIR="$install_dir/crystal-cache"
make bin/minecart bin/shards-alpha release=1 CRYSTAL=crystal-alpha
./bin/minecart --version | grep -F "Minecart $version"

if command -v sha256sum >/dev/null 2>&1; then
  binary_sha256="$(sha256sum bin/minecart | cut -d' ' -f1)"
else
  binary_sha256="$(shasum -a 256 bin/minecart | cut -d' ' -f1)"
fi
{
  echo "minecart_source=minecart-source-$version.tar.gz sha256=$expected_sha256"
  echo "minecart=$install_dir/source/bin/minecart sha256=$binary_sha256"
  echo "minecart_version=$(./bin/minecart --version)"
  echo "built_with=$(command -v crystal-alpha) make bin/minecart bin/shards-alpha release=1"
} | tee "$evidence_file"

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$install_dir/source/bin" >> "$GITHUB_PATH"
fi
