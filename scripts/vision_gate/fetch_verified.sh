#!/usr/bin/env bash
# Downloads a file and refuses it unless its sha256 matches the pin.
# usage: fetch_verified.sh SHA256 DESTINATION URL [FALLBACK_URL...]
set -euo pipefail

expected="$1"
destination="$2"
shift 2
if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
  echo "not a sha256: $expected" >&2
  exit 2
fi
mkdir -p "$(dirname "$destination")"
downloaded=no
for url in "$@"; do
  if curl --fail --location --silent --show-error --retry 3 --output "$destination" "$url"; then
    downloaded=yes
    echo "downloaded $url"
    break
  fi
done
if [[ "$downloaded" != yes ]]; then
  echo "could not download $destination from: $*" >&2
  exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
  actual="$(sha256sum "$destination" | cut -d' ' -f1)"
else
  actual="$(shasum -a 256 "$destination" | cut -d' ' -f1)"
fi
if [[ "$actual" != "$expected" ]]; then
  echo "sha256 mismatch for $destination: expected $expected, got $actual" >&2
  rm -f "$destination"
  exit 1
fi
echo "verified $destination sha256 $actual"
