#!/usr/bin/env bash
# Generates a native Amber app, builds it with `make setup macos`, launches
# bin/<app>, and passes only when the app's window appears on screen within
# the deadline. macOS only; needs the command-line tools (clang, swiftc),
# Minecart and crystal-alpha (or crystal) on PATH.
#
#   scripts/smoke_generated_native_macos.sh /path/to/amber
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 /path/to/amber" >&2
  exit 64
fi

cli_path="$1"
if [[ "$cli_path" != /* ]]; then
  cli_path="$(cd "$(dirname "$cli_path")" && pwd)/$(basename "$cli_path")"
fi
command -v minecart >/dev/null 2>&1 || { echo "Minecart is required for the native smoke" >&2; exit 1; }
if command -v crystal-alpha >/dev/null 2>&1; then
  crystal_command="crystal-alpha"
else
  crystal_command="crystal"
fi
window_deadline_seconds="${NATIVE_SMOKE_WINDOW_DEADLINE:-60}"

smoke_root="$(mktemp -d "${TMPDIR:-/tmp}/amber-v2-native-smoke.XXXXXX")"
app_name="native_smoke"
app_path="$smoke_root/$app_name"
app_pid=""

cleanup() {
  if [[ -n "$app_pid" ]] && kill -0 "$app_pid" 2>/dev/null; then
    kill "$app_pid" 2>/dev/null || true
    wait "$app_pid" 2>/dev/null || true
  fi
  rm -rf "$smoke_root"
}
trap cleanup EXIT

"$cli_path" new "$app_path" --type native --skip-agent-setup
test -s "$app_path/shard.lock"

(cd "$app_path" && "$crystal_command" tool format --check src config spec)
(cd "$app_path" && make setup macos CRYSTAL="$crystal_command")
test -x "$app_path/bin/$app_name"

# Prints the window number of the first on-screen, normal-level window
# owned by the process named in the first argument.
window_lister="$smoke_root/window_id.swift"
cat > "$window_lister" <<'SWIFT'
import CoreGraphics
let owner = CommandLine.arguments[1]
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where (window[kCGWindowOwnerName as String] as? String) == owner && (window[kCGWindowLayer as String] as? Int) == 0 {
  print(window[kCGWindowNumber as String]!)
  break
}
SWIFT

(cd "$app_path" && exec "./bin/$app_name") &
app_pid=$!

window_id=""
for _ in $(seq 1 "$window_deadline_seconds"); do
  if ! kill -0 "$app_pid" 2>/dev/null; then
    wait "$app_pid" || true
    echo "bin/$app_name exited before its window appeared" >&2
    exit 1
  fi
  window_id="$(xcrun swift "$window_lister" "$app_name" 2>/dev/null || true)"
  [[ -n "$window_id" ]] && break
  sleep 1
done

if [[ -z "$window_id" ]]; then
  echo "bin/$app_name opened no window within ${window_deadline_seconds}s" >&2
  exit 1
fi
echo "bin/$app_name opened window $window_id"
