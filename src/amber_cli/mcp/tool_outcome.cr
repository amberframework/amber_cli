require "json"
require "./document_index"
require "./application_inspector"
require "./cli_runner"
require "./protocol"

module AmberCLI::MCP
  # Carries typed data until the dispatcher serializes the shard's open content field.
  #
  # Structured content is an object in every revision before 2026-07-28, so a
  # list always travels under a key.
  struct ToolOutcome
    # What `amber_version` reports.
    struct Version
      include JSON::Serializable
      @[JSON::Field(key: "cliVersion")]
      getter cli_version : String = AmberCLI::VERSION
      @[JSON::Field(key: "crystalVersion")]
      getter crystal_version : String = Crystal::VERSION
      @[JSON::Field(key: "mcpServerName")]
      getter mcp_server_name : String = Protocol::SERVER_NAME
      @[JSON::Field(key: "supportedProtocolVersions")]
      getter list_of_supported_protocol_versions : Array(String) = Protocol::SUPPORTED_VERSIONS

      # Describes the running build.
      def initialize : Nil
      end
    end

    # One generator and how to call it.
    struct Generator
      include JSON::Serializable
      @[JSON::Field(key: "type")]
      getter generator_type : String
      getter summary : String
      @[JSON::Field(key: "preview")]
      getter? preview : Bool
      @[JSON::Field(key: "fieldsFormat")]
      getter fields_format : String
      @[JSON::Field(key: "fieldsExample")]
      getter fields_example : Array(String)

      # Pairs a generator with the `fields` it takes in `generate_component`.
      def initialize(@generator_type : String, @summary : String, @preview : Bool, @fields_format : String,
                     @fields_example : Array(String)) : Nil
      end
    end

    # What `list_generators` reports.
    struct Catalog
      include JSON::Serializable
      @[JSON::Field(key: "generators")]
      getter list_of_generators : Array(Generator)
      @[JSON::Field(key: "fieldTypes")]
      getter list_of_field_types : Array(String)

      # Lists the generators and the types a `name:type` field can have.
      def initialize(@list_of_generators : Array(Generator), @list_of_field_types : Array(String)) : Nil
      end
    end

    # One route as `config/routes.cr` declares it.
    struct Route
      include JSON::Serializable
      getter verb : String
      getter uri_pattern : String
      @[JSON::Field(key: "controller")]
      getter controller_name : String
      @[JSON::Field(key: "action")]
      getter action_name : String
      @[JSON::Field(key: "pipeline")]
      getter pipeline_name : String
      getter scope : String
      # Which part of the declaration was not read; left out when all of it was.
      getter note : String?

      # Reads one row of the `amber routes` table.
      def initialize(row : Hash(String, String)) : Nil
        @verb = row["Verb"]
        @uri_pattern = row["URI Pattern"]
        @controller_name = row["Controller"]
        @action_name = row["Action"]
        @pipeline_name = row["Pipeline"]
        @scope = row["Scope"]
        @note = row["Note"]?
      end
    end

    # What `list_routes` reports.
    struct RouteTable
      include JSON::Serializable
      @[JSON::Field(key: "routes")]
      getter list_of_routes : Array(Route)
      # One sentence for each line that may draw routes and was not read.
      @[JSON::Field(key: "unread_lines")]
      getter list_of_unread_lines : Array(String)

      # Keeps the routes in the order they were read.
      def initialize(@list_of_routes : Array(Route), @list_of_unread_lines : Array(String)) : Nil
      end
    end

    # What `read_doc` reports without an ID.
    struct Library
      include JSON::Serializable
      @[JSON::Field(key: "documents")]
      getter list_of_documents : Array(DocumentIndex::Entry)

      # Lists the bundled documents.
      def initialize(@list_of_documents : Array(DocumentIndex::Entry)) : Nil
      end
    end

    # One bundled document in full.
    record Document, id : String, content : String do
      include JSON::Serializable
    end

    # What `search_docs` reports.
    struct Search
      include JSON::Serializable
      getter query : String
      @[JSON::Field(key: "matches")]
      getter list_of_matches : Array(DocumentIndex::Match)
      @[JSON::Field(key: "moreMatches")]
      getter? more_matches : Bool

      # Pairs the matches with whether the limit left some out.
      def initialize(@query : String, @list_of_matches : Array(DocumentIndex::Match), @more_matches : Bool) : Nil
      end
    end

    # What the two writing tools report after a command succeeded.
    struct CommandResult
      include JSON::Serializable
      getter path : String
      @[JSON::Field(key: "name")]
      getter target_name : String
      getter command : String
      getter output : String
      @[JSON::Field(key: "outputComplete")]
      getter? output_complete : Bool
      @[JSON::Field(key: "createdFiles")]
      getter list_of_created_files : Array(String)?
      @[JSON::Field(key: "updatedFiles")]
      getter list_of_updated_files : Array(String)?
      @[JSON::Field(key: "skippedFiles")]
      getter list_of_skipped_files : Array(String)?
      @[JSON::Field(key: "checkCommand")]
      getter check_command : String?

      # Records the command, its output and, for a generator, what it did to each
      # file and the command that compiles the application with it.
      def initialize(@path : String, @target_name : String, @command : String, @output : String,
                     @output_complete : Bool, @list_of_created_files : Array(String)? = nil,
                     @list_of_updated_files : Array(String)? = nil,
                     @list_of_skipped_files : Array(String)? = nil,
                     @check_command : String? = nil) : Nil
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

    # Reports an `amber` command that did not succeed, with what it said.
    def self.failed_command(command : String, outcome : CliRunner::Outcome) : ToolOutcome
      if outcome.timed_out?
        failure("#{command} timed out and was killed. Partial output:\n#{outcome.combined_output}")
      else
        failure("#{command} failed with exit code #{outcome.exit_code}:\n#{outcome.combined_output}")
      end
    end
  end
end
