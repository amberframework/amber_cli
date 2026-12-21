#!/usr/bin/env bash
# The release recipe for amber and amber-lsp, shared by the release workflow,
# scripts/build_release.sh and the vision gate (which builds a pull request's own
# source with it, so the pull request proves the recipe the release will use).
#
#   - dependencies as the Homebrew formula installs them: frozen, production, no
#     shard postinstall step or executables;
#   - no extra flags, as generated apps build: the released compiler's standard
#     library brings in no C library beyond the OS layer. amber links one more, the
#     system's C SQLite library, which `amber database` runs on (libsqlite3-dev on
#     Debian and Ubuntu; macOS includes it). amber-lsp links none;
#   - each binary targets its architecture's baseline CPU (crystal-alpha tunes code
#     for the build machine unless told otherwise), as the Homebrew bottles do;
#   - early Linux wrappers exported Homebrew directories in LD_RUN_PATH.
#     The current wrapper supplies CRYSTAL_PATH only. Keep that source path
#     and clear any inherited LD_RUN_PATH so release binaries use system libc.
#
# Requires crystal-alpha (agent-crystal COMPILER_VERSION, default
# 1.22.3-incremental-11) and minecart (MINECART, default `minecart` on PATH).
#
# usage: build_release_binaries.sh OUTPUT_DIR
set -euo pipefail

output_dir="${1:?usage: build_release_binaries.sh OUTPUT_DIR}"
compiler_version="${COMPILER_VERSION:-1.22.3-incremental-11}"
minecart="${MINECART:-minecart}"
mkdir -p "$output_dir"

case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) baseline_cpu=apple-m1 ;;
  Linux/x86_64 | Linux/amd64) baseline_cpu=x86-64 ;;
  Linux/aarch64 | Linux/arm64) baseline_cpu=generic ;;
  *)
    echo "not a release target: $(uname -s) $(uname -m)" >&2
    exit 1
    ;;
esac

wrapper="$(command -v crystal-alpha)" || { echo "crystal-alpha is required (scripts/install_released_crystal_alpha.sh)" >&2; exit 1; }
keg_wrapper="$(readlink -f "$wrapper")"
if [[ "$keg_wrapper" != */agent-crystal/"$compiler_version"/bin/crystal-alpha ]]; then
  echo "crystal-alpha resolves to $keg_wrapper, not the agent-crystal $compiler_version keg" >&2
  exit 1
fi

# Minecart asks this compiler for its version; agent-crystal installs no `crystal`.
export CRYSTAL="${CRYSTAL:-crystal-alpha}"
"$minecart" install --frozen --production --skip-ai-docs --skip-postinstall --skip-executables

export CRYSTAL_OPTS="--mcpu $baseline_cpu"
compiler=crystal-alpha
if [[ "$(uname -s)" == Linux ]]; then
  compiler="$(dirname "$keg_wrapper")/../libexec/agent-crystal-bin"
  CRYSTAL_PATH="$(crystal-alpha env CRYSTAL_PATH)"
  export CRYSTAL_PATH
  unset LD_RUN_PATH
fi
echo "compiler=$compiler CRYSTAL_OPTS=$CRYSTAL_OPTS CRYSTAL_PATH=${CRYSTAL_PATH:-(wrapper)}"
"$compiler" --version
"$compiler" build src/amber_cli.cr -o "$output_dir/amber" --release
"$compiler" build src/amber_lsp.cr -o "$output_dir/amber-lsp" --release

if [[ "$(uname -s)" == Linux ]]; then
  if readelf -d "$output_dir/amber" "$output_dir/amber-lsp" | grep -E 'RPATH|RUNPATH'; then
    echo "a release binary carries a library search path" >&2
    exit 1
  fi
fi
