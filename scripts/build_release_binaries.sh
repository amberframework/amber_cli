#!/usr/bin/env bash
# The release recipe for amber and amber-lsp, shared by the release workflow,
# scripts/build_release.sh and the vision gate (which builds a pull request's own
# source with it, so the pull request proves the recipe the release will use).
#
#   - dependencies as the Homebrew formula installs them: frozen, production, no
#     shard postinstall step or executables;
#   - no extra flags, as generated apps build: the released compiler's standard
#     library brings in no C library beyond the OS layer;
#   - each binary targets its architecture's baseline CPU (crystal-alpha tunes code
#     for the build machine unless told otherwise), as the Homebrew bottles do;
#   - on Linux the crystal-alpha wrapper exports LD_RUN_PATH with the Homebrew
#     library directories, which the linker writes into the binary as RUNPATH. A
#     release binary must load libc from the system, even on a machine that has
#     Homebrew, so Linux builds call the compiler behind the wrapper with the
#     wrapper's CRYSTAL_PATH and no LD_RUN_PATH.
#
# Requires crystal-alpha (agent-crystal COMPILER_VERSION, default
# 1.22.3-incremental-8_2) and minecart (MINECART, default `minecart` on PATH).
#
# usage: build_release_binaries.sh OUTPUT_DIR
set -euo pipefail

output_dir="${1:?usage: build_release_binaries.sh OUTPUT_DIR}"
compiler_version="${COMPILER_VERSION:-1.22.3-incremental-8_2}"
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
