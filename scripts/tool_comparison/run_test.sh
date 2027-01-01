#!/usr/bin/env bash
# Exercise the real shell orchestration with small stand-ins for the three builds.
set -euo pipefail
folder=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/scripts/tool_comparison" "$work/docs"
cd "$work/scripts/tool_comparison"
cp "$folder/run.sh" .
shasum -a 256 run.sh > SHA256SUMS
cat > tools.sh <<'STUB'
install_comparison_tools() { target=$TEST_TARGET; }
crystal-alpha() {
  case "$1" in
    tool|spec) return 0 ;;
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
    echo "$1/$2" > "$3/part-$1.json"
    [[ "$1" != "${FAIL_WORKER:-}" ]] ;;
  collect)
    output=$1
    shift 2
    cat "$@" > "$output/results.json" ;;
  render) cp "$1" "$2" ;;
esac
STUB
export TEST_TARGET=darwin-arm64
bash run.sh renew
[[ $(cat results.json) == $'0/2\n1/2' ]] || exit 1
bash run.sh check
export TEST_TARGET=linux-x86_64
bash run.sh renew
[[ $(cat results.json) == $'0/4\n1/4\n2/4\n3/4' ]] || exit 1
bash run.sh check
status=0
FAIL_WORKER=2 bash run.sh renew || status=$?
[[ $status == 1 ]] || { echo "Expected refusal, got $status" >&2; exit 1; }
echo stale >> ../../docs/tool-comparison.md
status=0
bash run.sh check > difference || status=$?
[[ $status == 1 ]] || { echo "Expected refusal, got $status" >&2; exit 1; }
grep -Fx -- '-stale' difference
echo "Both worker counts, worker failure and page drift passed"
