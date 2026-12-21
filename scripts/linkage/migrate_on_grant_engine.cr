# Migrates and writes a SQLite file as `amber database migrate` did in Amber CLI
# 2.0.19 to 2.0.28: Grant's migration tasks on Grant's own SQLite engine.
# scripts/check_generated_app_linkage.sh runs it in a generated app to make the
# database of an existing app.
#
# usage: crystal run migrate_on_grant_engine.cr -- DATABASE_URL
require "grant"
require "grant/adapter/sqlite/grant_engine"

database_url = ARGV[0]
raise "this program must run on Grant's engine" unless Grant.settings.sqlite_engine == :grant

Grant::Tasks::Database.new(
  database_url, "development",
  migrations: [] of Grant::Schema::MigrationEntry,
  migration_paths: ["./db/migrations"],
  tracking: Grant::Schema::Tracking::Micrate,
  output: STDOUT).migrate
DB.open(database_url) do |database|
  database.exec "INSERT INTO pets (name, species, adopted) VALUES (?, ?, ?)", "Ruby", "Dog", true
end
