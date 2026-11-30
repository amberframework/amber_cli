#!/usr/bin/env bash
set -euo pipefail

# The source commit is verified by its Git tree before it can run the web smoke.
# 2025.11.25.10 is the Minecart amberframework/homebrew-amber_cli ships (its
# published source asset, minecart-source-2025.11.25.10.tar.gz, has sha256
# fc6727f031031eef05da54054a331c8dc004f8fef23878a30f6d43f77c53e671). It is a
# Minecart that compiles under the Mica regex engine of crystal-alpha (2025.11.25.9
# has a backreference in src/commands/docs.cr that Mica rejects).
minecart_commit=3f64555a923f8e9f6a61b99d99d81b607a2ff7c4
minecart_tree=23113d32d216c679b4327c6c0b0cc5633ece3397
minecart_repository="${MINECART_SOURCE_REPOSITORY:-https://github.com/crimson-knight/shards.git}"
minecart_source_ref="${MINECART_SOURCE_REF:-refs/tags/v2025.11.25.10}"
install_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/amber-pinned-minecart"

mkdir -p "$install_root"
git -C "$install_root" init -q
if git -C "$install_root" remote get-url origin >/dev/null 2>&1; then
  git -C "$install_root" remote set-url origin "$minecart_repository"
else
  git -C "$install_root" remote add origin "$minecart_repository"
fi
git -C "$install_root" fetch --depth=1 origin "$minecart_source_ref"
git -C "$install_root" checkout -q --detach FETCH_HEAD
test "$(git -C "$install_root" rev-parse HEAD)" = "$minecart_commit"
test "$(git -C "$install_root" rev-parse 'HEAD^{tree}')" = "$minecart_tree"

# crystal-alpha is preferred; CI runners and Homebrew have stock crystal.
if [[ -z "${CRYSTAL:-}" ]]; then
  if command -v crystal-alpha >/dev/null 2>&1; then CRYSTAL=crystal-alpha; else CRYSTAL=crystal; fi
fi
make -C "$install_root" bin/minecart bin/shards-alpha CRYSTAL="$CRYSTAL"
test -x "$install_root/bin/minecart"
test -x "$install_root/bin/shards-alpha"
"$install_root/bin/minecart" --version | grep -F "Minecart 2025.11.25.10"
"$install_root/bin/shards-alpha" --version | grep -F "Minecart 2025.11.25.10"

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$install_root/bin" >> "$GITHUB_PATH"
else
  echo "Add $install_root/bin to PATH before running the web smoke."
fi
