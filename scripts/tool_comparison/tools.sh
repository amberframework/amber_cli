# Called in an empty temporary directory. The repository installer checks
# the complete download before tar or any program can read it.
select_compiler_paths() {
  local target=$1 stock_root
  if [[ $target == darwin-arm64 ]]; then
    stock_bin=$(find "$PWD/stock" -path '*/embedded/bin/crystal' -type f)
    stock_root=${stock_bin%/embedded/bin/crystal}
    stock_src="$stock_root/src"
    stock_lib="$stock_root/embedded/lib"
  else
    stock_root="$PWD/stock/crystal-1.22.3-1"
    stock_bin="$stock_root/bin/crystal"
    stock_src="$stock_root/share/crystal/src"
    stock_lib="$stock_root/lib/crystal"
  fi
  [[ -x $stock_bin && -f $stock_src/prelude.cr && -d $stock_lib && -x $PWD/alpha/bin/crystal-alpha ]] ||
    { echo "Incomplete compiler archive for $target" >&2; return 1; }
}

read_comparison_pin() {
  read -r amber darwin linux < "$source_dir/amber.pin"
  [[ $amber =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && $darwin =~ ^[0-9a-f]{64}$ && $linux =~ ^[0-9a-f]{64}$ ]] ||
    { echo "Expected a release tag and two SHA-256 digests" >&2; return 2; }
}

install_comparison_tools() {
  source "$source_dir/../install_archives.sh"
  target=$(archive_platform "$(uname -s)" "$(uname -m)")
  case "$target" in darwin-arm64) export PATH="$PATH:/opt/homebrew/bin" ;; esac
  command -v pkg-config

  read_comparison_pin
  case "$target" in
    darwin-arm64)
      amber_hash=$darwin
      alpha_hash=823b4904057da677415b4a15b3693a0999d657d2a0df2f411ff20551d8b01359
      stock=darwin-universal
      stock_hash=a37341e3caca06790bd89447e0c264d9f0d9824e0eae050e35bdebb027796433
      ameba=darwin-aarch64
      ameba_hash=904fd3fb6616a7dff0df91b19c1fc3a16551d13cf7f956e3af0f390a99abbe37
      typos=aarch64-apple-darwin
      typos_hash=a4877e9ec7062dcd4115a65184c31452dbdc59f06e42c81e13a2230710d92717 ;;
    linux-x86_64)
      amber_hash=$linux
      alpha_hash=2314219e7529f55a2697886e8f571d3d2a61a85bf0233dc91281e9a8d9e5feb8
      stock=linux-x86_64-bundled
      stock_hash=140302ecb6316b6202895caf3a4764810a0d60b0ca2d81c8156891171dc2ff60
      ameba=linux-musl-x86_64
      ameba_hash=0c17718e3ec4fcc16ec2d3fb31207edbb5e08529ce2742dceef63b2439b2afd0
      typos=x86_64-unknown-linux-musl
      typos_hash=e9f7ad767336661a22b4977e929bdb8fef3d3d1ddb630e0cace651058e762681 ;;
    *) echo "Unsupported target $target" >&2; exit 2 ;;
  esac

  install_comparison_tool() {
    local repo=$1 tag=$2 archive=$3 digest=$4 folder=$5
    fetch_archive "https://github.com/$repo/releases/download/$tag/$archive.tar.gz" "$digest"
    mkdir "$folder"
    tar xzf "$archive.tar.gz" -C "$folder"
  }

  install_comparison_tool crimson-knight/crystal v1.22.3-incremental-12 "crystal-alpha-$target" "$alpha_hash" alpha
  # Combining observations only builds the scorer and the page writer.
  export PATH="$PWD/alpha/bin:$PATH" CRYSTAL_WORKERS=1
  unset CRYSTAL_PATH CRYSTAL_LIBRARY_PATH
  test -x "$PWD/alpha/bin/crystal-alpha"
  crystal-alpha --version | grep -F 'Crystal 1.22.3 '
  case "${1:-check}" in combine) return 0 ;; esac
  install_comparison_tool crystal-lang/crystal 1.22.3 "crystal-1.22.3-1-$stock" "$stock_hash" stock
  install_comparison_tool amberframework/amber_cli "$amber" "amber_cli-$target" "$amber_hash" cli
  install_comparison_tool crystal-ameba/ameba v1.7.1 "ameba-1.7.1-$ameba" "$ameba_hash" upstream
  install_comparison_tool crate-ci/typos v1.53.0 "typos-v1.53.0-$typos" "$typos_hash" spelling

  mkdir bin
  for binary in ameba amber-lsp typos; do
    path=$(find "$PWD/upstream" "$PWD/cli" "$PWD/spelling" -type f -name "$binary")
    test -x "$path"
    ln -s "$path" "bin/$binary"
  done
  select_compiler_paths "$target"
cat > bin/crystal <<'WRAPPER'
#!/bin/sh
export CRYSTAL_PATH="lib:$stock_src" CRYSTAL_LIBRARY_PATH="$stock_lib"
exec "$stock_bin" "$@"
WRAPPER
  chmod +x bin/crystal
  export stock_bin stock_src stock_lib PATH="$PWD/bin:$PATH"
  crystal --version | grep -F 'Crystal 1.22.3 '
  amber-lsp --version | grep -F "amber_cli ${amber#v},"
  ameba --version | grep -F '1.7.1'
  typos --version | grep -F '1.53.0'
}
