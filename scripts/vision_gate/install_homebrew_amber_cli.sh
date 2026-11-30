#!/usr/bin/env bash
# Installs amber (the amber_cli formula) and minecart as users get them: bottles from
# amberframework/homebrew-amber_cli at a pinned tap commit, with Homebrew checking
# each bottle against the sha256 in its formula. Run after
# scripts/install_released_crystal_alpha.sh, which pins Homebrew and homebrew/core.
#
# usage: install_homebrew_amber_cli.sh TAP_COMMIT EVIDENCE_FILE
set -euo pipefail

tap_commit="$1"
evidence_file="$2"
tap=amberframework/amber_cli

# shellcheck source=scripts/homebrew_pinned.sh
. "$(cd "$(dirname "$0")/.." && pwd)/homebrew_pinned.sh"
eval "$("$HOMEBREW_PINNED_PREFIX/bin/brew" shellenv)"

homebrew_pin_tap "$tap" https://github.com/amberframework/homebrew-amber_cli "$tap_commit"
if brew trust --help >/dev/null 2>&1; then
  brew trust --formula "$tap/amber_cli"
  brew trust --formula "$tap/minecart"
fi
homebrew_install_pinned "$tap/amber_cli" "$tap/minecart"

prefix="$(brew --prefix)"
amber="$prefix/opt/amber_cli/bin/amber"
amber_lsp="$prefix/opt/amber_cli/bin/amber-lsp"
minecart="$prefix/opt/minecart/libexec/minecart"
test -x "$amber" && test -x "$amber_lsp" && test -x "$minecart"
{
  echo "amber_cli_tap_commit=$(git -C "$(brew --repository "$tap")" rev-parse HEAD)"
  echo "amber=$amber version=$("$amber" --version)"
  echo "amber_lsp=$amber_lsp"
  echo "minecart=$minecart version=$("$prefix/bin/minecart" --version)"
} > "$evidence_file"
homebrew_record_bottles "$evidence_file" "$tap/amber_cli" "$tap/minecart"
cat "$evidence_file"
