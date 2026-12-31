# :nodoc:
require "json"
require "../base_tool"
require "../protocol"

module AmberCLI::MCP::Tools
  # Reports the CLI build and the protocol revisions this server speaks.
  class AmberVersionTool < AmberCLI::MCP::BaseTool
    # Takes no arguments; decoding refuses any that are given.
    private struct Arguments
      include JSON::Serializable
    end

    # Returns the tool identifier.
    def tool_name : String
      "amber_version"
    end

    # Returns the display label.
    def title : String
      "Amber CLI version"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        Report the version of the Amber CLI serving this MCP endpoint, the Crystal
        compiler it was built with, and the MCP protocol revisions it supports.
        Read-only; takes no arguments. Call this first to confirm which CLI build an
        agent is talking to before relying on generator or scaffolding behavior.
        TEXT
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      decode(Arguments, arguments)
      ToolOutcome.data("Amber CLI v#{AmberCLI::VERSION}", ToolOutcome::Version.new)
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end
  end
end
