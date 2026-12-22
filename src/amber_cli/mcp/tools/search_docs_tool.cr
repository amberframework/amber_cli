# :nodoc:
require "json"
require "../base_tool"
require "../document_index"

module AmberCLI::MCP::Tools
  # Full-text search across the CLI's bundled documentation.
  class SearchDocsTool < AmberCLI::MCP::BaseTool
    # Returns the tool identifier.
    def name : String
      "search_docs"
    end

    # Returns the display label.
    def title : String
      "Search Amber documentation"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        Search the Amber CLI documentation bundled into this binary for a
        case-insensitive substring, returning each match with its document id, line
        number and surrounding context. Read-only. Pass a matching document id to
        `read_doc` to read the full text.
        TEXT
    end

    # Declares the supported arguments.
    def input_schema : ::MCProtocol::ToolInputSchema
      schema({
        "query" => Property.new("Case-insensitive substring to search for."),
        "limit" => Property.new("Maximum number of matches to return.", type: "integer", minimum: 1_u32, maximum: DocumentIndex::DEFAULT_MATCH_LIMIT),
      }, ["query"])
    end

    # Runs the tool with the supplied arguments.
    def call(arguments : ToolArguments) : ToolOutcome
      query = arguments.query
      return ToolOutcome.failure("`query` is required and must be a string.") unless query
      return ToolOutcome.failure("`query` must not be blank.") if query.blank?

      limit = arguments.limit || DocumentIndex::DEFAULT_MATCH_LIMIT
      unless (1_u32..DocumentIndex::DEFAULT_MATCH_LIMIT).includes?(limit)
        return ToolOutcome.failure("`limit` must be between 1 and #{DocumentIndex::DEFAULT_MATCH_LIMIT}.")
      end
      matches = DocumentIndex.search(query, limit)
      if matches.empty?
        return ToolOutcome.data("No matches for #{query.inspect}.", ToolOutcome::Search.new(query, matches, DocumentIndex.ids))
      end
      payload = ToolOutcome::Search.new(query, matches)
      ToolOutcome.data("#{matches.size} match(es) for #{query.inspect}", payload)
    end
  end
end
