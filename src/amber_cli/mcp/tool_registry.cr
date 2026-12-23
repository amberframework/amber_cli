# :nodoc:
require "./base_tool"
require "./tools/amber_version_tool"
require "./tools/project_info_tool"
require "./tools/list_routes_tool"
require "./tools/list_generators_tool"
require "./tools/search_docs_tool"
require "./tools/read_doc_tool"
require "./tools/create_new_app_tool"
require "./tools/generate_component_tool"

module AmberCLI::MCP
  # The set of tools an MCP server exposes.
  #
  # `ToolRegistry.default` holds the eight built-in tools. `ToolRegistry.new` is
  # empty; specs register stand-ins there.
  class ToolRegistry
    getter tools_by_name : Hash(String, BaseTool)

    # Creates an empty registry.
    def initialize : Nil
      @tools_by_name = {} of String => BaseTool
    end

    # Registers the built-in tools: six that read and two that write. The two
    # share one runner, so closing the registry ends every command at once.
    def self.default : ToolRegistry
      registry = new
      runner = CliRunner.new
      registry.register(Tools::AmberVersionTool.new)
      registry.register(Tools::ProjectInfoTool.new)
      registry.register(Tools::ListRoutesTool.new)
      registry.register(Tools::ListGeneratorsTool.new)
      registry.register(Tools::SearchDocsTool.new)
      registry.register(Tools::ReadDocTool.new)
      registry.register(Tools::CreateNewAppTool.new(runner))
      registry.register(Tools::GenerateComponentTool.new(runner))
      registry
    end

    # Adds a tool or replaces the existing entry for its identifier.
    def register(tool : BaseTool) : BaseTool
      @tools_by_name[tool.tool_name] = tool
    end

    # Looks up a tool by its wire identifier.
    def []?(tool_name : String) : BaseTool?
      @tools_by_name[tool_name]?
    end

    # Counts distinct tool identifiers.
    def size : UInt32
      @tools_by_name.size.to_u32
    end

    # Lists registered identifiers in insertion order.
    def list_of_tool_names : Array(String)
      @tools_by_name.keys
    end

    # Closes every tool, ending the commands that still run.
    def close : Nil
      @tools_by_name.each_value(&.close)
    end

    # Returns tool definitions in registration order for `tools/list`.
    def list_of_definitions : Array(::MCProtocol::Tool)
      @tools_by_name.values.map(&.definition)
    end
  end
end
