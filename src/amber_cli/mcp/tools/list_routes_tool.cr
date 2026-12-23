# :nodoc:
require "json"
require "../base_tool"
require "../application_inspector"
require "../../commands/routes"

module AmberCLI::MCP::Tools
  # Lists the routes written out in an application's `config/routes.cr`.
  class ListRoutesTool < AmberCLI::MCP::BaseTool
    private struct Arguments
      include JSON::Serializable
      getter path : String
      getter filter : String?
    end

    # Returns the tool identifier.
    def tool_name : String
      "list_routes"
    end

    # Returns the display label.
    def title : String
      "List application routes"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        List the routes written out in an Amber application's config/routes.cr, with
        the HTTP verb, URI pattern, controller, action, pipeline and scope of each.
        Reads the file line by line without running it: `get`, `post`, `put`,
        `patch`, `delete` and `websocket` lines, and `resources` lines with `only:`
        or `except:`, each on one line, with or without parentheses. The prefix of a
        `namespace`, `api_version` or `resources ... do` block is not added, and
        routes made by a macro or a loop are missing; `amber routes --check` audits
        the table the application really draws. Read-only. Requires an absolute
        `path` to the application root.
        TEXT
    end

    # Declares the supported arguments.
    def properties : Hash(String, Property)
      {
        "path"   => Property.new("Absolute path to the application root directory."),
        "filter" => Property.new("Optional case-insensitive substring; only routes whose URI pattern or controller contains it are returned."),
      }
    end

    # Names the arguments a call must have.
    def list_of_required_names : Array(String)
      ["path"]
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      input = decode(Arguments, arguments)
      inspector = AmberCLI::MCP::ApplicationInspector.new(ToolArguments.absolute_path(input.path))
      unless File.file?(inspector.routes_path)
        return ToolOutcome.failure(
          "No routes file at #{inspector.routes_path}. Is #{inspector.path} an Amber application?"
        )
      end

      list_of_routes = read_routes(inspector.routes_path)
      if filter = input.filter
        needle = filter.downcase
        list_of_routes = list_of_routes.select do |route|
          route.uri_pattern.downcase.includes?(needle) || route.controller_name.downcase.includes?(needle)
        end
      end

      ToolOutcome.data("#{list_of_routes.size} route(s) written out in #{inspector.routes_path}", ToolOutcome::RouteTable.new(list_of_routes))
    rescue ex : IO::Error
      ToolOutcome.failure("Could not read routes: #{ex.message}")
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end

    # Reuses `RoutesCommand`'s parser rather than duplicating its regexes, driving
    # it with an explicit file path so nothing depends on the working directory.
    private def read_routes(routes_file : String) : Array(ToolOutcome::Route)
      command = AmberCLI::Commands::RoutesCommand.new("routes")
      command.parse_routes(routes_file)
      command.routes.map { |row| ToolOutcome::Route.new(row) }
    end
  end
end
