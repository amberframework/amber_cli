#!/usr/bin/env bash
# The release recipe for amber and amber-lsp, shared by the release workflow,
# scripts/build_release.sh and the vision gate (which builds a pull request's own
# source with it, so recipe changes exercise the same optimization as releases).
#
#   - dependencies as the Homebrew formula installs them: frozen, production, no
#     shard postinstall step or executables;
#   - no extra flags, as generated apps build: the released compiler's standard
#     library brings in no C library beyond the OS layer;
#   - each binary targets its architecture's baseline CPU (crystal-alpha tunes code
#     for the build machine unless told otherwise), as the Homebrew bottles do;
#   - early Linux wrappers exported Homebrew directories in LD_RUN_PATH.
#     The current wrapper supplies CRYSTAL_PATH only. Keep that source path
#     and clear any inherited LD_RUN_PATH so release binaries use system libc.
#
# Requires crystal-alpha (agent-crystal COMPILER_VERSION, default
# 1.22.3-incremental-12) and minecart (MINECART, default `minecart` on PATH).
#
# usage: build_release_binaries.sh OUTPUT_DIR [ordinary|release|macos-objects]
set -euo pipefail

output_dir="${1:?usage: build_release_binaries.sh OUTPUT_DIR}"
compiler_version="${COMPILER_VERSION:-1.22.3-incremental-12}"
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
optimization=--release
if [[ "${GITHUB_EVENT_NAME:-}" == pull_request && "${2:-}" == ordinary ]]; then
  optimization=--no-debug
fi
if [[ ${2:-} == macos-objects ]]; then
  [[ $(uname -s)/$(uname -m) == Darwin/arm64 ]] || { echo "expected Apple Silicon" >&2; exit 1; }
  minimum=$(cat scripts/macos_minimum)
  for tool in amber amber-lsp; do
    source=amber_cli
    if [[ $tool == amber-lsp ]]; then source=amber_lsp; fi
    /usr/bin/time -l "$compiler" build "src/$source.cr" -o "$output_dir/$tool" --release \
      --error-on-warnings --release-units 8 --cross-compile --target="aarch64-apple-macosx$minimum"
    python3 -B scripts/check_macos_minimum.py "$minimum" object "$output_dir/$tool.o"
  done
  exit 0
fi
"$compiler" build src/amber_cli.cr -o "$output_dir/amber" "$optimization"
"$compiler" build src/amber_lsp.cr -o "$output_dir/amber-lsp" "$optimization"

if [[ "$(uname -s)" == Linux ]]; then
  if readelf -d "$output_dir/amber" "$output_dir/amber-lsp" | grep -E 'RPATH|RUNPATH'; then
    echo "a release binary carries a library search path" >&2
    exit 1
  fi
fi
