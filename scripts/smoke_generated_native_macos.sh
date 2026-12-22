#!/usr/bin/env bash
# Generates a native Amber app, builds it with `make setup macos`, launches
# bin/<app>, and passes only when the app's window appears on screen within
# the deadline, and exits 0 on SIGTERM. macOS only; needs the command-line
# tools (clang, swiftc), Minecart and crystal-alpha on PATH, the compiler the
# generated Makefile names.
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
command -v crystal-alpha >/dev/null 2>&1 || { echo "crystal-alpha is required for the native smoke" >&2; exit 1; }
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

# An empty compiler cache, so every macro program the app needs (the ECR helper)
# is built and linked here as on a developer's first build.
export CRYSTAL_CACHE_DIR="$smoke_root/crystal-cache"
mkdir "$CRYSTAL_CACHE_DIR"

"$cli_path" new "$app_path" --type native --skip-agent-setup
test -s "$app_path/shard.lock"

(cd "$app_path" && crystal-alpha tool format --check src config spec)
# A fresh clone has no bin/ (git ignores it), and setup runs again after a build.
rm -rf "$app_path/bin"
(cd "$app_path" && make setup macos && make setup macos)
test -x "$app_path/bin/$app_name"
# The binary runs on the Makefile's oldest supported macOS, not only the build host's.
expected_macos="$(awk -F ':= ' '/^MACOS_MIN :=/ { print $2; exit }' "$app_path/Makefile")"
minimum_macos="$(vtool -show-build "$app_path/bin/$app_name" | awk '/minos/ { print $2; exit }')"
[[ -n "$expected_macos" && "$minimum_macos" == "$expected_macos" ]] \
  || { echo "bin/$app_name targets macOS $minimum_macos, expected $expected_macos (MACOS_MIN)" >&2; exit 1; }
echo "bin/$app_name targets macOS $minimum_macos"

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
