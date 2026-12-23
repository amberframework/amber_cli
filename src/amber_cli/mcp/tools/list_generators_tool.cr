# :nodoc:
require "json"
require "../base_tool"
require "../generator_guide"

module AmberCLI::MCP::Tools
  # Enumerates the generators `generate_component` can invoke.
  class ListGeneratorsTool < AmberCLI::MCP::BaseTool
    # Takes no arguments; decoding refuses any that are given.
    private struct Arguments
      include JSON::Serializable
    end

    # Returns the tool identifier.
    def tool_name : String
      "list_generators"
    end

    # Returns the display label.
    def title : String
      "List available generators"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        List every generator `generate_component` can run: what it makes, what it
        reads from `fields` with an example, and whether it is still a preview.
        Read-only; takes no arguments and touches no files.
        TEXT
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      decode(Arguments, arguments)
      list_of_generators = GeneratorGuide::LIST_OF_GUIDES.map do |guide|
        ToolOutcome::Generator.new(guide.generator_type, guide.summary,
          AmberCLI::Commands::GenerateCommand::PREVIEW_TYPES.includes?(guide.generator_type),
          guide.fields_format, guide.fields_example)
      end
      ToolOutcome.data("#{list_of_generators.size} generators available",
        ToolOutcome::Catalog.new(list_of_generators, AmberCLI::Commands::GenerateCommand::FIELD_TYPE_MAP.keys))
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end
  end
end
