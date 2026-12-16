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

    # The 14 digits naming a second, then three digits of milliseconds when
    # the version has 17 digits, then the underscore before the name.
    VERSION_IN_FILE_NAME = /\A(\d{14})(?:\d{3})?_/

    getter migrations_directory : String
    getter generated_at : Time

    def initialize(@migrations_directory : String, @generated_at : Time)
    end

    def perform : String
      second_of_time = generated_at.to_utc.at_beginning_of_second
      latest_second = latest_second_already_taken

      if latest_second && latest_second >= second_of_time
        (latest_second + 1.second).to_s(VERSION_FORMAT)
      else
        second_of_time.to_s(VERSION_FORMAT)
      end
    end

    # The latest second a migration file in the directory names, or nil when
    # it holds none. A name whose digits are not a real date and time is not
    # a timestamp version and is passed over (`Time.parse_utc` raises
    # `Time::Format::Error` or `ArgumentError` for it).
    private def latest_second_already_taken : Time?
      list_of_seconds = Dir.glob(Path[migrations_directory, "*.sql"]).compact_map do |path|
        second_in_file_name(File.basename(path))
      end
      list_of_seconds.max?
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
