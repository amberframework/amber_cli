#!/usr/bin/env bash
# Vision pins the CLI tap before the shared install and records it afterward.
# The standalone entry point uses the same two functions.
pin_cli_tap() {
  local tap=amberframework/amber_cli tap_commit="$1"
  homebrew_pin_tap "$tap" https://github.com/amberframework/homebrew-amber_cli "$tap_commit"
  if brew trust --help >/dev/null 2>&1; then
    brew trust --formula "$tap/amber_cli"
    brew trust --formula "$tap/minecart"
  fi
}

record_cli_bottles() {
  local tap=amberframework/amber_cli evidence_file="$1" prefix amber amber_lsp minecart
  prefix="$(brew --prefix)"
  amber="$prefix/opt/amber_cli/bin/amber"
  amber_lsp="$prefix/opt/amber_cli/bin/amber-lsp"
  minecart="$prefix/opt/minecart/libexec/minecart"
  test -x "$amber"
  test -x "$amber_lsp"
  test -x "$minecart"
  {
    echo "amber_cli_tap_commit=$(git -C "$(brew --repository "$tap")" rev-parse HEAD)"
    echo "amber=$amber version=$("$amber" --version)"
    echo "amber_lsp=$amber_lsp"
    echo "minecart=$minecart version=$("$prefix/bin/minecart" --version)"
  } > "$evidence_file"
  homebrew_record_bottles "$evidence_file" "$tap/amber_cli" "$tap/minecart"
  cat "$evidence_file"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  . "$(cd "$(dirname "$0")/.." && pwd)/homebrew_pinned.sh"
  eval "$("$HOMEBREW_PINNED_PREFIX/bin/brew" shellenv)"
  pin_cli_tap "$1"
  homebrew_install_pinned amberframework/amber_cli/amber_cli amberframework/amber_cli/minecart
  record_cli_bottles "$2"
fi
