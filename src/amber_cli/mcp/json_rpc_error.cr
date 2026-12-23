require "http/status"
require "./protocol"

module AmberCLI::MCP
  # Pairs a typed JSON-RPC error with its transport status.
  class JsonRpcError < Exception
    private alias Errors = ::MCProtocol::Errors
    private alias Payload = Errors::ParseError | Errors::InvalidRequestError | Errors::InvalidParamsError |
                            Errors::MethodNotFoundError | Errors::InternalError | ::MCProtocol::Error |
                            Errors::RequiredErrorPayload(Errors::UnsupportedProtocolVersionData)

    # A request ID that could not be read is left out. JSON-RPC 2.0 asks for a
    # null there; MCP narrows that: a present ID is a string or an integer, and
    # its HTTP binding answers with an error response "that has no `id`".
    private struct Response
      include JSON::Serializable
      getter jsonrpc : String = "2.0"
      getter id : RequestEnvelope::Id?
      getter error : Payload

      # Pairs an error with the request it answers.
      def initialize(@id : RequestEnvelope::Id?, @error : Payload) : Nil
      end
    end

    private struct MissingMethod
      include JSON::Serializable
      getter method : String
      @[JSON::Field(key: "protocolVersion")]
      getter protocol_version : String?

      # Names the method and the revision it was asked for in.
      def initialize(@method : String, @protocol_version : String?) : Nil
      end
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

    # Echoes a readable request ID and leaves it out otherwise.
    def to_response(id : RequestEnvelope::Id?) : String
      Response.new(id, @payload).to_json
    end

    # Reports invalid JSON syntax.
    def self.parse_error(detail : String) : JsonRpcError
      new(Errors::ParseError.new("Parse error: #{detail}"))
    end

    # Reports an invalid JSON-RPC envelope, or a body HTTP did not deliver.
    def self.invalid_request(detail : String, http_status : HTTP::Status = HTTP::Status::BAD_REQUEST) : JsonRpcError
      new(Errors::InvalidRequestError.new("Invalid Request: #{detail}"), http_status)
    end

    # Identifies the missing method, and the revision that lacks it, in the
    # shard's open data field.
    def self.method_not_found(method : String, protocol_version : String? = nil) : JsonRpcError
      details = JSON::Any.from_json(MissingMethod.new(method, protocol_version).to_json)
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
    def self.internal_error(detail : String, http_status : HTTP::Status = HTTP::Status::INTERNAL_SERVER_ERROR) : JsonRpcError
      new(Errors::InternalError.new("Internal error: #{detail}"), http_status)
    end
  end
end
