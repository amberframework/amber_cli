require "json"
require "./document_index"
require "./application_inspector"

module AmberCLI::MCP
  # Carries typed data until the dispatcher serializes the shard's open content field.
  struct ToolOutcome
    record Version, cliVersion : String, crystalVersion : String, mcpServerName : String, supportedProtocolVersions : Array(String) do
      include JSON::Serializable
    end

    record Generator, type : String, summary : String, preview : Bool, options : Array(String), fieldFormat : String do
      include JSON::Serializable
    end

    record Catalog, generators : Array(Generator), fieldTypes : Array(String) do
      include JSON::Serializable
    end

    record Route, verb : String, uri_pattern : String, controller : String, action : String, pipeline : String, scope : String do
      include JSON::Serializable
    end

    # Structured content is an object in every revision before 2026-07-28, so a
    # list travels under a key.
    record RouteTable, routes : Array(Route) do
      include JSON::Serializable
    end

    record Library, documents : Array(DocumentIndex::Entry) do
      include JSON::Serializable
    end

    record Document, id : String, content : String do
      include JSON::Serializable
    end

    record Search, query : String, matches : Array(DocumentIndex::Match), documents : Array(String)? = nil do
      include JSON::Serializable
    end

    struct CommandResult
      include JSON::Serializable
      getter path : String
      @[JSON::Field(key: "name")]
      getter target_name : String
      getter command : String
      getter output : String
      getter type : String?
      getter fields : Array(String)?

      # Records the command and its output for a successful write.
      def initialize(@path : String, @target_name : String, @command : String, @output : String,
                     @type : String? = nil, @fields : Array(String)? = nil) : Nil
      end
    end

    alias Payload = Version | Catalog | RouteTable | Document | Search | Library |
                    ApplicationInspector::Summary | CommandResult

    getter text : String
    getter structured : Payload?
    getter? error : Bool

    # Pairs the transcript with any structured result.
    def initialize(@text : String, @structured : Payload? = nil, @error : Bool = false) : Nil
    end

    # Includes the same data in the transcript and structured content.
    def self.data(summary : String, payload : Payload) : ToolOutcome
      new("#{summary}\n\n```json\n#{payload.to_pretty_json}\n```", payload)
    end

    # Reports a failure that a caller can correct.
    def self.failure(text : String) : ToolOutcome
      new(text, nil, true)
    end
  end
end
