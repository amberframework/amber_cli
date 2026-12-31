# :nodoc:
require "json"
require "../base_tool"
require "../application_inspector"

module AmberCLI::MCP::Tools
  # Reports whether a directory holds an Amber application, and what kind.
  class ProjectInfoTool < AmberCLI::MCP::BaseTool
    private struct Arguments
      include JSON::Serializable
      getter path : String
    end

    # Returns the tool identifier.
    def tool_name : String
      "project_info"
    end

    # Returns the display label.
    def title : String
      "Inspect an Amber project"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        Inspect a directory and report whether it is an Amber application, its type
        (web, native or game), the Amber version shard.yml asks for, its database
        adapter, template language and model layer, its dependencies, and which key
        files are present. A fact that does not apply is null, and a file that could
        not be read is named under `problems`. Read-only; writes nothing. Requires
        an absolute `path` to the application root: this server never infers a
        project from its own working directory.
        TEXT
    end

    # Declares the supported arguments.
    def properties : Hash(String, Property)
      {
        "path" => Property.new("Absolute path to the application root directory."),
      }
    end

    # Names the arguments a call must have.
    def list_of_required_names : Array(String)
      ["path"]
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      path = ToolArguments.absolute_path(decode(Arguments, arguments).path)
      inspector = AmberCLI::MCP::ApplicationInspector.new(path)
      return ToolOutcome.failure("No such directory: #{inspector.path}") unless inspector.exists?

      summary =
        if inspector.amber_application?
          "#{inspector.application_name || File.basename(inspector.path)} is an Amber application."
        elsif inspector.game?
          "#{inspector.path} is an Amber Game Kit game. Its Amber application is the relay in #{File.join(inspector.path, "relay")}."
        else
          "#{inspector.path} exists but does not look like an Amber application."
        end

      ToolOutcome.data(summary, inspector.summary)
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end
  end
end
