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

    # Runs the tool. Raises `ToolArguments::InvalidArgumentError` for arguments
    # it cannot take.
    protected abstract def perform(arguments : ToolArguments) : ToolOutcome

    # Reports whether the tool writes to the filesystem.
    def mutating? : Bool
      false
    end

    # Reports whether the tool can reach beyond this machine.
    def open_world? : Bool
      false
    end

    # Runs the tool and answers a mistake in the arguments as a failed result,
    # which the caller can correct.
    def call(arguments : ToolArguments) : ToolOutcome
      perform(arguments)
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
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

    # Answers *path* expanded, or raises when it does not name one place on this
    # machine whatever directory the server runs in.
    protected def absolute_path(path : String) : String
      if path.includes?('\0')
        raise ToolArguments::InvalidArgumentError.new("`path` must not contain a null character.")
      end
      unless Path[path].absolute?
        raise ToolArguments::InvalidArgumentError.new("`path` must be absolute, got #{path.inspect}.")
      end
      File.expand_path(path)
    end

    # As `absolute_path`, for a tool that writes: `..` is refused, so the text the
    # user approved is the place that is written to.
    protected def absolute_path_to_write(path : String) : String
      if path.split(/[\\\/]/).includes?("..")
        raise ToolArguments::InvalidArgumentError.new("`path` must not contain parent directory segments.")
      end
      absolute_path(path)
    end
  end
end
