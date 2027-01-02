#!/usr/bin/env bash
set -euo pipefail
folder=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$folder/release_pin.sh" "$work/"
cd "$work"
# Replace just the network transport. Run the resolver's actual selection filter.
cat > gh <<'STUB'
#!/usr/bin/env bash
set -eu
echo "$2" > endpoint
[[ $1 == api && $3 == --jq ]] || exit 3
case ${TRANSPORT:-ok} in
  failed) exit 1 ;;
  extra) jq -r "$4" release.json | sed 's/$/ extra/'; exit 0 ;;
esac
jq -r "$4" release.json
STUB
chmod +x gh
export PATH="$work:$PATH" TAG=v2.0.34 BUILD=success GITHUB_EVENT_NAME=workflow_run
mac=$(printf 'a%.0s' {1..64})
linux=$(printf 'b%.0s' {1..64})
original="$TAG $mac $linux"
printf '%s\n' "$original" > amber.pin
fixture() {
  printf '{"tag_name":"%s","assets":[{"name":"amber_cli-linux-x86_64.tar.gz","digest":"%s"},{"name":"other","digest":"sha256:%s"},{"name":"amber_cli-darwin-arm64.tar.gz","digest":"sha256:%s"}]}\n' "$1" "$2" "$linux" "$3" > release.json
}
expect_release_error() {
  local status=0 message
  message=$(bash release_pin.sh 2>&1) || status=$?
  [[ $status == 1 && $message == "$1" && $(cat amber.pin) == "$original" ]] ||
    { echo "Expected $1, got status $status and $message" >&2; exit 1; }
}
fixture "$TAG" "sha256:$linux" "$mac"
bash release_pin.sh
[[ $(cat endpoint) == "repos/amberframework/amber_cli/releases/tags/$TAG" ]] || exit 1
GITHUB_EVENT_NAME=schedule TAG=v2.0.20 bash release_pin.sh
[[ $(cat endpoint) == repos/amberframework/amber_cli/releases/latest ]] || exit 1
TRANSPORT=failed expect_release_error "Cannot read release"
TRANSPORT=extra expect_release_error "Extra release fields"
GITHUB_EVENT_NAME=wrong expect_release_error "Unknown release event"
BUILD=failure expect_release_error "Release build failed"
TAG=invalid expect_release_error "Invalid release tag"
TAG=v2.0.32 expect_release_error "Release tag mismatch"
fixture "$TAG" "sha256:$mac" "$mac"
expect_release_error "Published checksum changed for $TAG"
fixture "$TAG" "sha256:$linux" "$linux"
expect_release_error "Published checksum changed for $TAG"
fixture "$TAG" "sha256:invalid" "$mac"
expect_release_error "Invalid Linux asset"
fixture "$TAG" "sha256:$linux" "$mac"
sed 's/amber_cli-darwin-arm64.tar.gz/other.tar.gz/' release.json > missing
mv missing release.json
expect_release_error "Invalid Darwin asset"
fixture invalid "sha256:$linux" "$mac"
expect_release_error "Invalid published version"
fixture v2.0.35 "sha256:$mac" "$linux"
TAG=v2.0.35 bash release_pin.sh
[[ $(cat amber.pin) == "v2.0.35 $linux $mac" ]] || exit 1
echo "Release, schedule, digest, tag, asset and upstream controls passed"

# Check each platform independently at both sides of the count and length bounds.
printf '%s\n' "$original" > amber.pin
for platform in Darwin Linux; do
  case "$platform" in
    Darwin) asset=amber_cli-darwin-arm64.tar.gz; hash=$mac ;;
    Linux) asset=amber_cli-linux-x86_64.tar.gz; hash=$linux ;;
  esac
  fixture "$TAG" "sha256:$linux" "$mac"
  cp release.json valid
  bash release_pin.sh
  for mode in missing duplicate; do
    jq --arg asset "$asset" --arg mode "$mode" '
      .assets |= map(if .name != $asset then . elif $mode == "missing" then empty else ., . end)
    ' valid > release.json
    expect_release_error "Invalid $platform asset"
  done
  for digest in "sha256:${hash%?}" "sha256:${hash}a" "sha512:$hash" "sha256:A${hash%?}"; do
    jq --arg asset "$asset" --arg digest "$digest" '
      (.assets[] | select(.name == $asset)).digest = $digest
    ' valid > release.json
    expect_release_error "Invalid $platform asset"
  done
done
echo "Both platform asset counts and digest boundaries passed"
