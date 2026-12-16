module AmberCLI::Generators
  # Chooses the version a new migration file starts with: a 14-digit timestamp
  # (`YYYYMMDDHHMMSS`), the format Micrate documents and `micrate scaffold`
  # writes.
  #
  # The version is the second `generated_at` names, unless a migration already in
  # `migrations_directory` names that second or a later one (two migrations
  # generated in the same second). Then it is the second after the latest
  # one, so versions stay unique and run in the order they were generated.
  # Existing files may carry a 14-digit version or a 17-digit one with
  # milliseconds, which earlier amber_cli releases wrote; both are read by
  # the second they name.
  #
  # ```
  # AmberCLI::Generators::ChooseNextMigrationVersion.new("db/migrations", Time.utc).perform # => "20261216093000"
  # ```
  class ChooseNextMigrationVersion
    VERSION_FORMAT = "%Y%m%d%H%M%S"

    # The latest second a 14-digit version can name: 99991231235959.
    LATEST_SECOND_A_VERSION_CAN_NAME = Time.utc(9999, 12, 31, 23, 59, 59)

    # Raised when a migration already names the latest second a 14-digit
    # version can name, so no later version exists for a new one.
    class NoLaterVersionError < Exception
      def initialize(file_name_of_latest_migration : String)
        super("No 14-digit migration version is later than 99991231235959, which " \
              "#{file_name_of_latest_migration} already names. Rename that migration to the " \
              "second it was written, then generate again")
      end
    end

    # The 14 digits naming a second, then three digits of milliseconds when
    # the version has 17 digits, then the underscore before the name.
    VERSION_IN_FILE_NAME = /\A(\d{14})(?:\d{3})?_/

    getter migrations_directory : String
    getter generated_at : Time

    def initialize(@migrations_directory : String, @generated_at : Time)
    end

    # Raises `NoLaterVersionError` when a migration already names
    # 99991231235959 (or a 17-digit version in that second).
    def perform : String
      second_of_time = generated_at.to_utc.at_beginning_of_second
      latest = latest_migration_already_taken
      return second_of_time.to_s(VERSION_FORMAT) unless latest

      latest_second, file_name_of_latest_migration = latest
      return second_of_time.to_s(VERSION_FORMAT) if latest_second < second_of_time
      raise NoLaterVersionError.new(file_name_of_latest_migration) if latest_second >= LATEST_SECOND_A_VERSION_CAN_NAME

      (latest_second + 1.second).to_s(VERSION_FORMAT)
    end

    # The latest second a migration file in the directory names, with that
    # file's name, or nil when it holds none. A name whose digits are not a
    # real date and time is not a timestamp version and is passed over
    # (`Time.parse_utc` raises `Time::Format::Error` or `ArgumentError`).
    private def latest_migration_already_taken : {Time, String}?
      list_of_seconds_and_file_names = Dir.glob(Path[migrations_directory, "*.sql"]).compact_map do |path|
        file_name = File.basename(path)
        if second = second_in_file_name(file_name)
          {second, file_name}
        end
      end
      list_of_seconds_and_file_names.max_by?(&.first)
    end

    private def second_in_file_name(file_name : String) : Time?
      match = VERSION_IN_FILE_NAME.match(file_name)
      return nil unless match

      Time.parse_utc(match[1], VERSION_FORMAT)
    rescue Time::Format::Error | ArgumentError
      nil
    end
  end
end
