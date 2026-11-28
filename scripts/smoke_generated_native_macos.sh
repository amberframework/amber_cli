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
# owned by the process named in the first argument. Compiled once, so each
# check takes milliseconds.
window_lister_source="$smoke_root/window_id.swift"
window_lister="$smoke_root/window_id"
cat > "$window_lister_source" <<'SWIFT'
import CoreGraphics
let owner = CommandLine.arguments[1]
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where (window[kCGWindowOwnerName as String] as? String) == owner && (window[kCGWindowLayer as String] as? Int) == 0 {
  print(window[kCGWindowNumber as String]!)
  break
}
SWIFT
xcrun swiftc -O "$window_lister_source" -o "$window_lister"

(cd "$app_path" && exec "./bin/$app_name") &
app_pid=$!

window_id=""
deadline=$((SECONDS + window_deadline_seconds))
while (( SECONDS < deadline )); do
  if ! kill -0 "$app_pid" 2>/dev/null; then
    wait "$app_pid" || true
    app_pid=""
    echo "bin/$app_name exited before its window appeared" >&2
    exit 1
  fi
  window_id="$("$window_lister" "$app_name" || true)"
  [[ -n "$window_id" ]] && break
  sleep 1
done

if [[ -z "$window_id" ]]; then
  echo "bin/$app_name opened no window within ${window_deadline_seconds}s" >&2
  exit 1
fi
echo "bin/$app_name opened window $window_id"

# SIGTERM stops the app's event loop; it must run its shutdown and exit 0.
kill -TERM "$app_pid"
quit_deadline=$((SECONDS + 15))
while kill -0 "$app_pid" 2>/dev/null && (( SECONDS < quit_deadline )); do
  sleep 1
done
if kill -0 "$app_pid" 2>/dev/null; then
  echo "bin/$app_name did not exit within 15s of SIGTERM" >&2
  exit 1
fi
exit_status=0
wait "$app_pid" || exit_status=$?
app_pid=""
if [[ "$exit_status" -ne 0 ]]; then
  echo "bin/$app_name exited with status $exit_status after SIGTERM" >&2
  exit 1
fi
echo "bin/$app_name exited 0 after SIGTERM"
