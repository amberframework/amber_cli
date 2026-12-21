#!/usr/bin/env bash
# Checks that the app `amber new` generates links no regex engine and runs on
# the system's C SQLite library, and that one changed line opts in to Grant's engine.
#
# 1. scripts/linkage/regex_control.cr links PCRE2, which proves the check can fail.
# 2. `amber new linkage_probe -d sqlite` builds into a binary that links no
#    libpcre2 and holds no pcre2_ symbol, links libsqlite3, and its home page
#    answers 200.
# 3. After `amber generate scaffold` adds a Grant model, controller and schema,
#    the rebuilt binary links the same way, `amber database migrate` applies
#    the migration, and the app's specs pass.
# 4. `amber database migrate` and `rollback` work on a new database file and on one
#    that Grant's engine wrote, as Amber CLI 2.0.19 to 2.0.28 did; the existing
#    row stays, and the app serves it. The amber binary itself runs on the C library.
# 5. With the one line in config/database.cr that opts in to Grant's own SQLite
#    engine, the rebuilt binary links no libsqlite3 and holds no sqlite3_ symbol,
#    and the app's specs pass on the same database file.
#
# usage: scripts/check_generated_app_linkage.sh /path/to/amber [OUTPUT_DIR]
# Set CRYSTAL to choose the compiler; crystal-alpha is preferred when present.
# Minecart must be on PATH (scripts/install_pinned_minecart.sh puts it there).
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: $0 /path/to/amber [output-directory]" >&2
  exit 64
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
cli_path="$1"
if [[ "$cli_path" != /* ]]; then
  cli_path="$(cd "$(dirname "$cli_path")" && pwd)/$(basename "$cli_path")"
fi
output_directory="${2:-${TMPDIR:-/tmp}/amber-generated-app-linkage}"
probe_port="${LINKAGE_PROBE_PORT:-39128}"
if [[ -z "${CRYSTAL:-}" ]]; then
  if command -v crystal-alpha >/dev/null 2>&1; then CRYSTAL=crystal-alpha; else CRYSTAL=crystal; fi
fi
command -v minecart >/dev/null 2>&1 || { echo "Minecart is required to generate the app" >&2; exit 1; }

rm -rf "$output_directory"
mkdir -p "$output_directory"
# The script changes into the app, so keep the output directory absolute.
output_directory="$(cd "$output_directory" && pwd)"
app_path="$output_directory/linkage_probe"
server_pid=""

cleanup() {
  if [[ -n "$server_pid" ]] && kill -0 "$server_pid" 2>/dev/null; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
}
trap cleanup EXIT

list_libraries() {
  if [[ "$(uname -s)" == "Darwin" ]]; then
    otool -L "$1" | tail -n +2 | awk '{print $1}'
  else
    ldd "$1" | awk '{print $1}'
  fi
}

count_pcre2_libraries() {
  list_libraries "$1" | grep -c pcre2 || true
}

count_pcre2_symbols() {
  nm "$1" 2>/dev/null | grep -c pcre2_ || true
}

count_sqlite_libraries() {
  list_libraries "$1" | grep -c libsqlite3 || true
}

# Plain nm, as for PCRE2: a statically linked libsqlite3 defines its symbols.
count_sqlite_symbols() {
  nm "$1" 2>/dev/null | grep -c ' _\{0,1\}sqlite3_' || true
}

status=0

# Fails the run unless the binary loads the system's C SQLite library.
check_binary_links_sqlite_library() {
  local label="$1" binary="$2"
  local library_count
  library_count="$(count_sqlite_libraries "$binary")"
  if [[ "$library_count" -eq 0 ]]; then
    echo "FAIL: $label links no libsqlite3; a new SQLite app runs on the C library"
    status=1
  else
    echo "ok: $label links $(list_libraries "$binary" | grep libsqlite3)"
  fi
}

# Fails the run when the binary reaches the C SQLite library.
check_binary_is_sqlite_library_free() {
  local label="$1" binary="$2"
  local library_count symbol_count
  library_count="$(count_sqlite_libraries "$binary")"
  symbol_count="$(count_sqlite_symbols "$binary")"
  if [[ "$library_count" -ne 0 || "$symbol_count" -ne 0 ]]; then
    echo "FAIL: $label reaches the C SQLite library ($library_count libraries, $symbol_count sqlite3_ symbols)"
    status=1
  else
    echo "ok: $label links no libsqlite3 and holds no sqlite3_ symbol"
  fi
}

# Fails the run when the binary reaches PCRE2, and prints what it links.
check_binary_is_pcre2_free() {
  local label="$1" binary="$2"
  echo "$label links:"
  list_libraries "$binary" | sed 's/^/  /'
  local library_count symbol_count
  library_count="$(count_pcre2_libraries "$binary")"
  symbol_count="$(count_pcre2_symbols "$binary")"
  if [[ "$library_count" -ne 0 || "$symbol_count" -ne 0 ]]; then
    echo "FAIL: $label reaches PCRE2 ($library_count libraries, $symbol_count pcre2_ symbols)"
    status=1
  else
    echo "ok: $label links no PCRE2 and holds no pcre2_ symbol"
  fi
}

"$CRYSTAL" --version | head -1

# crystal-alpha runs Regex on Mica unless asked for PCRE2.
"$CRYSTAL" build -Duse_pcre2 "$script_dir/linkage/regex_control.cr" -o "$output_directory/regex_control"
control_library_count="$(count_pcre2_libraries "$output_directory/regex_control")"
control_symbol_count="$(count_pcre2_symbols "$output_directory/regex_control")"
if [[ "$control_library_count" -eq 0 && "$control_symbol_count" -eq 0 ]]; then
  echo "FAIL: regex_control shows no PCRE2, so this check cannot see it"
  status=1
else
  echo "ok: regex_control reaches PCRE2 ($control_library_count libraries, $control_symbol_count pcre2_ symbols), so the check can fail"
fi

(cd "$output_directory" && "$cli_path" new linkage_probe -d sqlite -y --skip-agent-setup)
cd "$app_path"

mkdir -p bin
"$CRYSTAL" build src/linkage_probe.cr -o bin/linkage_probe
check_binary_is_pcre2_free "default app" bin/linkage_probe
check_binary_links_sqlite_library "default app" bin/linkage_probe

AMBER_ENV=development AMBER_SERVER_PORT="$probe_port" bin/linkage_probe > "$output_directory/server.log" 2>&1 &
server_pid=$!
home_status="000"
for _ in $(seq 1 50); do
  home_status="$(curl --silent --output /dev/null --max-time 1 --write-out '%{http_code}' "http://127.0.0.1:$probe_port/" || true)"
  [[ "$home_status" == "200" ]] && break
  sleep 0.2
done
if [[ "$home_status" == "200" ]]; then
  echo "ok: the default app answers GET / with 200"
else
  echo "FAIL: the default app answered GET / with $home_status"
  tail -20 "$output_directory/server.log"
  status=1
fi
cleanup
server_pid=""

"$cli_path" generate scaffold Pet name:string:required species:string:required adopted:bool
"$CRYSTAL" build src/linkage_probe.cr -o bin/linkage_probe_scaffold
check_binary_is_pcre2_free "scaffolded app" bin/linkage_probe_scaffold
check_binary_links_sqlite_library "scaffolded app" bin/linkage_probe_scaffold
AMBER_ENV=test "$cli_path" database migrate
# The C sqlite3 tool must read the migrated file as sound.
sqlite_tool="$(command -v sqlite3 || true)"
if [[ -n "$sqlite_tool" ]]; then
  # -readonly keeps the tool from creating an empty database when the file is missing.
  if [[ ! -s db/linkage_probe_test.db ]]; then
    integrity="no database file at db/linkage_probe_test.db"
  elif ! integrity="$("$sqlite_tool" -readonly db/linkage_probe_test.db "PRAGMA integrity_check" 2>&1)"; then
    integrity="sqlite3 failed: $integrity"
  fi
  if [[ "$integrity" == "ok" ]]; then
    echo "ok: $sqlite_tool reports integrity_check ok for the migrated test database"
  else
    echo "FAIL: $sqlite_tool reports integrity_check: $integrity"
    status=1
  fi
else
  echo "FAIL: no sqlite3 tool to check the migrated database"
  status=1
fi
AMBER_ENV=test "$CRYSTAL" spec

# Fails the run unless *actual* equals *expected*.
check_equal() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok: $label: $actual"
  else
    echo "FAIL: $label: expected '$expected', got '$actual'"
    status=1
  fi
}

# Runs SQL with the C sqlite3 tool, which only reads the file.
query() { "$sqlite_tool" -readonly "$1" "$2"; }

echo "amber links:"
list_libraries "$cli_path" 2>/dev/null | sed 's/^/  /' || true
if ! nm "$cli_path" | grep ' _\{0,1\}sqlite3_open' >/dev/null; then
  echo "FAIL: amber does not reach the C SQLite library"
  status=1
fi
if nm "$cli_path" | grep -F 'Grant::SQLiteEngine::Pager' >/dev/null; then
  echo "FAIL: amber holds Grant's own SQLite engine"
  status=1
fi

tables="SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'pets'"
nickname="SELECT count(*) FROM pragma_table_info('pets') WHERE name = 'nickname'"

DATABASE_URL="sqlite3:./db/new_app.db" "$cli_path" database migrate
check_equal "new database, pets table after migrate" 1 "$(query db/new_app.db "$tables")"
DATABASE_URL="sqlite3:./db/new_app.db" "$cli_path" database rollback
check_equal "new database, pets table after rollback" 0 "$(query db/new_app.db "$tables")"

"$CRYSTAL" run "$script_dir/linkage/migrate_on_grant_engine.cr" -- "sqlite3:./db/existing_app.db"
cat > db/migrations/20990101000000_add_nickname_to_pets.sql <<'SQL'
-- +micrate Up
ALTER TABLE pets ADD COLUMN nickname TEXT;
UPDATE pets SET nickname = 'Rubes';

-- +micrate Down
ALTER TABLE pets DROP COLUMN nickname;
SQL
DATABASE_URL="sqlite3:./db/existing_app.db" "$cli_path" database migrate
check_equal "existing database, new column after migrate" "Ruby|Rubes" "$(query db/existing_app.db "SELECT name, nickname FROM pets")"
DATABASE_URL="sqlite3:./db/existing_app.db" "$cli_path" database rollback
check_equal "existing database, new column after rollback" 0 "$(query db/existing_app.db "$nickname")"
check_equal "existing database, row after rollback" "Ruby|Dog" "$(query db/existing_app.db "SELECT name, species FROM pets")"
check_equal "existing database, integrity_check" ok "$(query db/existing_app.db "PRAGMA integrity_check")"
check_equal "existing database, foreign_key_check" "" "$(query db/existing_app.db "PRAGMA foreign_key_check")"
rm db/migrations/20990101000000_add_nickname_to_pets.sql

DATABASE_URL="sqlite3:./db/existing_app.db" AMBER_ENV=development AMBER_SERVER_PORT="$probe_port" \
  bin/linkage_probe_scaffold > "$output_directory/existing.log" 2>&1 &
server_pid=$!
served_rows=0
for _ in $(seq 1 50); do
  served_rows="$(curl --silent --max-time 1 "http://127.0.0.1:$probe_port/pets" | grep -c Ruby || true)"
  [[ "$served_rows" -gt 0 ]] && break
  sleep 0.2
done
cleanup
server_pid=""
if [[ "$served_rows" -gt 0 ]]; then
  echo "ok: the app serves the existing row"
else
  echo "FAIL: the app does not serve the existing row"
  tail -20 "$output_directory/existing.log"
  status=1
fi

sed -i.bak 's#^require "grant/adapter/sqlite"$#require "grant/adapter/sqlite/grant_engine"#' config/database.cr
rm -f config/database.cr.bak
grep -Fx 'require "grant/adapter/sqlite/grant_engine"' config/database.cr
"$CRYSTAL" build src/linkage_probe.cr -o bin/linkage_probe_grant_engine
check_binary_is_sqlite_library_free "app opted in to Grant's engine" bin/linkage_probe_grant_engine
AMBER_ENV=test "$CRYSTAL" spec

exit $status
