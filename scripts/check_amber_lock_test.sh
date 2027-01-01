#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/check_amber_lock.sh"
app="$(mktemp -d)"
trap 'rm -rf "$app"' EXIT
cd "$app"
mkdir -p lib/amber
printf 'name: amber\nversion: 2.1.0\n' >lib/amber/shard.yml
read -r version commit checksum < <(awk '
  /^amber:$/ {amber=1; next}
  /^[^ ]/ {amber=0}
  amber && $1 == "version:" {v=$2}
  amber && $1 == "commit:" {c=$2}
  amber && $1 == "checksum:" {print v,c,$2; exit}
' "$here/pinned_releases.lock.yml")
chosen=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

check_case() {
  local expected="$1" message
  cat >shard.lock <<LOCK
version: 2.0
shards:
  amber:
    git: https://github.com/$2.git
    version: $3+git.commit.$4
    checksum: $checksum
LOCK
  if [[ -n "${6:-}" ]]; then printf '%s\n' "$6" >>shard.lock; fi
  if message="$(check_amber_lock "$5" example/amber 2>&1)"; then
    [[ -z "$expected" ]] || { echo "Expected refusal: $expected" >&2; exit 1; }
  else
    [[ -n "$expected" && "$message" == "$expected" ]] || { echo "Unexpected refusal: $message" >&2; exit 1; }
  fi
}
check_case "" amberframework/amber "$version" "$commit" ""
check_case "Expected amber at $version+git.commit.$commit" amberframework/amber 9.0.0 "$commit" ""
check_case "" example/amber 2.1.0 "$chosen" "$chosen"
check_case "Expected one Amber entry in shard.lock" example/amber 2.1.0 "$chosen" "$chosen" "  amber:"
check_case "Expected amber at 2.1.0+git.commit.$chosen" example/amber 2.1.0 "$commit" "$chosen"
check_case "Expected amber at 2.1.0+git.commit.$chosen" example/amber 2.1.1 "$chosen" "$chosen"
check_case "Minecart locked Amber from a repository other than https://github.com/example/amber.git" other/amber 2.1.0 "$chosen" "$chosen"
# Only the published release has a recorded checksum.
published_checksum="$checksum"
checksum="sha256-v2:$(printf '0%.0s' {1..64})"
check_case "Minecart locked Amber with another checksum" amberframework/amber "$version" "$commit" ""
check_case "" example/amber 2.1.0 "$chosen" "$chosen"
checksum="$published_checksum"
# The manifest's version may be quoted and carry a comment, and it stands there once.
printf 'name: amber\nversion: "2.1.0" # next\n' >lib/amber/shard.yml
check_case "" example/amber 2.1.0 "$chosen" "$chosen"
printf "version: '2.1.0'\n" >lib/amber/shard.yml
check_case "" example/amber 2.1.0 "$chosen" "$chosen"
printf 'version: 2.1.0\nversion: 2.1.0\n' >lib/amber/shard.yml
check_case "Expected one version in lib/amber/shard.yml" example/amber 2.1.0 "$chosen" "$chosen"
printf 'name: amber\n' >lib/amber/shard.yml
check_case "Expected one version in lib/amber/shard.yml" example/amber 2.1.0 "$chosen" "$chosen"
echo "Unix release lock checks passed"
if command -v pwsh >/dev/null; then
  pwsh -NoProfile -File "$here/check_web_lock_test.ps1"
fi
