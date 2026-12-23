# :nodoc:
require "json"
require "../base_tool"
require "../document_index"

module AmberCLI::MCP::Tools
  # Reads one bundled documentation file in full.
  class ReadDocTool < AmberCLI::MCP::BaseTool
    # Returns the tool identifier.
    def name : String
      "read_doc"
    end

    # Returns the display label.
    def title : String
      "Read an Amber documentation file"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        Read one documentation file bundled into this Amber CLI binary, by id.
        Read-only. Call with no `id` to list every available document. Ids are
        repository-relative paths such as "README.md" or "docs/GENERATOR_SUPPORT.md";
        `search_docs` returns the id of every match.
        TEXT
    end

    # Declares the supported arguments.
    def input_schema : ::MCProtocol::ToolInputSchema
      schema({
        "id" => Property.new("Document id to read. Omit to list the available documents.", enum: DocumentIndex.ids),
      }, [] of String)
    end

    # Runs the tool with the supplied arguments.
    def call(arguments : ToolArguments) : ToolOutcome
      id = arguments.document_id
      return catalog_outcome unless id

      body = DocumentIndex.document?(id)
      unless body
        return ToolOutcome.failure(
          "Unknown document #{id.inspect}. Available: #{DocumentIndex.ids.join(", ")}"
        )
      end

      ToolOutcome.new(body, ToolOutcome::Document.new(id, body))
    end

    private def catalog_outcome : ToolOutcome
      catalog = DocumentIndex.catalog
      ToolOutcome.data("#{catalog.size} documents available", ToolOutcome::Library.new(catalog))
    end
  end
end
