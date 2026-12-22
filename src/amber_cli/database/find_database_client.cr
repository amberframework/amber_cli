module AmberCLI::Database
  # Raised when the client program for an application's database cannot be
  # found. The message names every place that was searched and how to
  # install the program.
  class DatabaseClientNotFoundError < Exception
  end

  # Finds the command-line client `amber database connect` runs for a
  # database type: `psql` for `"pg"`, `mysql` for `"mysql"`, `sqlite3` for
  # `"sqlite"`.
  #
  # Each client is looked up on *search_path* (a `PATH`-style list; empty
  # when `PATH` is unset). `psql`
  # is then looked for in Homebrew's libpq keg, `<homebrew_prefix>/opt/libpq/bin`,
  # because Homebrew keeps libpq keg-only, off `PATH`. The caller reads
  # `PATH` and `HOMEBREW_PREFIX` from the environment and passes them in.
  #
  # ```
  # AmberCLI::Database::FindDatabaseClient.new("pg", ENV["PATH"]? || "", "/opt/homebrew").perform
  # # => "/opt/homebrew/opt/libpq/bin/psql"
  # ```
  class FindDatabaseClient
    # Homebrew's prefix when `HOMEBREW_PREFIX` is not set.
    {% if flag?(:darwin) && flag?(:aarch64) %}
      DEFAULT_HOMEBREW_PREFIX = "/opt/homebrew"
    {% elsif flag?(:darwin) %}
      DEFAULT_HOMEBREW_PREFIX = "/usr/local"
    {% else %}
      DEFAULT_HOMEBREW_PREFIX = "/home/linuxbrew/.linuxbrew"
    {% end %}

    getter database_type : String
    getter search_path : String
    getter homebrew_prefix : String

    def initialize(@database_type : String, @search_path : String, @homebrew_prefix : String = DEFAULT_HOMEBREW_PREFIX)
    end

    # The absolute path of the client to run. Raises
    # `DatabaseClientNotFoundError` when it is in none of the places
    # searched, and `ArgumentError` for a database type with no client.
    def perform : String
      case database_type
      when "pg"
        on_search_path("psql") || in_libpq_keg || raise DatabaseClientNotFoundError.new(
          "psql not found: looked on PATH and in #{libpq_keg_bin}. " \
          "Install it with `brew install libpq`, or add the folder that holds psql to PATH.")
      when "mysql"
        on_search_path("mysql") || raise DatabaseClientNotFoundError.new(
          "mysql not found on PATH. Install a MySQL client and add the folder that holds mysql to PATH.")
      when "sqlite"
        on_search_path("sqlite3") || raise DatabaseClientNotFoundError.new(
          "sqlite3 not found on PATH. Install it with `brew install sqlite` or your system's sqlite3 package.")
      else
        raise ArgumentError.new("No database client for database type #{database_type.inspect}")
      end
    end

    private def on_search_path(program : String) : String?
      return nil if search_path.empty?

      Process.find_executable(program, search_path)
    end

    private def in_libpq_keg : String?
      candidate = File.join(libpq_keg_bin, "psql")
      File::Info.executable?(candidate) && File.file?(candidate) ? candidate : nil
    end

    private def libpq_keg_bin : String
      File.join(homebrew_prefix, "opt", "libpq", "bin")
    end
  end
end
