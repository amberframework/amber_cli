#!/usr/bin/env bash
# Resolves the release only after both platform assets have been published.
set -euo pipefail
cd "$(dirname "$0")"
refuse_release() { echo "$1" >&2; exit 1; }
case "$GITHUB_EVENT_NAME" in
  workflow_run)
    [[ $BUILD == success ]] || refuse_release "Release build failed"
    [[ $TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse_release "Invalid release tag"
    endpoint="tags/$TAG" ;;
  schedule|workflow_dispatch) endpoint=latest ;;
  *) refuse_release "Unknown release event" ;;
esac

pin=$(gh api "repos/amberframework/amber_cli/releases/$endpoint" --jq '
  def archive($path): [.assets[] | select(.name==$path) | .digest]
    | if length == 1 then .[0] else "missing" end;
  [.tag_name, archive("amber_cli-darwin-arm64.tar.gz"),
   archive("amber_cli-linux-x86_64.tar.gz")] | join(" ")') || refuse_release "Cannot read release"
read -r version mac linux extra <<< "$pin"
[[ $version =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse_release "Invalid published version"
[[ $endpoint == latest || $version == "$TAG" ]] || refuse_release "Release tag mismatch"
[[ $mac =~ ^sha256:[0-9a-f]{64}$ ]] || refuse_release "Invalid Darwin asset"
[[ $linux =~ ^sha256:[0-9a-f]{64}$ ]] || refuse_release "Invalid Linux asset"
[[ -z $extra ]] || refuse_release "Extra release fields"
candidate="$version ${mac#sha256:} ${linux#sha256:}"
read -r current _ < amber.pin
if [[ $version == "$current" ]]; then
  [[ $candidate == "$(cat amber.pin)" ]] || refuse_release "Published checksum changed for $current"
else
  printf '%s\n' "$candidate" > amber.pin
fi
