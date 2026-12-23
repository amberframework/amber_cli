require "mcprotocol"
require "./tool_arguments"
require "./tool_outcome"

module AmberCLI::MCP
  # Defines the schema and behavior shared by the MCP tools.
  abstract class BaseTool
    # Returns the identifier the client calls.
    abstract def name : String

    # Describes the effect of the tool.
    abstract def description : String

    # Declares the accepted arguments.
    abstract def input_schema : ::MCProtocol::ToolInputSchema

    # Executes a validated tool call.
    abstract def call(arguments : ToolArguments) : ToolOutcome

    # Reports whether the tool writes to the filesystem.
    def mutating? : Bool
      false
    end

    # Returns the label displayed to a human.
    abstract def title : String

    # Releases what the tool still holds when the server shuts down.
    def close : Nil
    end

    # Publishes standard hints as well as the original Amber metadata.
    def definition : ::MCProtocol::Tool
      hints = ::MCProtocol::ToolAnnotations.new(readOnlyHint: !mutating?, destructiveHint: mutating?,
        idempotentHint: !mutating?, openWorldHint: false)
      tool = ::MCProtocol::Tool.new(inputSchema: input_schema, name: name, description: description,
        title: title, meta: {"annotations" => JSON::Any.from_json(hints.to_json)})
      tool.annotations = hints
      tool
    end

    protected record Property, description : String, type : String = "string", enum : Array(String)? = nil,
      minimum : UInt32? = nil, maximum : UInt32? = nil, items : Item? = nil do
      include JSON::Serializable
    end

    protected record Item, type : String do
      include JSON::Serializable
    end

    # mcprotocol models arbitrary JSON Schema properties as an open JSON field.
    protected def schema(properties : Hash(String, Property), required : Array(String)) : ::MCProtocol::ToolInputSchema
      ::MCProtocol::ToolInputSchema.new(JSON::Any.from_json(properties.to_json), required)
    end

    protected def absolute_path?(value : String) : Bool
      Path[value].absolute?
    end

    protected def traversal?(path : String) : Bool
      path.split(/[\\\\\/]/).includes?("..")
    end
  end
end
