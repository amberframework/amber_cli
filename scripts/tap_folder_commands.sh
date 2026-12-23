# Sourced by the doc check. require_released_taps DOC... passes when the only
# lines in the DOCs that touch a Homebrew tap's folder are the two that return a
# tap to its released state. A tap commit named in a guide grows old unnoticed;
# the formulae already pin each release and its checksums. On failure it names
# each other line and exits 1.
# scripts/tap_folder_commands_test.sh holds its boundary cases.
require_released_taps() {
  local others
  others="$(grep -HnE 'brew +--repo|Library/Taps|--detach' "$@" |
    grep -vE '^[^:]+:[0-9]+:git -C "\$\(brew --repo (crimson-knight/agent-crystal|amberframework/amber_cli)\)" checkout main$')" || true
  if [ -n "$others" ]; then
    echo "these guide lines hold a tap at a fixed commit; install the released packages instead:" >&2
    echo "$others" >&2
    exit 1
  fi
}
