#!/usr/bin/env bash
# Boundary cases of require_released_version, with a stand-in for Homebrew that
# answers as `brew info --json=v2` and `brew list --versions` do.
set -euo pipefail
. "$(dirname "$0")/installed_versions.sh"

RELEASED=2.0.30
LISTED=
brew() {
  case "$1" in
    info) if [ -n "$RELEASED" ]; then printf '{"formulae":[{"versions":{"stable":"%s"}}]}\n' "$RELEASED"; else return 1; fi ;;
    list) [ -n "$LISTED" ] || return 1; echo "$LISTED" ;;
  esac
}
expect() {
  local listed="$1" status="$2" output="$3" actual actual_status=0
  LISTED="$listed"
  actual="$(require_released_version amberframework/amber_cli/amber_cli 2>&1)" || actual_status=$?
  if [ "$actual_status $actual" != "$status $output" ]; then
    echo "installed '$listed': expected $status '$output', got $actual_status '$actual'" >&2
    exit 1
  fi
}

expect 'amber_cli 2.0.30' 0 'ok: amber_cli 2.0.30'
expect 'amber_cli 2.0.30_1' 0 'ok: amber_cli 2.0.30_1'
expect 'amber_cli 2.0.30_12' 0 'ok: amber_cli 2.0.30_12'
for listed in 'amber_cli 2.0.29' 'amber_cli 2.0.31' 'amber_cli 2.0.3' 'amber_cli 2.0.300' 'amber_cli 2x0.30' \
  'amber_cli 2.0.30_' 'amber_cli 2.0.30_0' 'amber_cli 2.0.27_1 2.0.30' 'amber_cli 2.0.30 2.0.27_1'; do
  expect "$listed" 1 "MISMATCH: '$listed', the tap releases amber_cli 2.0.30"
done
expect '' 1 "MISMATCH: 'amber_cli is not installed', the tap releases amber_cli 2.0.30"
RELEASED=
expect 'amber_cli 2.0.30' 1 'MISMATCH: amberframework/amber_cli/amber_cli has no released version'
echo "require_released_version boundary cases passed"
