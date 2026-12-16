require "yaml"
require "../core/base_command"
require "../helpers/helpers"
require "../helpers/migration"
require "../config"
require "../database/run_database_task"
require "../database/find_database_client"
require "file_utils"

# The `database` command provides database management operations including
# migrations, seeding, and database status checks.
#
# ## Usage
# ```
# amber database [action][options]
# ```
#
# ## Actions
# - `migrate` - Run pending migrations
# - `rollback` - Rollback the last migration
# - `seed` - Run database seeds
# - `status` - Show migration status
# - `create` - Create the database
# - `drop` - Drop the database
#
# ## Examples
# ```
# # Run all pending migrations
# amber database migrate
#
# # Rollback the last migration
# amber database rollback
#
# # Check migration status
# amber database status
# ```
module AmberCLI::Commands
  class DatabaseCommand < AmberCLI::Core::BaseCommand
    Log = ::Log.for("database")

    MIGRATIONS_DIR = "./db/migrations"

    def help_description : String
      <<-EOS
      Performs database migrations and maintenance tasks. Powered by Grant; runs
      Micrate migration files and keeps Micrate migration history.

      Commands:
        drop      drops the database
        create    creates the database
        migrate   migrate the database to the most recent version available
        rollback  roll back the database version by 1
        redo      re-run the latest database migration
        status    dump the migration status for the current database
        version   print the current version of the database
        seed      initialize the database with seed data
      EOS
    end

    def setup_command_options
      option_parser.separator ""
      option_parser.separator "Usage: amber database [COMMAND] [options]"
      option_parser.separator ""
      option_parser.separator "Commands:"
      option_parser.separator "  drop      drops the database"
      option_parser.separator "  create    creates the database"
      option_parser.separator "  migrate   migrate the database to the most recent version"
      option_parser.separator "  rollback  roll back the database version by 1"
      option_parser.separator "  redo      re-run the latest database migration"
      option_parser.separator "  status    dump the migration status for the current database"
      option_parser.separator "  version   print the current version of the database"
      option_parser.separator "  seed      initialize the database with seed data"
      option_parser.separator ""
      option_parser.separator "Examples:"
      option_parser.separator "  amber database create"
      option_parser.separator "  amber database migrate"
      option_parser.separator "  amber database rollback"
    end

    def validate_arguments
      if remaining_arguments.empty?
        # No arguments provided, show help
        puts option_parser
        exit(0)
      end
    end

    def execute
      process_commands(remaining_arguments)
    rescue e : DB::ConnectionRefused
      exit! "Connection unsuccessful: #{database_url}", error: true
    rescue e : Exception
      exit! e.message || "Unknown error", error: true
    end

    private def process_commands(commands)
      commands.each do |command|
        case command
        when "seed"
          run_seed
        when "connect"
          connect_to_database
        else
          unless AmberCLI::Database::RunDatabaseTask.handles?(command)
            error "Unknown command: #{command}"
            puts option_parser
            exit(1)
          end
          AmberCLI::Database::RunDatabaseTask.new(command, database_url, environment, MIGRATIONS_DIR).perform
        end
      end
    end

    private def run_seed : Nil
      result = Amber::CLI::Helpers.run(seed_command, wait: true)
      if result.is_a?(Process::Status) && result.success?
        info "Seeded database"
        return
      end

      message = case result
                when Process::Status
                  if result.normal_exit?
                    "Database seed failed with exit status #{result.exit_code}"
                  else
                    "Database seed failed"
                  end
                when Exception
                  "Database seed failed: #{result.message}"
                else
                  "Database seed failed"
                end
      exit! message, error: true
    end

    # Runs db/seeds.cr with the compiler named by CRYSTAL, or crystal-alpha,
    # or crystal.
    def seed_command : String
      "#{Process.quote(Amber::CLI.crystal_compiler_command)} run db/seeds.cr"
    end

    private def connect_to_database
      Process.exec(command_line_tool, {database_cli_argument})
      exit!
    end

    # The client to run: psql from PATH or Homebrew's libpq keg, mysql or
    # sqlite3 from PATH. Exits with the finder's message when it is missing.
    private def command_line_tool : String
      type = database_type
      exit! "invalid database configuration", error: true unless type.in?("pg", "mysql", "sqlite")

      homebrew_prefix = ENV["HOMEBREW_PREFIX"]?.presence || AmberCLI::Database::FindDatabaseClient::DEFAULT_HOMEBREW_PREFIX
      AmberCLI::Database::FindDatabaseClient.new(type, ENV["PATH"]? || "", homebrew_prefix).perform
    rescue error : AmberCLI::Database::DatabaseClientNotFoundError
      exit! error.message.to_s, error: true
    end

    private def database_type
      # Try to determine from URL
      url = database_url
      return "pg" if url.starts_with?("postgres://") || url.starts_with?("postgresql://")
      return "mysql" if url.starts_with?("mysql://")
      return "sqlite" if url.starts_with?("sqlite3://")

      # Fallback to config file or environment
      config_file = ".amber.yml"
      if File.exists?(config_file)
        content = File.read(config_file)
        if content.includes?("database: pg")
          "pg"
        elsif content.includes?("database: mysql")
          "mysql"
        elsif content.includes?("database: sqlite")
          "sqlite"
        else
          "pg" # default
        end
      else
        "pg" # default
      end
    end

    private def environment : String
      ENV["AMBER_ENV"]? || "development"
    end

    private def database_url : String
      ENV["DATABASE_URL"]? || ENV["AMBER_DATABASE_URL"]? || environment_database_url || default_database_url
    end

    private def environment_database_url : String?
      config_file = "config/environments/#{environment}.yml"
      return unless File.exists?(config_file)

      document = YAML.parse(File.read(config_file))
      document["database"]?.try(&.["url"]?).try(&.as_s?)
    rescue ex : YAML::ParseException
      warning "Could not parse #{config_file}: #{ex.message}"
      nil
    end

    private def default_database_url : String
      name = Amber::CLI::Config.get_name

      case database_type
      when "mysql"
        "mysql://localhost:3306/#{name}_#{environment}"
      when "sqlite"
        "sqlite3:./db/#{name}_#{environment}.db"
      else
        "postgres://localhost:5432/#{name}_#{environment}"
      end
    end

    private def database_cli_argument : String
      url = database_url
      database_type == "sqlite" ? url.sub(/^sqlite3:(?:\/\/)?/, "") : url
    end
  end
end

# Register the command
AmberCLI::Core::CommandRegistry.register("database", ["db"], AmberCLI::Commands::DatabaseCommand)
