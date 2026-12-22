require "http/status"
require "./protocol"

module AmberCLI::MCP
  # Pairs a typed JSON-RPC error with its transport status.
  class JsonRpcError < Exception
    private alias Errors = ::MCProtocol::Errors
    private alias Payload = Errors::ParseError | Errors::InvalidRequestError | Errors::InvalidParamsError |
                            Errors::MethodNotFoundError | Errors::InternalError | ::MCProtocol::Error |
                            Errors::RequiredErrorPayload(Errors::UnsupportedProtocolVersionData)

    # The shard omits nil IDs, but a response to an unreadable request needs an
    # explicit null. Keep that distinction in the transport envelope.
    private struct Response
      include JSON::Serializable
      getter jsonrpc : String = "2.0"
      @[JSON::Field(emit_null: true)]
      getter id : RequestEnvelope::Id?
      getter error : Payload

      # Preserves null IDs on the wire.
      def initialize(@id : RequestEnvelope::Id?, @error : Payload) : Nil
      end
    end

    private record MissingMethod, method : String do
      include JSON::Serializable
    end

    getter http_status : HTTP::Status

    # Associates the protocol payload with the status returned to the client.
    def initialize(@payload : Payload, @http_status : HTTP::Status = HTTP::Status::BAD_REQUEST) : Nil
      super(@payload.message)
    end

    # Returns the signed JSON-RPC error code.
    def code : Int32
      @payload.code.to_i32
    end

    # Echoes a readable request ID and emits null otherwise.
    def to_response(id : RequestEnvelope::Id?) : String
      Response.new(id, @payload).to_json
    end

    # Reports invalid JSON syntax.
    def self.parse_error(detail : String) : JsonRpcError
      new(Errors::ParseError.new("Parse error: #{detail}"))
    end

    # Reports an invalid JSON-RPC envelope.
    def self.invalid_request(detail : String) : JsonRpcError
      new(Errors::InvalidRequestError.new("Invalid Request: #{detail}"))
    end

    # Identifies the missing method in the shard's open data field.
    def self.method_not_found(method : String) : JsonRpcError
      details = JSON::Any.from_json(MissingMethod.new(method).to_json)
      new(Errors::MethodNotFoundError.new("Method not found: #{method}", details), HTTP::Status::NOT_FOUND)
    end

    # Reports missing or malformed parameters.
    def self.invalid_params(detail : String) : JsonRpcError
      new(Errors::InvalidParamsError.new("Invalid params: #{detail}"))
    end

    # Reports a missing or inconsistent mirrored header.
    def self.header_mismatch(detail : String) : JsonRpcError
      new(Errors::HeaderMismatchError.build("Header mismatch: #{detail}").error)
    end

    # Lists the revisions available for a retry.
    def self.unsupported_protocol_version(requested : String) : JsonRpcError
      details = Errors::UnsupportedProtocolVersionData.new(requested, Protocol::SUPPORTED_VERSIONS)
      new(Errors::UnsupportedProtocolVersionError.build("Unsupported protocol version", details).error)
    end

    # Reports a server failure without including the request body.
    def self.internal_error(detail : String) : JsonRpcError
      new(Errors::InternalError.new("Internal error: #{detail}"), HTTP::Status::INTERNAL_SERVER_ERROR)
    end
  end
end
