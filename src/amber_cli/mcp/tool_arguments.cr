require "json"

module AmberCLI::MCP
  # The `arguments` object of one tool call, still as JSON text.
  #
  # Each tool decodes it into its own typed struct, checked against the input
  # schema that tool publishes. A mistake therefore names the argument and what
  # the schema asks for, and an argument of one tool never matters to another.
  struct ToolArguments
    # Raised for arguments the tool's input schema does not accept.
    class InvalidArgumentError < Exception
    end

    # One entry of a tool's input schema.
    struct Property
      include JSON::Serializable

      getter description : String
      getter type : String
      @[JSON::Field(key: "enum")]
      getter list_of_choices : Array(String)?
      getter minimum : UInt8?
      getter maximum : UInt8?
      getter items : Item?

      # Describes one argument. *list_of_choices* becomes the schema's `enum`.
      def initialize(@description : String, @type : String = "string", @list_of_choices : Array(String)? = nil,
                     @minimum : UInt8? = nil, @maximum : UInt8? = nil, @items : Item? = nil) : Nil
      end

      # States in words what the schema asks for.
      def requirement : String
        if (first = minimum) && (last = maximum)
          return "an integer from #{first} to #{last}"
        end

        case type
        when "boolean" then "true or false"
        when "array"   then "an array of strings"
        else                "a string"
        end
      end
    end

    # The element type of an array argument.
    record Item, type : String do
      include JSON::Serializable
    end

    getter json : String

    # Wraps the text of a JSON object; no arguments count as an empty one.
    def initialize(@json : String = "{}") : Nil
    end

    # Answers *path* expanded, or raises when it does not name one place on this
    # machine whatever directory the server runs in.
    def self.absolute_path(path : String) : String
      if path.includes?('\0')
        raise InvalidArgumentError.new("`path` must not contain a null character.")
      end
      unless Path[path].absolute?
        raise InvalidArgumentError.new("`path` must be absolute, got #{path.inspect}.")
      end
      File.expand_path(path)
    end

    # As `absolute_path`, for a tool that writes: `..` is refused, so the text the
    # user approved is the place that is written to.
    def self.absolute_path_to_write(path : String) : String
      if path.split(/[\\\/]/).includes?("..")
        raise InvalidArgumentError.new("`path` must not contain parent directory segments.")
      end
      absolute_path(path)
    end

    # Decodes the arguments as *type*. Raises `InvalidArgumentError` for an
    # argument that *properties* does not list, that is null, given twice or of
    # another type, and for a missing one that *list_of_required_names* lists.
    def decode(type : T.class, properties : Hash(String, Property), list_of_required_names : Array(String)) : T forall T
      check_names(properties, list_of_required_names)
      T.from_json(@json)
    rescue ex : JSON::SerializableError
      argument_name = ex.attribute.to_s
      property = properties[argument_name]?
      raise InvalidArgumentError.new(property ? "`#{argument_name}` must be #{property.requirement}." : ex.message.to_s)
    end

    private def check_names(properties : Hash(String, Property), list_of_required_names : Array(String)) : Nil
      found_names = Set(String).new
      parser = JSON::PullParser.new(@json)
      parser.read_object do |argument_name|
        property = properties[argument_name]?
        unless property
          raise InvalidArgumentError.new("Unknown argument #{argument_name.inspect}. #{accepted(properties)}")
        end
        raise InvalidArgumentError.new("`#{argument_name}` is given twice.") unless found_names.add?(argument_name)
        if parser.kind.null?
          raise InvalidArgumentError.new("`#{argument_name}` must be #{property.requirement}, not null.")
        end
        parser.skip
      end

      if missing_name = list_of_required_names.find { |required_name| !found_names.includes?(required_name) }
        raise InvalidArgumentError.new("`#{missing_name}` is required and must be #{properties[missing_name].requirement}.")
      end
    end

    private def accepted(properties : Hash(String, Property)) : String
      return "This tool takes no arguments." if properties.empty?

      "This tool takes: #{properties.keys.join(", ")}."
    end
  end
end
