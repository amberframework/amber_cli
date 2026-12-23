# Sourced by scripts/run_install_guide.sh. require_released_version TAP_FORMULA
# passes when Homebrew holds exactly one version of the formula and it is the one
# the tap releases, with or without a formula revision (`_1`). It prints what it
# found and returns 1 when the version differs or the formula is not installed.
# scripts/installed_versions_test.sh holds its boundary cases.
require_released_version() {
  local formula="$1" name="${1##*/}" released installed
  released="$(brew info --json=v2 "$formula" | jq -r '.formulae[0].versions.stable')" || released=""
  if [ -z "$released" ] || [ "$released" = null ]; then
    echo "MISMATCH: $formula has no released version" >&2
    return 1
  fi
  installed="$(brew list --versions "$name")" || installed="$name is not installed"
  if [[ "$installed" =~ ^"$name $released"(_[1-9][0-9]*)?$ ]]; then
    echo "ok: $installed"
  else
    echo "MISMATCH: '$installed', the tap releases $name $released" >&2
    return 1
  fi
}
