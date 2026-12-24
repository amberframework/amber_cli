# :nodoc:
require "json"
require "http/status"
require "mcprotocol"
require "./protocol"
require "./json_rpc_error"
require "./request_envelope"
require "./tool_registry"

module AmberCLI::MCP
  # Turns a validated `RequestEnvelope` into an HTTP status and response body.
  #
  # The method selects a concrete response type. Most MCP messages share
  # optional fields, so guessing a handler from their shape would be ambiguous.
  class Dispatcher
    # Guidance handed to clients in `initialize` and `server/discover`.
    INSTRUCTIONS = <<-TEXT
      Amber CLI tools for inspecting and scaffolding Amber V2 applications.

      Every application-scoped tool takes an explicit absolute `path`; this server
      never infers a project from its own working directory. Start with
      `project_info` to confirm a directory is an Amber application, then use
      `list_routes` to read its routes, `list_generators` to see what can be
      generated, and `search_docs` / `read_doc` for reference material.

      `create_new_app` and `generate_component` write to the filesystem with the
      permissions of the user who started the server. Confirm them with the user
      before calling them.
      TEXT

    # What a dispatched request becomes on the wire. A `nil` body means the status
    # carries the whole answer, as with the `202 Accepted` a notification gets.
    struct Outcome
      getter status : HTTP::Status
      getter body : String?

      # Stores the status and optional wire response.
      def initialize(@status : HTTP::Status, @body : String? = nil) : Nil
      end
    end

    private struct ListToolsParams
      include JSON::Serializable
      getter cursor : String?
    end

    private struct CallToolParams
      include JSON::Serializable
      @[JSON::Field(key: "name")]
      getter tool_name : String?
      @[JSON::Field(key: "arguments", converter: String::RawConverter, presence: true)]
      getter arguments_json : String?
      @[JSON::Field(ignore: true)]
      getter? arguments_json_present : Bool = false
    end

    Log = ::Log.for(self)

    getter registry : ToolRegistry

    # Selects the tools available for this endpoint.
    def initialize(@registry : ToolRegistry = ToolRegistry.default) : Nil
    end

    # Routes a request or acknowledges a notification without a body.
    def dispatch(envelope : RequestEnvelope) : Outcome
      # A notification expects no response body, only an acknowledgement.
      return Outcome.new(HTTP::Status::ACCEPTED) if envelope.notification?

      case envelope.method
      when "initialize"
        handle_initialize(envelope)
      when "server/discover"
        handle_discover(envelope)
      when "ping"
        respond(envelope, ::MCProtocol::EmptyResult.new(wire_meta))
      when "tools/list"
        handle_tools_list(envelope)
      when "tools/call"
        handle_tools_call(envelope)
      else
        raise JsonRpcError.method_not_found(envelope.method)
      end
    end

    # The legacy handshake. Answering it selects legacy semantics for this client,
    # but changes nothing on the server: no session is created and no state is
    # retained, so a client may interleave modern and legacy requests freely.
    private def handle_initialize(envelope : RequestEnvelope) : Outcome
      negotiated = envelope.protocol_version

      result = ::MCProtocol::InitializeResult.new(
        capabilities: server_capabilities,
        protocolVersion: negotiated,
        serverInfo: server_info,
        _meta: wire_meta,
        instructions: INSTRUCTIONS
      )

      respond(envelope, result)
    end

    # The stateless replacement for the handshake: advertise every revision we
    # speak and let the client pick.
    private def handle_discover(envelope : RequestEnvelope) : Outcome
      result = ::MCProtocol::DiscoverResult.new(
        meta: result_meta,
        supportedVersions: Protocol::SUPPORTED_VERSIONS,
        capabilities: server_capabilities,
        instructions: INSTRUCTIONS,
        ttlMs: Protocol::LIST_RESULT_TTL_MS,
        cacheScope: Protocol::LIST_RESULT_CACHE_SCOPE
      )

      respond(envelope, result)
    end

    private def handle_tools_list(envelope : RequestEnvelope) : Outcome
      # The whole list fits one page, so this server never handed out a cursor.
      if envelope.params(ListToolsParams).cursor
        raise JsonRpcError.invalid_params("unknown cursor; tools/list answers in one page")
      end

      result = ::MCProtocol::ListToolsResult.new(tools: @registry.list_of_definitions, _meta: wire_meta)

      # Cache hints are REQUIRED on list results from 2026-07-28 and meaningless
      # to earlier peers, which ignore unknown fields.
      if envelope.modern?
        result.ttlMs = Protocol::LIST_RESULT_TTL_MS
        result.cacheScope = Protocol::LIST_RESULT_CACHE_SCOPE
      end

      respond(envelope, result)
    end

    private def handle_tools_call(envelope : RequestEnvelope) : Outcome
      params = envelope.params(CallToolParams)
      tool_name = params.tool_name
      raise JsonRpcError.invalid_params("tools/call requires params.name") unless tool_name

      tool = @registry[tool_name]?
      raise JsonRpcError.invalid_params("unknown tool #{tool_name.inspect}") unless tool

      outcome = call_tool(tool, arguments_of(params))
      structured = outcome.structured
      content = [] of ::MCProtocol::ContentBlock
      content << ::MCProtocol::TextContent.new(outcome.text)

      result = ::MCProtocol::CallToolResult.new(
        content: content,
        isError: outcome.error? || nil,
        _meta: wire_meta,
        structuredContent: structured.try { |payload| JSON::Any.from_json(payload.to_json) }
      )

      respond(envelope, result)
    end

    private def arguments_of(params : CallToolParams) : ToolArguments
      return ToolArguments.new unless params.arguments_json_present?

      arguments_json = params.arguments_json
      unless arguments_json && arguments_json.starts_with?('{')
        raise JsonRpcError.invalid_params("params.arguments must be an object")
      end
      ToolArguments.new(arguments_json)
    end

    # A tool that fails still answers with a tool result, so the caller can
    # correct its input or report the cause. Nothing a tool raises may end the
    # request without one.
    private def call_tool(tool : BaseTool, arguments : ToolArguments) : ToolOutcome
      tool.call(arguments)
      # amber-lsp: library/swallowed-rescue is accepted here, because the failure
      # is logged with its cause and handed to the caller as the tool's result.
    rescue ex : Exception
      Log.warn(exception: ex) { "#{tool.tool_name} failed" }
      ToolOutcome.failure("#{tool.tool_name} failed: #{ex.message || ex.class.name}")
    end

    private def server_capabilities : ::MCProtocol::ServerCapabilities
      ::MCProtocol::ServerCapabilities.new(
        tools: ::MCProtocol::ServerCapabilitiesTools.new(listChanged: false)
      )
    end

    private def server_info : ::MCProtocol::Implementation
      ::MCProtocol::Implementation.new(
        name: Protocol::SERVER_NAME,
        version: AmberCLI::VERSION,
        title: "Amber CLI"
      )
    end

    private alias Result = ::MCProtocol::Result | ::MCProtocol::InitializeResult | ::MCProtocol::DiscoverResult |
                           ::MCProtocol::ListToolsResult | ::MCProtocol::CallToolResult

    private record Response, id : RequestEnvelope::Id, result : Result, jsonrpc : String = "2.0" do
      include JSON::Serializable
    end

    private def respond(envelope : RequestEnvelope, result : Result) : Outcome
      id = envelope.id
      raise JsonRpcError.invalid_request("missing request id") unless id
      if envelope.modern? && result.responds_to?(:resultType=)
        result.resultType = ::MCProtocol::ResultType::COMPLETE
      end
      Outcome.new(HTTP::Status::OK, Response.new(id, result).to_json)
    end

    private def result_meta : ::MCProtocol::ResultMetaObject
      ::MCProtocol::ResultMetaObject.new(::MCProtocol::Implementation.new(Protocol::SERVER_NAME, AmberCLI::VERSION))
    end

    # Only DiscoverResult has a typed metadata slot in mcprotocol 2.0.
    private def wire_meta : JSON::Any
      JSON::Any.from_json(result_meta.to_json)
    end
  end
end
