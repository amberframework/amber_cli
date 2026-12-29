#!/usr/bin/env bash
# Check each handoff between the compiler, native linker and archive consumers.
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
minimum=$(cat "$scripts/macos_minimum")
refuse() { echo "$1" >&2; exit 1; }
check() { ruby "$scripts/check_macos_minimum.rb" "$minimum" "$@"; }
verify() {
  local digest
  [[ -f $1 && ! -L $1 ]] || refuse "missing input ${1##*/}"
  digest=$(shasum -a 256 < "$1")
  [[ ${digest%% *} == "$2" ]] || refuse "checksum mismatch ${1##*/}"
}

case "${1:-}" in
  link)
    [[ $# == 4 ]] || exit 64
    cd "$2"
    verify amber.o "$3"
    verify amber-lsp.o "$4"
    check object amber.o
    check object amber-lsp.o

    # Homebrew bdw-gc 8.2.12 for arm64 Sequoia. The compiler's own collector
    # has a newer minimum, so link this exact library by path.
    digest=4946f5bffaceac9224502320f941350ab5301293e876d947d57926468b880941
    curl -fsSL --retry 3 --connect-timeout 30 --max-time 300 -H 'Authorization: Bearer QQ==' \
      "https://ghcr.io/v2/homebrew/core/bdw-gc/blobs/sha256:$digest" -o collector.tar.gz
    verify collector.tar.gz "$digest"
    tar -xOzf collector.tar.gz bdw-gc/8.2.12/lib/libgc.a >libgc.a
    verify libgc.a 0fec25d338466caa9c7c7de4cdc7475e40ae611f9ddcde9f4cf9d0ca8b7edeb8
    check library libgc.a
    for tool in amber amber-lsp; do
      xcrun clang -arch arm64 -mmacosx-version-min="$minimum" -Wl,-fatal_warnings \
        -rdynamic -o "$tool" "$tool.o" libgc.a
    done
    ;;
  verify)
    [[ $# == 3 ]] || exit 64
    verify "$2" "$3"
    check archive "$2" amber amber-lsp
    ;;
  start)
    [[ $# == 4 ]] || exit 64
    [[ $(uname -m) == arm64 && $(sw_vers -productVersion) == "${minimum%%.*}."* ]] ||
      refuse "expected the macOS ${minimum%%.*} arm64 runner"
    for tool in amber amber-lsp; do
      [[ -x "$2/$tool" && -f "$2/$tool" && ! -L "$2/$tool" ]] || refuse "missing command $tool"
      actual=$("$2/$tool" --version) || refuse "failed to start $tool"
      expected="Amber CLI v$3"
      if [[ $tool == amber-lsp ]]; then
        expected="amber-lsp 1.0.0 (amber_cli $3, commit $4)"
      fi
      [[ $actual == "$expected" ]] || refuse "unexpected $tool version"
      echo "$actual"
    done
    ;;
  *) echo "expected link, verify or start" >&2; exit 64 ;;
esac
