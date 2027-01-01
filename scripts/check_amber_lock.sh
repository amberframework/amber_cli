#!/usr/bin/env bash
# Runs from the installed app directory.
check_amber_lock() {
  local framework_commit="$1" framework_repository="$2"
  local amber_entry expected_amber_git expected_amber_commit expected_version
  # The Amber entry is the repository and commit this run asked for.
  if [[ "$(grep -cxF '  amber:' shard.lock)" != 1 ]]; then
    echo "Expected one Amber entry in shard.lock" >&2
    return 1
  fi
  amber_entry="$(awk '/^  amber:$/ { inside = 1; next } inside && /^    / { print; next } inside { exit }' shard.lock)"
  if [[ -n "$framework_commit" ]]; then
    expected_version="$(awk '/^version:[[:blank:]]/ {
      sub(/[[:space:]]*#.*/, "")
      if (NF == 2 && $2 ~ /^("[^"]+"|\047[^\047]+\047)$/) $2 = substr($2, 2, length($2)-2)
      if (NF == 2 && $2 ~ /^[0-9][a-zA-Z0-9.+_-]*$/) print $2
    }' lib/amber/shard.yml)"
    if [[ -z "$expected_version" || "$expected_version" == *$'\n'* ]]; then
      echo "Expected one version in lib/amber/shard.yml" >&2
      return 1
    fi
    expected_amber_commit="$framework_commit"
    expected_amber_git="https://github.com/${framework_repository}.git"
  else
    expected_version=2.0.0-rc.1
    expected_amber_commit="a946d294d17d771972dc0da7dd67af58824d6748"
    expected_amber_git="https://github.com/amberframework/amber.git"
  fi
  if [[ "$(grep '^    git:' <<<"$amber_entry")" != "    git: $expected_amber_git" ]]; then
    echo "Minecart locked Amber from a repository other than $expected_amber_git" >&2
    return 1
  fi
  if [[ "$(grep '^    version:' <<<"$amber_entry")" != "    version: $expected_version+git.commit.$expected_amber_commit" ]]; then
    echo "Expected amber at $expected_version+git.commit.$expected_amber_commit" >&2
    return 1
  fi
  if [[ -z "$framework_commit" ]] && ! grep -qxF "    checksum: sha256-v2:b8b2a313696e8dd1c81262dadac9eee9be600aabcec67a7d7ecc11b376499b03" <<<"$amber_entry"; then
    echo "Minecart locked Amber with another checksum" >&2
    return 1
  fi
}
