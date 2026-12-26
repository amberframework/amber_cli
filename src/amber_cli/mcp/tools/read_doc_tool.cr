# :nodoc:
require "json"
require "../base_tool"
require "../document_index"

module AmberCLI::MCP::Tools
  # Reads one bundled documentation file in full.
  class ReadDocTool < AmberCLI::MCP::BaseTool
    private struct Arguments
      include JSON::Serializable
      @[JSON::Field(key: "id")]
      getter document_id : String?
    end

    # Returns the tool identifier.
    def tool_name : String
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
    def properties : Hash(String, Property)
      {
        "id" => Property.new("Document id to read. Omit to list the available documents.", list_of_choices: DocumentIndex.ids),
      }
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      id = decode(Arguments, arguments).document_id
      return catalog_outcome unless id

      body = DocumentIndex.document?(id)
      unless body
        return ToolOutcome.failure(
          "Unknown document #{id.inspect}. Available: #{DocumentIndex.ids.join(", ")}"
        )
      end

      ToolOutcome.new(body, ToolOutcome::Document.new(id, body))
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end

    private def catalog_outcome : ToolOutcome
      catalog = DocumentIndex.catalog
      ToolOutcome.data("#{catalog.size} documents available", ToolOutcome::Library.new(catalog))
    end
  end
end
