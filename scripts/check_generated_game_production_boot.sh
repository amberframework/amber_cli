#!/usr/bin/env bash
# Boots a generated game's relay in production the way its deploy does, and
# proves it refuses to start without the secret.
#
# 1. The installed kit's lib/amber_game_kit/tooling/deploy.rb must still write
#    AMBER_SERVER_SECRET_KEY_BASE into <srv_dir>/app.env, and the game's unit,
#    deploy/<unit>, must read exactly that file with EnvironmentFile=.
# 2. The app.env is built from deploy.rb's own printf line (its keys, the
#    config/deploy.json plain_port, a fresh `openssl rand -hex 32` secret).
# 3. The relay starts under `env -i` with only the app.env lines and the unit's
#    Environment= lines, in relay/ (the release directory the unit's
#    WorkingDirectory= names), and must log "Server started in production."
#    and answer 200 at <base_path>health within the wait.
# 4. Started again without AMBER_SERVER_SECRET_KEY_BASE, it must exit 1 within
#    the wait and log "secret_key_base is not set".
#
# usage: scripts/check_generated_game_production_boot.sh GAME_DIR [RELAY_BINARY] [PORT]
# RELAY_BINARY defaults to GAME_DIR/relay/bin/relay (what tooling/first_run.rb
# builds); PORT defaults to config/deploy.json plain_port. Logs go to
# GAME_DIR/build/production_boot/.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 3 ]]; then
  echo "usage: $0 GAME_DIR [RELAY_BINARY] [PORT]" >&2
  exit 64
fi

game_dir="$(cd "$1" && pwd)"
relay_binary="${2:-$game_dir/relay/bin/relay}"
if [[ -e "$relay_binary" ]]; then relay_binary="$(cd "$(dirname "$relay_binary")" && pwd)/$(basename "$relay_binary")"; fi
wait_seconds=60
evidence="$game_dir/build/production_boot"
mkdir -p "$evidence"

fail() {
  echo "FAIL  $1" >&2
  exit 1
}

deploy_value() {
  /usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0])).fetch(ARGV[1])' "$game_dir/config/deploy.json" "$1"
}

srv_dir="$(deploy_value srv_dir)"
unit_name="$(deploy_value unit)"
base_path="$(deploy_value base_path)"
port="${3:-$(deploy_value plain_port)}"
unit_file="$game_dir/deploy/$unit_name"
deploy_rb="$game_dir/lib/amber_game_kit/tooling/deploy.rb"

[[ -x "$relay_binary" ]] || fail "no relay binary at $relay_binary (run tooling/first_run.rb --build-only first)"
[[ -f "$unit_file" ]] || fail "config/deploy.json names the unit $unit_name, and deploy/$unit_name is missing"
[[ -f "$deploy_rb" ]] || fail "no installed kit deploy.rb at $deploy_rb (run minecart install --frozen first)"

# 1. deploy.rb writes the secret to the file the unit reads.
printf_line="$(grep -E "^ *printf 'AMBER_ENV=production.*> #\{srv\}/app\.env$" "$deploy_rb" || true)"
[[ -n "$printf_line" ]] || fail "deploy.rb has no printf line writing #{srv}/app.env"
grep -qF 'AMBER_SERVER_SECRET_KEY_BASE=%s' <<<"$printf_line" ||
  fail "deploy.rb's app.env line does not write AMBER_SERVER_SECRET_KEY_BASE"
echo "PASS  deploy.rb writes AMBER_SERVER_SECRET_KEY_BASE to #{srv}/app.env:"
echo "      $(sed -E 's/^ +//' <<<"$printf_line")"
environment_files="$(grep -E '^EnvironmentFile=' "$unit_file" || true)"
[[ "$environment_files" == "EnvironmentFile=$srv_dir/app.env" ]] ||
  fail "deploy/$unit_name must read exactly EnvironmentFile=$srv_dir/app.env (config/deploy.json srv_dir); it has: ${environment_files:-none}"
echo "PASS  deploy/$unit_name reads EnvironmentFile=$srv_dir/app.env"

# 2. app.env exactly as deploy.rb writes it on a host.
secret="$(openssl rand -hex 32)"
/usr/bin/ruby -e '
  format = ARGV[0][/printf \x27([^\x27]*)\x27/, 1] or abort("cannot read the printf format")
  print format.gsub("\#{port}", ARGV[1]).sub("%s", ARGV[2]).gsub("\\\\n", "\n").gsub("\\n", "\n")
