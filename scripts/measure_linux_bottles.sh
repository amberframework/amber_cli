#!/usr/bin/env bash
set -euo pipefail

work="$(mktemp -d)"
cd "$work"
case "$(uname -m)" in
  x86_64) cpu=x86_64 ;;
  aarch64) cpu=arm64 ;;
  *) echo 'expected a Linux Vision processor' >&2; exit 2 ;;
esac

verify() {
  printf '%s  %s\n' "$1" "$2" | sha256sum --check -
}
printf a > fixture
hash=$(sha256sum fixture | cut -d' ' -f1)
verify "$hash" fixture
printf b > fixture
if verify "$hash" fixture || verify "$hash" missing; then exit 1; fi

fetch() {
  local name=$1 version=$2 digest=$3 file="$1.tar.gz" repo
  if [[ "$cpu" == arm64 ]]; then digest=$4; fi
  if [[ "$name" == agent-crystal ]]; then
    curl -fsSL --retry 2 --max-time 120 -o "$file" \
      "https://github.com/crimson-knight/homebrew-agent-crystal/releases/download/agent-crystal-$version/agent-crystal-$version.${cpu}_linux.bottle.1.tar.gz"
  else
    repo="homebrew/core/${name/@//}"
    curl -fsSL --retry 2 --max-time 120 -H 'Authorization: Bearer QQ==' \
      "https://ghcr.io/v2/$repo/blobs/sha256:$digest" -o "$file"
  fi
  verify "$digest" "$file"
  tar -xzf "$file"
  test -d "$name/$version"
}

# Formula SHA-256 values, x86_64 then arm64. The compiler tap is
# 0ee95ef41587aa76b9912eb625b87dd20ade8ced and Homebrew core is
# 47c8ff00cad50e517123a6e5b5f17187e39a8a62.
start=$SECONDS
pids=()
while read -r name version x86 arm; do
  fetch "$name" "$version" "$x86" "$arm" &
  pids+=("$!")
done <<'BOTTLES'
agent-crystal 1.22.3-incremental-12 1c08df72c7650f1cceea9d059ebe14550b960cb9349c0c10aaa74dfd74f3de0d 17a38705d39bf42541502d023aa5f959a39d54cc279c25db8e60b8e1d6870e5c
llvm@21 21.1.8_1 b133e6bc26a1c352f3280ed27510617986881da02ed5593354b48e9bb9050956 95b388f71ef7c9321db7a383be2dfcddcf883b1861839514230cec8545f2cad3
lz4 1.11.1 f89740f8da822dda3870cefc3993db46d721944f4c8eb10755aee79ec5b0706e 14205882471527eb17656af9519512f70b76e9f944f6b68f3395253a175e15f4
xz 5.8.4 aa3b18af4d682e52746cd73dca60cec5422bfe1dc8bf4fff3c38a63fe4d516f5 fd4f4c75678cc31e474931ff9798f0ca9aeb137b401faec2f6339891f2b40f94
zlib-ng-compat 2.3.3_1 b8d7e8802092be9ecc516a0a43f35da61f3a83c73ba2e65b55419195a7ce7718 e5fb75f8592d741139b0490622f5d2b232cfefeb79397b3158aba630258da6a4
zstd 1.6.0 f9fb6295ab9b8cbaef315f84ed29b42b86e4d54848d67153b2373b9d9a5dab47 0b6bc6c6f35848f5205ef7619a6f415bd149af2d5ab9e82317f12bd178c20406
ncurses 6.6 12c037b176c3300398cc53f0f278ba14195ae525cb6188dc085fd07236e5db48 02abc7eacf7d1f27c992888494a19a397bd4911fc6a92c34db232714488aec12
libedit 20260512-3.1 4d9a605075987c2f832b9caa24b1a5b56dee88ae662cb6a4efee375fce1d8dcf 3ee15b0b1cc6e265dd7a39326cfdeb7e2c72ad5e8943f40f328ddfcb72690e81
libffi 3.8.2 e1cb062cc041eed46c0030ea483ba517f69d258e4cfeb5bbed02fd496d8faab5 1b261d36e12abb3d24719c82bb5a3c1878df4c7bf4dc05f31f956bd07648e35f
pkgconf 3.0.11 4657c8c704d846d6b2a0b7e3a7d44513c7f9fe22721debe1a6292b02226f7c62 1d8dc2d266572d5491b094de900891372681eb9a58b58d1dc4871fe6da145010
BOTTLES
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
echo "cpu=$cpu extraction_seconds=$((SECONDS-start)) failed=$failed"
if (( failed )); then exit 1; fi
compiler=agent-crystal/1.22.3-incremental-12/libexec/agent-crystal-bin
readelf -l "$compiler" | grep 'program interpreter'
status=0
"$compiler" --version || status=1
ruby "$GITHUB_WORKSPACE/scripts/vision_gate/linkage.rb" --kind compiler "$compiler" || status=1
exit "$status"
