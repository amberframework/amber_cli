require "../core/base_command"
require "json"
require "../helpers/helpers"
require "../helpers/resolve_crystal_compiler_command"
require "../routes/check_route_table"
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
    # Each declaration takes its arguments after a space or in parentheses.
    RESOURCE_ROUTE_REGEX  = /\Aresources(?:\s*\(\s*|\s+)"([^"]+)"\s*,\s*([\w:]+)/
    RESOURCE_FILTER_REGEX = /\b(only|except):\s*(?:\[|%[iw][\[({<|])([^\])}>|]*)/
    VERB_ROUTE_REGEX      = /\b(get|post|put|patch|delete)(?:\s*\(\s*|\s+)"([^"]+)"\s*,\s*([\w:]+)\s*,\s*:(\w+)/
    WEBSOCKET_ROUTE_REGEX = /\b(websocket)(?:\s*\(\s*|\s+)"([^"]+)"\s*,\s*([\w:]+)/
    PIPE_SCOPE_REGEX      = /\Aroutes(?:\s*\(\s*|\s+):(\w+)(?:\s*,\s*(?:scope:\s*)?"([^"]+)")?/

    LABELS         = ["Verb", "Controller", "Action", "Pipeline", "Scope", "URI Pattern"]
    ACTION_MAPPING = {
      "get"    => ["index", "show", "new", "edit"],
      "post"   => ["create"],
      "patch"  => ["update"],
      "put"    => ["update"],
      "delete" => ["destroy"],
    }

    getter routes = Array(Hash(String, String)).new
    property current_pipe : String?
    property current_scope : String?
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
    rescue
      error "Not valid project root directory."
      info "Run `amber routes` in project root directory."
      exit!(error: true)
    end

    # Builds the app with Amber's route audit and exits with its status. The
    # audit reads the route table the app really draws, so it sees what the
    # line-by-line listing below cannot: resources, namespaces, constraint
    # blocks and the order routes are drawn in.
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

    # Reads *routes_file* without changing the working directory shared by MCP requests.
    def parse_routes(routes_file : String = File.join("config", "routes.cr")) : Nil
      File.read_lines(routes_file).each do |line|
        declaration = without_comment(line).strip
        case declaration
        when .starts_with?("routes")
          set_pipe(declaration)
        when .starts_with?("resources")
          set_resources(declaration)
        else
          set_route(declaration)
        end
      end
    end

    # *line* up to the `#` that starts a comment: the first one outside a string
    # or character literal.
    private def without_comment(line : String) : String
      open_quote : Char? = nil
      is_escaped = false
      line.each_char_with_index do |char, index|
        if is_escaped
          is_escaped = false
        elsif char == '\\'
          is_escaped = true
        elsif quote = open_quote
          open_quote = nil if char == quote
        elsif char.in?('"', '\'')
          open_quote = char
        elsif char == '#'
          return line[0, index]
        end
      end
      line
    end

    private def set_route(declaration : String) : Nil
      if route_match = declaration.match(VERB_ROUTE_REGEX)
        build_route(route_match)
      elsif route_match = declaration.match(WEBSOCKET_ROUTE_REGEX)
        build_route(route_match)
      end
    end

    private def set_resources(declaration : String) : Nil
      if route_match = declaration.match(RESOURCE_ROUTE_REGEX)
        ACTION_MAPPING.each do |verb, list_of_actions|
          list_of_actions.each do |action|
            next unless draws_action?(declaration, action)

            build_route(
              verb: verb, controller: route_match[2]?, action: action,
              pipeline: current_pipe, scope: current_scope,
              uri_pattern: build_uri_pattern("/#{route_match[1]}", action, current_scope)
            )
          end
        end
      end
    end

    # Whether a `resources` line draws *action*: every action, or those `only:`
    # names, or those `except:` leaves.
    private def draws_action?(declaration : String, action : String) : Bool
      return true unless filter = declaration.match(RESOURCE_FILTER_REGEX)

      list_of_named_actions = filter[2].scan(/\w+/).map(&.[0])
      list_of_named_actions.includes?(action) == (filter[1] == "only")
    end

    def build_route(verb, uri_pattern, controller, action, pipeline, scope = "")
      route = {"Verb" => verb.to_s}
      route["URI Pattern"] = uri_pattern.to_s
      route["Controller"] = controller.to_s
      route["Action"] = action.to_s
      route["Pipeline"] = pipeline.to_s
      route["Scope"] = scope.to_s
      routes << route
    end

    private def build_route(route_match)
      build_route(
        verb: route_match[1]?, controller: route_match[3]?,
        action: route_match[4]? || "", pipeline: current_pipe,
        scope: current_scope, uri_pattern: build_uri_pattern(route_match[2]?, "", current_scope)
      )
    end

    private def build_uri_pattern(route, action, scope)
      route_end = {"show" => ":id", "new" => "new", "edit" => ":id/edit", "update" => ":id", "destroy" => ":id"}
      [scope, route, route_end[action]?].compact.join("/").gsub("//", "/")
    end

    private def set_pipe(declaration : String) : Nil
      if route_match = declaration.match(PIPE_SCOPE_REGEX)
        @current_pipe = route_match[1]?
        @current_scope = route_match[2]?
      end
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