' "$printf_line" "$port" "$secret" >"$evidence/app.env"
grep -qx "AMBER_SERVER_SECRET_KEY_BASE=$secret" "$evidence/app.env" || fail "the built app.env carries no secret"
grep -qx "AMBER_SERVER_PORT=$port" "$evidence/app.env" || fail "the built app.env carries no port"
echo "PASS  app.env keys: $(cut -d= -f1 "$evidence/app.env" | tr '\n' ' ')"

list_of_app_env=()
while IFS= read -r line; do [[ -n "$line" ]] && list_of_app_env+=("$line"); done <"$evidence/app.env"
list_of_unit_env=()
while IFS= read -r line; do list_of_unit_env+=("${line#Environment=}"); done < <(grep -E '^Environment=' "$unit_file" || true)
echo "      unit Environment= lines: ${list_of_unit_env[*]:-none}"

relay_pid=""
stop_relay() {
  [[ -n "$relay_pid" ]] || return 0
  kill -TERM "$relay_pid" 2>/dev/null || true
  for _ in $(seq 1 10); do kill -0 "$relay_pid" 2>/dev/null || break; sleep 1; done
  kill -KILL "$relay_pid" 2>/dev/null || true
  wait "$relay_pid" 2>/dev/null || true
  relay_pid=""
}
trap stop_relay EXIT

# Starts the relay in relay/ under `env -i` with only "$@" as its environment.
start_relay() {
  local log="$1"
  shift
  (cd "$game_dir/relay" && exec env -i "$@" "$relay_binary") >"$log" 2>&1 &
  relay_pid=$!
}

# 3. With the secret: started in production and healthy.
health_url="http://127.0.0.1:$port${base_path}health"
if curl -s -o /dev/null "$health_url"; then fail "something already answers at $health_url"; fi
with_secret_log="$evidence/with_secret.log"
start_relay "$with_secret_log" "${list_of_app_env[@]}" ${list_of_unit_env[@]+"${list_of_unit_env[@]}"}
health_code="000"
for _ in $(seq 1 $((wait_seconds * 2))); do
  health_code="$(curl -s -o /dev/null -w '%{http_code}' "$health_url" || true)"
  [[ "$health_code" == 200 ]] && break
  kill -0 "$relay_pid" 2>/dev/null || break
  sleep 0.5
done
if [[ "$health_code" != 200 ]] || ! grep -q "Server started in production." "$with_secret_log"; then
  cat "$with_secret_log"
  fail "with the secret: health answered $health_code within $wait_seconds s; the relay's log is above"
fi
echo "PASS  with the secret: $(grep -m1 -o 'Server started in production\.' "$with_secret_log") GET $health_url -> $health_code"
grep -m3 -E 'limit|listening|Listening' "$with_secret_log" | cut -c1-200 | sed 's/^/      /' || true
stop_relay

# 4. Without the secret: refuses to start.
list_of_env_without_secret=()
for line in "${list_of_app_env[@]}"; do
  [[ "$line" == AMBER_SERVER_SECRET_KEY_BASE=* ]] || list_of_env_without_secret+=("$line")
done
without_secret_log="$evidence/without_secret.log"
start_relay "$without_secret_log" "${list_of_env_without_secret[@]}" ${list_of_unit_env[@]+"${list_of_unit_env[@]}"}
exit_status=""
for _ in $(seq 1 $((wait_seconds * 2))); do
  if ! kill -0 "$relay_pid" 2>/dev/null; then
    exit_status=0
    wait "$relay_pid" || exit_status=$?
    relay_pid=""
    break
  fi
  sleep 0.5
done
if [[ "$exit_status" != 1 ]] || ! grep -q "secret_key_base is not set" "$without_secret_log"; then
  cat "$without_secret_log"
  fail "without the secret: expected exit 1 and 'secret_key_base is not set' within $wait_seconds s, got exit ${exit_status:-none (still running)}; the relay's log is above"
fi
echo "PASS  without the secret: exit 1, $(grep -m1 -o '[a-z_.]*secret_key_base is not set' "$without_secret_log")"
