#!/usr/bin/env bash
# Makes a native app with the given Amber CLI and runs its `make verify-lock` the way
# a person without Amber on the PATH does. The lock the app ships with must pass, and
# the same lock with one character of Amber's commit changed must be refused.
#
# Usage: scripts/check_native_app_lock.sh AMBER_CLI
set -euo pipefail

amber_cli="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
work_folder="$(mktemp -d)"
trap 'rm -rf "$work_folder"' EXIT
cd "$work_folder"

"$amber_cli" new lock_check_app --type native -y > new.log || { cat new.log; exit 1; }
cd lock_check_app

if found="$(command -v amber)"; then
  echo "amber is on the PATH at $found; this check is about a Mac without it" >&2
  exit 1
fi
echo "amber is not on the PATH"

make verify-lock

# The last character of Amber's commit, changed.
sed -E '/^  amber:$/,/^$/ s/(\+git\.commit\.[0-9a-f]{39})[0-9a-f]$/\1x/' shard.lock > changed.lock
if cmp -s shard.lock changed.lock; then
  echo "shard.lock has no Amber commit to change" >&2
  exit 1
fi
mv changed.lock shard.lock
if refusal="$(make verify-lock 2> make.log)"; then
  echo "make verify-lock accepted a changed Amber commit" >&2
  exit 1
fi
echo "$refusal"
case "$refusal" in
  "shard.lock does not lock Amber at v"*) ;;
  *) cat make.log >&2; echo "make verify-lock failed for another reason" >&2; exit 1 ;;
esac
echo "a new native app checks its own shard.lock without amber"
