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
        Reads the file without running it, in every form of Amber's routing
        macros, with the prefixes of the blocks around a route. A route with a
        `note` has a part that only the running application knows: a `resources`
        line noted "filter not read" is listed with all its routes, and may draw
        fewer. `unread_lines` names each line that may draw routes missing here.
        `amber routes --check` audits the table the application really draws.
        Read-only. Requires an absolute `path` to the application root.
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

      command = AmberCLI::Commands::RoutesCommand.new("routes")
      command.parse_routes(inspector.routes_path)
      list_of_routes = command.routes.map { |row| ToolOutcome::Route.new(row) }
      if filter = input.filter
        needle = filter.downcase
        list_of_routes = list_of_routes.select do |route|
          route.uri_pattern.downcase.includes?(needle) || route.controller_name.downcase.includes?(needle)
        end
      end

      ToolOutcome.data("#{list_of_routes.size} route(s) written out in #{inspector.routes_path}", ToolOutcome::RouteTable.new(list_of_routes, command.list_of_unread_lines))
    rescue ex : AmberCLI::Routes::UnreadableRoutesFileError
      ToolOutcome.failure("Could not read routes: #{ex.message}")
    rescue ex : IO::Error
      ToolOutcome.failure("Could not read routes: #{ex.message}")
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end
  end
end
