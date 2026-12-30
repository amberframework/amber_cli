require "../core/base_command"
require "json"
require "../helpers/helpers"
require "../helpers/resolve_crystal_compiler_command"
require "../routes/check_route_table"
require "../routes/read_written_routes"
require "./build"

# The `routes` command displays all defined routes in your Amber application.
#
# ## Usage
# ```
# amber routes [options]
# ```
#
# ## Options
# - `--json` - Output routes in JSON format
# - `--filter` - Filter routes by pattern
# - `--check` - Audit the compiled route table. Exits 1 on a route no request
#   reaches (a duplicate, a shadowed route, a route with two globs, a route a
#   later glob replaced, or a parameter rule that accepts no segment), and 2
#   when the audit could not build or run. Ambiguous overlaps, redundant HEAD
#   or OPTIONS routes and ignored parameter rules are warnings.
#
# ## Examples
# ```
# # Show all routes in table format
# amber routes
#
# # Export routes as JSON
# amber routes --json
#
# # Filter routes containing "api"
# amber routes --filter api
#
# # Fail CI when a route can never be reached
# amber routes --check
# ```
module AmberCLI::Commands
  class RoutesCommand < AmberCLI::Core::BaseCommand
    LABELS = ["Verb", "Controller", "Action", "Pipeline", "Scope", "URI Pattern"]

    getter routes = Array(Hash(String, String)).new
    # What the routes file holds and `#routes` cannot: one sentence for each line
    # that may draw routes and was not read.
    getter list_of_unread_lines = [] of String
    getter json_output : Bool = false
    getter? checks_route_table : Bool = false

    def help_description : String
      "Prints all defined application routes"
    end

    def setup_command_options
      option_parser.on("--json", "Display routes as JSON") do
        @parsed_options["json"] = true
        @json_output = true
      end

      option_parser.on("--check", "Audit the compiled route table; exit 1 when a route can never be reached, 2 when the audit could not run") do
        @parsed_options["check"] = true
        @checks_route_table = true
      end

      option_parser.separator ""
      option_parser.separator "Usage: amber routes [options]"
      option_parser.separator ""
      option_parser.separator "Examples:"
      option_parser.separator "  amber routes"
      option_parser.separator "  amber routes --json"
      option_parser.separator "  amber routes --check"
      option_parser.separator "  amber routes --check --json"
    end

    def execute
      if checks_route_table?
        run_route_audit
      else
        list_routes
      end
    end

    private def list_routes : Nil
      parse_routes
      if json_output
        print_routes_json
      else
        print_routes_table
      end
      report_what_was_not_read
    rescue ex : AmberCLI::Routes::UnreadableRoutesFileError
      end_without_a_list "Could not read config/routes.cr, #{ex.message}"
    rescue File::NotFoundError
      end_without_a_list "Not valid project root directory.\nRun `amber routes` in project root directory."
    rescue ex : IO::Error
      end_without_a_list "Could not read config/routes.cr: #{ex.message}"
    end

    # On standard error, so `--json` leaves standard output empty.
    private def end_without_a_list(message : String) : NoReturn
      STDERR.puts "Error: #{message}".colorize.red
      exit!(error: true)
    end

    # On standard error, so `--json` keeps standard output pure JSON.
    private def report_what_was_not_read : Nil
      list_of_remarks = routes.compact_map do |route|
        if note = route["Note"]?
          "#{note} (#{route["Verb"]} #{route["URI Pattern"]})"
        end
      end
      (list_of_remarks + list_of_unread_lines).each { |remark| STDERR.puts "config/routes.cr, #{remark}" }
    end

    # Builds the app with Amber's route audit and exits with its status. The
    # audit reads the route table the app really draws, so it sees what the
    # listing below cannot: routes made by a macro or a loop, constraints, and
    # which route shadows another.
    private def run_route_audit : Nil
      status = AmberCLI::Routes::CheckRouteTable.new(Dir.current, audited_entry_point, Amber::CLI.crystal_compiler_command, json_output).perform
      exit status unless status == 0
    rescue ex : AmberCLI::Routes::RouteAuditBuildError
      # Standard error, so `--check --json` keeps standard output pure JSON.
      STDERR.puts "Error: #{ex.message || "The route audit could not run."}".colorize.red
      exit AmberCLI::Routes::CheckRouteTable::COULD_NOT_RUN_STATUS
    rescue ex : Exception
      # Anything else that stops the check is also could-not-run, never
      # "route errors".
      STDERR.puts "Error: the route audit could not run: #{ex.class}: #{ex.message}".colorize.red
      exit AmberCLI::Routes::CheckRouteTable::COULD_NOT_RUN_STATUS
    end

    private def audited_entry_point : String
      unless File.exists?(Amber::CLI::Config::SHARD_YML)
        raise AmberCLI::Routes::RouteAuditBuildError.new("There is no shard.yml here. Run `amber routes --check` in the app's root folder, the one that holds shard.yml.")
      end
      AmberCLI::Commands::BuildCommand.new("build").entry_point
    rescue ex : YAML::ParseException
      raise AmberCLI::Routes::RouteAuditBuildError.new("Could not read the entry point from shard.yml: #{ex.message}")
    end

    # Adds the routes that *routes_file* declares to `#routes`. A row has a
    # "Note" when a part of its declaration was not read.
    # Raises `AmberCLI::Routes::UnreadableRoutesFileError` for a file that is not Crystal.
    def parse_routes(routes_file : String = File.join("config", "routes.cr")) : Nil
      reading = AmberCLI::Routes::ReadWrittenRoutes.new(File.read(routes_file))
      reading.perform
      reading.list_of_routes.each { |route| routes << row_for(route) }
      list_of_unread_lines.concat(reading.list_of_unread_lines)
    end

    private def row_for(route : AmberCLI::Routes::WrittenRoute) : Hash(String, String)
      row = {
        "Verb"        => route.verb,
        "URI Pattern" => route.uri_pattern,
        "Controller"  => route.controller_name,
        "Action"      => route.action_name,
        "Pipeline"    => route.pipeline_name,
        "Scope"       => route.scope,
      }
      if note = route.note
        row["Note"] = "line #{route.line_number}: #{note}"
      end
      row
    end

    private def print_routes_json
      json_routes = routes.map { |route|
        route.transform_keys(&.to_s.downcase.gsub(' ', '_'))
      }
      puts json_routes.to_json
    end

    private def print_routes_table
      return if routes.empty?

      # Calculate column widths
      column_widths = LABELS.map { |label| label.size }
      routes.each do |route|
        LABELS.each_with_index do |label, index|
          column_widths[index] = [column_widths[index], route[label].size].max
        end
      end

      # Print header
      print_table_separator(column_widths)
      print_table_row(LABELS, column_widths, header: true)
      print_table_separator(column_widths)

      # Print routes
      routes.each do |route|
        values = LABELS.map { |label| route[label] }
        print_table_row(values, column_widths)
      end

      print_table_separator(column_widths)
    end

    private def print_table_separator(column_widths)
      separator = "+"
      column_widths.each do |width|
        separator += "-" * (width + 2) + "+"
      end
      puts separator
    end

    private def print_table_row(values, column_widths, header = false)
      row = "| "
      values.each_with_index do |value, index|
        formatted_value = value.ljust(column_widths[index])
        if header && !no_color?
          formatted_value = formatted_value.colorize.light_red.to_s
        end
        row += formatted_value + " | "
      end
      puts row
    end
  end
end

# Register the command
AmberCLI::Core::CommandRegistry.register("routes", ["r"], AmberCLI::Commands::RoutesCommand)
