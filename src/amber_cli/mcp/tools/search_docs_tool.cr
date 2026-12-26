# :nodoc:
require "json"
require "../base_tool"
require "../document_index"

module AmberCLI::MCP::Tools
  # Full-text search across the CLI's bundled documentation.
  class SearchDocsTool < AmberCLI::MCP::BaseTool
    private struct Arguments
      include JSON::Serializable
      getter query : String
      getter limit : UInt8 = DocumentIndex::MAXIMUM_MATCH_LIMIT
    end

    # Returns the tool identifier.
    def tool_name : String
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
        case-insensitive substring within one line, returning each match with its
        document id, line number and two lines of context on either side, and
        `moreMatches` when the limit left some out. Read-only. Pass a document id to
        `read_doc` to read the full text.
        TEXT
    end

    # Declares the supported arguments.
    def properties : Hash(String, Property)
      {
        "query" => Property.new("Case-insensitive substring to search for."),
        "limit" => Property.new("How many matches to return. Defaults to #{DocumentIndex::MAXIMUM_MATCH_LIMIT}.", type: "integer", minimum: 1_u8, maximum: DocumentIndex::MAXIMUM_MATCH_LIMIT),
      }
    end

    # Names the arguments a call must have.
    def list_of_required_names : Array(String)
      ["query"]
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      input = decode(Arguments, arguments)
      return ToolOutcome.failure("`query` must not be blank.") if input.query.blank?
      unless (1_u8..DocumentIndex::MAXIMUM_MATCH_LIMIT).includes?(input.limit)
        return ToolOutcome.failure("`limit` must be #{properties["limit"].requirement}.")
      end

      # One match more than asked for tells whether the limit left any out.
      list_of_matches = DocumentIndex.search(input.query, input.limit + 1)
      more_matches = list_of_matches.size > input.limit
      list_of_matches = list_of_matches.first(input.limit)
      ToolOutcome.data(summary_of(input.query, list_of_matches.size.to_u8, more_matches),
        ToolOutcome::Search.new(input.query, list_of_matches, more_matches))
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end

    private def summary_of(query : String, match_count : UInt8, more_matches : Bool) : String
      return "No matches for #{query.inspect} in #{DocumentIndex.ids.join(", ")}." if match_count.zero?

      more_matches ? "The first #{match_count} matches for #{query.inspect}; there are more" : "#{match_count} match(es) for #{query.inspect}"
    end
  end
end
