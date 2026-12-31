require "mcprotocol"
require "./tool_arguments"
require "./tool_outcome"

module AmberCLI::MCP
  # Defines the schema and behavior shared by the MCP tools.
  abstract class BaseTool
    alias Property = ToolArguments::Property
    alias Item = ToolArguments::Item

    # Returns the identifier the client calls.
    abstract def tool_name : String

    # Returns the label displayed to a human.
    abstract def title : String

    # Describes the effect of the tool.
    abstract def description : String

    # Declares the accepted arguments by name.
    def properties : Hash(String, Property)
      {} of String => Property
    end

    # Names the arguments a call must have.
    def list_of_required_names : Array(String)
      [] of String
    end

    # Runs the tool. A mistake in the arguments is answered as a failed result,
    # which the caller can correct.
    abstract def call(arguments : ToolArguments) : ToolOutcome

    # Reports whether the tool writes to the filesystem.
    def mutating? : Bool
      false
    end

    # Reports whether the tool can reach beyond this machine.
    def open_world? : Bool
      false
    end

    # Releases what the tool still holds when the server shuts down. The tool
    # starts nothing new afterward. Calling it again is harmless.
    def close : Nil
    end

    # The definition `tools/list` publishes, with the standard hints.
    def definition : ::MCProtocol::Tool
      schema = ::MCProtocol::ToolInputSchema.new(JSON::Any.from_json(properties.to_json), list_of_required_names)
      schema.json_unmapped["additionalProperties"] = JSON::Any.new(false)
      tool = ::MCProtocol::Tool.new(inputSchema: schema, name: tool_name, description: description, title: title)
      tool.annotations = ::MCProtocol::ToolAnnotations.new(readOnlyHint: !mutating?, destructiveHint: mutating?,
        idempotentHint: !mutating?, openWorldHint: open_world?)
      tool
    end

    # Decodes *arguments* as *type* against this tool's own schema.
    protected def decode(type : T.class, arguments : ToolArguments) : T forall T
      arguments.decode(T, properties, list_of_required_names)
    end
  end
end
