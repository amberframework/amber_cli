#!/usr/bin/env bash
# Exercise the real shell orchestration with small stand-ins for the three builds.
set -euo pipefail
folder=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/scripts/tool_comparison" "$work/docs"
cd "$work/scripts/tool_comparison"
cp "$folder/workers.rb" "$folder/amber.pin" .
# Shorten only the timeout in this disposable copy of the production entry point.
sed 's/ "\$mode" 60$/ "$mode" 1/' "$folder/run.sh" > run.sh
grep -F 'ruby workers.rb "$scratch" "$workers" "$mode" 1' run.sh
shasum -a 256 run.sh > SHA256SUMS
cat > tools.sh <<'STUB'
install_comparison_tools() { target=$TEST_TARGET; }
crystal-alpha() {
  case "$1" in
    tool) return 0 ;;
    spec) echo proof >> proof-runs ;;
    build) cp "$source_dir/driver" "${!#}"; chmod +x "${!#}" ;;
    *) exit 2 ;;
  esac
}
STUB
cat > driver <<'STUB'
#!/usr/bin/env bash
set -eu
case ${0##*/} in
  measure)
    echo "Lint/Example/positive compiler-$1" > "$3/project-$1.active"
    if [[ "$1" == "${TWO_COMMANDS:-}" ]]; then
      sleep 0.6
      echo "Lint/Example/control compiler-$1" > "$3/project-$1.active"
      sleep 0.6
    fi
    if [[ "$1" == "${STALL_WORKER:-}" ]]; then
      sleep 20 &
      echo "$!" > "$CHILD_FILE"
      wait
    fi
    case "$4" in
      even|odd) echo "$4 $1/$2" > "$3/part-$1.json" ;;
      *) echo "$1/$2" > "$3/part-$1.json" ;;
    esac
    [[ "$1" != "${FAIL_WORKER:-}" ]] ;;
  collect)
    output=$1
    shift 2
    cat "$@" > "$output/results.json" ;;
  render) { echo "Measured page"; cat "$1"; } > "$2" ;;
esac
STUB
ruby -r ./workers.rb -e '
  abort "deadline fired early" if ComparisonWorkers.expired?(59, 60)
  abort "deadline missed equality" unless ComparisonWorkers.expired?(60, 60)
  abort "deadline fired late" unless ComparisonWorkers.expired?(61, 60)
  abort "missing marker" unless ComparisonWorkers.describe("absent") == "starting absent"
'
export TEST_TARGET=darwin-arm64
bash run.sh renew
[[ $(cat results.json) == $'0/2\n1/2' ]] || exit 1
bash run.sh check
export TEST_TARGET=linux-x86_64
bash run.sh renew
[[ $(cat results.json) == $'0/4\n1/4\n2/4\n3/4' ]] || exit 1
bash run.sh check
printf 'published results\n' > before-results
printf 'published page\n' > before-page
cp before-results results.json
cp before-page ../../docs/tool-comparison.md
unchanged_publications() {
  cmp before-results results.json || { echo "Results replaced during failed renewal" >&2; exit 1; }
  cmp before-page ../../docs/tool-comparison.md || { echo "Page replaced during failed renewal" >&2; exit 1; }
}
status=0
FAIL_WORKER=2 bash run.sh renew 2>failure || status=$?
grep -Fx 'Worker failed: Lint/Example/positive compiler-2' failure
[[ $status == 1 ]] || { echo "Expected refusal, got $status" >&2; exit 1; }
unchanged_publications
cp driver measure
chmod +x measure
# Each command is shorter than its deadline. Their combined duration exceeds it.
TWO_COMMANDS=0 ruby workers.rb "$PWD" 1 check 1 ||
  { echo "The next command needs a fresh deadline" >&2; exit 1; }
grep -Fx "Lint/Example/control compiler-0" project-0.active
export CHILD_FILE="$PWD/child"
status=0
STALL_WORKER=0 bash run.sh renew 2>stall || status=$?
[[ $status == 1 ]] || exit 1
grep -Fx 'Command exceeded 1s: Lint/Example/positive compiler-0' stall
sleep 0.1
if kill -0 "$(cat child)" 2>/dev/null; then echo "Child still running" >&2; exit 1; fi
unchanged_publications
bash run.sh renew
bash run.sh check
echo stale >> ../../docs/tool-comparison.md
status=0
bash run.sh check > difference || status=$?
[[ $status == 1 ]] || { echo "Expected refusal, got $status" >&2; exit 1; }
grep -Fx -- '-stale' difference
echo "Both worker counts, worker failure and page drift passed"

rm -f proof-runs
bash run.sh even
bash run.sh odd
[[ $(cat proof-runs) == proof ]] || exit 1
printf '%s\n' 'even 0/4' 'even 1/4' 'even 2/4' 'even 3/4' 'odd 0/4' 'odd 1/4' 'odd 2/4' 'odd 3/4' > results.json
{ echo "Measured page"; cat results.json; } > ../../docs/tool-comparison.md
bash run.sh combine
for part in even odd; do
  echo changed >> "reports/$part/amber.pin"
  status=0
  bash run.sh combine > pin-error 2>&1 || status=$?
  [[ $status == 1 ]] || { echo "Expected $part pin rejection" >&2; exit 1; }
  grep -Fx "Release pin mismatch for $part" pin-error
  cp amber.pin "reports/$part/amber.pin"
done
# With the measured inputs held fixed, each published file must fail on its own.
for expected in results.json ../../docs/tool-comparison.md; do
  cp "$expected" saved
  echo "stale $expected" >> "$expected"
  status=0
  bash run.sh combine > difference 2>&1 || status=$?
  [[ $status == 1 ]] || { echo "Missing drift rejection for $expected" >&2; exit 1; }
  grep -F -- "--- $expected" difference
  grep -Fx -- "-stale $expected" difference
  mv saved "$expected"
done
bash run.sh combine
echo stale >> reports/even/part-0.json
status=0
bash run.sh combine > difference 2>&1 || status=$?
[[ $status == 1 ]] || { echo "Expected changed partition refusal" >&2; exit 1; }
grep -F -- '--- ../../docs/tool-comparison.md' difference
grep -Fx -- '+stale' difference
echo "Both measured halves, mismatched pins and drift passed"
