#!/usr/bin/env bash
# Makes a native app with the given Amber CLI and runs its `make verify-lock` the way
# a person without Amber on the PATH does. The lock the app ships with must pass, and
# the same lock with one character of Amber's commit changed must be refused. The app
# is then in a folder with a space in its name, as after a move or a clone, because
# `amber new` makes no app there. The check writes inside the app only.
#
# Usage: scripts/check_native_app_lock.sh AMBER_CLI
set -euo pipefail

amber_cli="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
work_folder="$(mktemp -d)"
trap 'rm -rf "$work_folder"' EXIT
cd "$work_folder"

"$amber_cli" new lock_check_app --type native -y > new.log || { cat new.log; exit 1; }
mkdir "my apps"
mv lock_check_app "my apps/"
cd "my apps/lock_check_app"

# The files outside the app stay the same through every run.
expect_nothing_new_outside_the_app() {
  local found
  found="$(cd "$work_folder" && find . -path './my apps/lock_check_app' -prune -o -print | LC_ALL=C sort)"
  if [[ "$found" != $'.\n./my apps\n./new.log' ]]; then
    printf 'make verify-lock wrote outside the app:\n%s\n' "$found" >&2
    exit 1
  fi
}

if found="$(command -v amber)"; then
  echo "amber is on the PATH at $found; this check is about a Mac without it" >&2
  exit 1
fi
echo "amber is not on the PATH"

make verify-lock
expect_nothing_new_outside_the_app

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
expect_nothing_new_outside_the_app
case "$refusal" in
  "shard.lock does not lock Amber at v"*) ;;
  *) cat make.log >&2; echo "make verify-lock failed for another reason" >&2; exit 1 ;;
esac
echo "a new native app in a folder with a space checks its own shard.lock without amber"
