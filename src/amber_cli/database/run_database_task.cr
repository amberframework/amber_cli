require "grant"
# The same drivers a generated application uses: Grant's PostgreSQL driver
# and crystal-mysql, both on Beryl TLS 1.3 (no OpenSSL), and Grant's own
# SQLite engine, which `amber new -d sqlite` apps run on, so the CLI links no
# C SQLite library. The engine reads and writes the same database files as
# the C library, so an app switched back to it keeps its database.
require "grant/adapter/pg"
require "grant/adapter/mysql"
require "grant/adapter/sqlite/grant_engine"

module AmberCLI::Database
  # Raised for an action `amber database` does not know.
  class UnknownDatabaseActionError < Exception
    def initialize(action : String)
      super("Unknown command: #{action}")
    end
  end

  # Runs one `amber database` action against an application's database on
  # `Grant::Tasks::Database`.
  #
  # Versions are kept in Micrate's `micrate_db_version` table
  # (`Grant::Schema::Tracking::Micrate`), so a database Micrate migrated keeps
  # its history, and every `db/migrations/*.sql` file with `-- +micrate Up` and
  # `-- +micrate Down` sections runs unchanged.
  #
  # ```
  # AmberCLI::Database::RunDatabaseTask.new("migrate", "sqlite3:./db/blog_development.db", "development").perform
  # ```
  class RunDatabaseTask
    LIST_OF_ACTIONS = %w[create drop migrate rollback redo status version]

    STATUS_HEADER    = "Applied At                  Migration"
    STATUS_SEPARATOR = "======================================="

    # Versions of 14 digits (`YYYYMMDDHHMMSS`).
    FOURTEEN_DIGIT_VERSIONS = 10_000_000_000_000_i64..99_999_999_999_999_i64

    getter action : String
    getter database_url : String
    getter environment : String
    getter migrations_directory : String

    @database_tasks : Grant::Tasks::Database?

    def initialize(@action : String, @database_url : String, @environment : String,
                   @migrations_directory : String = "./db/migrations", @output : IO = STDOUT)
    end

    # A version written with milliseconds, so a 14-digit version
    # (`YYYYMMDDHHMMSS`) and a 17-digit one (`YYYYMMDDHHMMSSmmm`, which
    # earlier amber_cli releases wrote) compare by the moment they name.
    # Every other value keeps its value, so the status table lists whatever
    # the history table holds instead of refusing to print.
    #
    # ```
    # RunDatabaseTask.version_with_milliseconds(20220906195432_i64)    # => 20220906195432000
    # RunDatabaseTask.version_with_milliseconds(20220907021800909_i64) # => 20220907021800909
    # ```
    #
    # Versions are `Int64`, not unsigned, because Grant's
    # `MigrationStatus#version` and Micrate's `version_id` column (a signed
    # `BIGINT`) are. The range below holds no negative value, so a negative
    # version is never read as 14 digits.
    def self.version_with_milliseconds(version : Int64) : Int64
      FOURTEEN_DIGIT_VERSIONS.includes?(version) ? version * 1000 : version
    end

    # True when *action* is one this task runs.
    def self.handles?(action : String) : Bool
      LIST_OF_ACTIONS.includes?(action)
    end

    def perform : Nil
      case @action
      when "create"   then create_database
      when "drop"     then drop_database
      when "migrate"  then migrate_database
      when "rollback" then roll_back_last_migration
      when "redo"     then redo_last_migration
      when "status"   then print_migration_status
      when "version"  then print_current_version
      else                 raise UnknownDatabaseActionError.new(@action)
      end
    end

    # The Grant tasks for this database, built once per action.
    def database_tasks : Grant::Tasks::Database
      @database_tasks ||= Grant::Tasks::Database.new(
        @database_url, @environment,
        migrations: [] of Grant::Schema::MigrationEntry,
        migration_paths: [@migrations_directory],
        tracking: Grant::Schema::Tracking::Micrate,
        output: @output)
    end

    private def create_database : Nil
      if database_tasks.create
        @output.puts "Created database #{database_label}"
      else
        @output.puts "Database #{database_label} already exists"
      end
    end

    # `Grant::Tasks::Database#drop` refuses a protected environment
    # (production) with `Grant::Schema::ProtectedEnvironmentError`.
    private def drop_database : Nil
      if database_tasks.drop
        @output.puts "Dropped database #{database_label}"
      else
        @output.puts "Database #{database_label} does not exist"
      end
    end

    private def migrate_database : Nil
      list_of_versions_run = database_tasks.migrate
      if list_of_versions_run.empty?
        @output.puts "No migrations to run. Current version: #{database_tasks.version}"
      end
    end

    private def roll_back_last_migration : Nil
      list_of_versions_run = database_tasks.rollback(1)
      if list_of_versions_run.empty?
        @output.puts "No migrations to roll back. Current version: #{database_tasks.version}"
      end
    end

    # Rolls the newest migration back and runs it again.
    private def redo_last_migration : Nil
      list_of_versions_run = database_tasks.migration_context.redo(1)
      if list_of_versions_run.empty?
        @output.puts "No migrations to redo. Current version: #{database_tasks.version}"
      end
    end

    # Prints Micrate's status table: when each migration was applied, or
    # `Pending`, in the order of the moments the versions name.
    private def print_migration_status : Nil
      applied_at_by_version = read_applied_timestamps
      file_name_by_version = read_migration_file_names
      list_of_statuses = database_tasks.status.sort_by do |migration_status|
        {RunDatabaseTask.version_with_milliseconds(migration_status.version), migration_status.version}
      end
      @output.puts STATUS_HEADER
      @output.puts STATUS_SEPARATOR
      list_of_statuses.each do |migration_status|
        applied_at = applied_at_by_version[migration_status.version]? || "Applied"
        state = migration_status.applied? ? applied_at : "Pending"
        file_name = file_name_by_version[migration_status.version]? || "#{migration_status.version} #{migration_status.name}"
        @output.puts "%-24s -- %s" % [state, file_name]
      end
    end

    private def print_current_version : Nil
      @output.puts database_tasks.version
    end

    # The `tstamp` of each applied version's newest row in `micrate_db_version`.
    # Rows Grant writes on SQLite have no timestamp; those show as `Applied`.
    private def read_applied_timestamps : Hash(Int64, String)
      applied_at_by_version = {} of Int64 => String
      adapter = database_tasks.adapter
      tracking_table = Grant::Schema::SchemaMigration.new(adapter, Grant::Schema::Tracking::Micrate)
      return applied_at_by_version unless tracking_table.table_exists?

      list_of_seen_versions = Set(Int64).new
      sql = "SELECT version_id, is_applied, tstamp FROM #{Grant::Schema::SchemaMigration::MICRATE_TABLE} ORDER BY id DESC"
      adapter.open(sql) do |database|
        database.query_each(sql) do |result_set|
          version = result_set.read(Int64)
          applied_flag = result_set.read
          applied_at = result_set.read
          next unless list_of_seen_versions.add?(version)
          next unless applied_flag == true || applied_flag == 1
          if timestamp = format_timestamp(applied_at)
            applied_at_by_version[version] = timestamp
          end
        end
      end
      applied_at_by_version
    end

    private def format_timestamp(value) : String?
      if value.is_a?(Time)
        value.to_s("%Y-%m-%d %H:%M:%S %:z")
      elsif value.is_a?(String)
        value.presence
      end
    end

    private def read_migration_file_names : Hash(Int64, String)
      file_name_by_version = {} of Int64 => String
      # A Path pattern, as Grant lists migrations: Dir.glob reads the "\" that
      # File.join puts between parts on Windows as an escape.
      Dir.glob(Path[@migrations_directory, "*.sql"]).each do |path|
        file_name = File.basename(path)
        if version = file_name.split('_', 2).first.to_i64?
          file_name_by_version[version] = file_name
        end
      end
      file_name_by_version
    end

    # The database name or SQLite file, without credentials.
    private def database_label : String
      Grant::Adapter::Registry.redact(@database_url)
    end
  end
end
