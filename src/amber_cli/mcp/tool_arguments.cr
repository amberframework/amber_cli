require "json"

module AmberCLI::MCP
  # Decodes only fields used by the registered tools. Each tool checks its
  # required fields before reading files or invoking the CLI.
  struct ToolArguments
    include JSON::Serializable

    getter path : String?
    getter database : String?
    @[JSON::Field(key: "type")]
    getter requested_type : String?
    @[JSON::Field(key: "name")]
    getter component_name : String?
    getter fields : Array(String) = [] of String
    getter? install_dependencies : Bool = false
    getter filter : String?
    getter query : String?
    getter limit : UInt32?
    @[JSON::Field(key: "id")]
    getter document_id : String?

    # Represents a call with no arguments.
    def initialize : Nil
    end
  end
end
