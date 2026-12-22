# :nodoc:
require "json"
require "../base_tool"
require "../protocol"

module AmberCLI::MCP::Tools
  # Reports the CLI build and the protocol revisions this server speaks.
  class AmberVersionTool < AmberCLI::MCP::BaseTool
    # Returns the tool identifier.
    def name : String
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

    # Declares the supported arguments.
    def input_schema : ::MCProtocol::ToolInputSchema
      schema({} of String => Property, [] of String)
    end

    # Runs the tool with the supplied arguments.
    def call(arguments : ToolArguments) : ToolOutcome
      payload = ToolOutcome::Version.new(AmberCLI::VERSION, Crystal::VERSION, Protocol::SERVER_NAME, Protocol::SUPPORTED_VERSIONS)
      ToolOutcome.data("Amber CLI v#{AmberCLI::VERSION}", payload)
    end
  end
end
