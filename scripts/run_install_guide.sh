#!/usr/bin/env bash
# scripts/run_install_guide.sh
#
# Runs the README's Homebrew install block as written, on a machine whose
# Homebrew has neither tap yet, then runs each line of docs/ONBOARDING.md's
# "Check the result" block and compares what it prints with the `# expected`
# comment on that line: the first line printed must contain it. Any
# difference, or a failed step, exits non-zero.
# CI runs it on a hosted Linux runner whenever an install example changes.
set -euo pipefail

cd "$(dirname "$0")/.."

# The fenced bash block that follows a heading, without the fences.
block_after() {
  awk -v heading="$2" '
    index($0, heading) == 1 { seen = 1; next }
    seen && /^```bash$/ { inside = 1; next }
    inside && /^```$/ { exit }
    inside { print }
  ' "$1"
}

install_block="$(block_after README.md '### Homebrew on macOS or Linux')"
check_block="$(block_after docs/ONBOARDING.md 'Check the result:')"
if [ -z "$install_block" ] || [ -z "$check_block" ]; then
  echo "install guide: README install block or ONBOARDING check block not found" >&2
  exit 1
fi

for tap in crimson-knight/agent-crystal amberframework/amber_cli; do
  if brew tap | grep -qx "$tap"; then
    echo "install guide: $tap is already tapped; run this on a clean Homebrew" >&2
    exit 1
  fi
done

echo "== README install block"
printf '%s\n' "$install_block"
bash -euo pipefail -c "$install_block"

echo "== Installed versions are the ones the taps release"
failures=0
for formula in crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli; do
  name="${formula##*/}"
  released="$(brew info --json=v2 "$formula" | jq -r '.formulae[0].versions.stable')"
  installed="$(brew list --versions "$name")"
  if [[ "$installed" =~ ^"$name $released"(_[0-9]+)?$ ]]; then
    echo "ok: $installed"
  else
    echo "MISMATCH: installed '$installed', the tap releases $name $released" >&2
    failures=$((failures + 1))
  fi
done

echo "== ONBOARDING checks"
while IFS= read -r line; do
  [ -n "$line" ] || continue
  command="${line%%#*}"
  expected="${line#*# }"
  command="${command%"${command##*[![:space:]]}"}"
  actual="$(bash -c "$command" 2>&1 | head -1)"
  if [[ "$actual" == *"$expected"* ]]; then
    echo "ok: $command -> $actual"
  else
    echo "MISMATCH: $command printed '$actual', the guide says '$expected'" >&2
    failures=$((failures + 1))
  fi
done <<<"$check_block"
exit "$failures"
