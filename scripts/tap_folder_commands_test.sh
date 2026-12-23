#!/usr/bin/env bash
# Boundary cases of require_released_taps.
set -euo pipefail
. "$(dirname "$0")/tap_folder_commands.sh"
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT

compiler='git -C "$(brew --repo crimson-knight/agent-crystal)" checkout main'
cli='git -C "$(brew --repo amberframework/amber_cli)" checkout main'

accepts() {
  printf '%s\n' "$@" > "$work/doc.md"
  (require_released_taps "$work/doc.md") 2> "$work/error" || { echo "refused, expected accepted: $*" >&2; exit 1; }
}
refuses() {
  local expected="$work/doc.md:$1"
  shift
  printf '%s\n' "$@" > "$work/doc.md"
  if (require_released_taps "$work/doc.md") 2> "$work/error"; then
    echo "accepted, expected refused: $*" >&2
    exit 1
  fi
  [ "$(tail -n +2 "$work/error")" = "$expected" ] || { echo "expected '$expected', got:" >&2; cat "$work/error" >&2; exit 1; }
}

accepts ''
accepts 'brew install amberframework/amber_cli/amber_cli' 'git init' 'switching keeps your data' 'checkouts'
accepts "$compiler" "$cli"

full=4ce433bb47c855afa7a660e4e5f48b9ff5b4bc4e
for line in "${cli/%main/--detach $full}" "${cli/%main/4ce433bb}" "${cli/%main/v2.0.27}" "${cli/%main/main~1}" \
  "${cli/%checkout main/fetch origin}" "  $cli" "$cli && true" "/usr/bin/$cli" "${cli/amberframework/someone}" \
  'tap_path="$(brew --repo amberframework/amber_cli)"' 'cd "$(brew --repository amberframework/amber_cli)"' \
  'From the amberframework/amber_cli tap directory, run `git checkout 4ce433bb`.' 'git switch v2.0.27' 'git reset --hard 4ce433bb' \
  '  --repo amberframework/amber_cli' '  checkout 4ce433bb' 'Checkout 4ce433bb first.' \
  'cd /opt/homebrew/Library/Taps/amberframework' "git -C \"\$tap\" checkout --detach $full"; do
  refuses "2:$line" "$compiler" "$line" "$cli"
done

# Each guide is read, not only the first one.
printf '%s\n' "$cli" > "$work/first.md"
printf '%s\n' "git checkout --detach $full" > "$work/second.md"
if (require_released_taps "$work/first.md" "$work/second.md") 2> "$work/error"; then
  echo "accepted a fixed commit in the second guide" >&2
  exit 1
fi
grep -qxF "$work/second.md:1:git checkout --detach $full" "$work/error"
echo "require_released_taps boundary cases passed"
