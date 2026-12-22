require "http/headers"
require "./protocol"
require "./json_rpc_error"
require "./tool_arguments"

module AmberCLI::MCP
  # Validates one message independently of every previous request.
  struct RequestEnvelope
    alias Id = String | Int64

    struct Params
      include JSON::Serializable
      @[JSON::Field(key: "_meta")]
      getter meta : ::MCProtocol::RequestMetadata?
      @[JSON::Field(key: "protocolVersion")]
      getter handshake_version : String?
      @[JSON::Field(key: "name")]
      getter tool_name : String?
      getter uri : String?
      getter arguments : ToolArguments?
    end

    # Keeps the ID available if the method, headers or params fail validation.
    private struct Message
      include JSON::Serializable
      @[JSON::Field(ignore: true)]
      getter? id_present : Bool = false
      @[JSON::Field(presence: true)]
      getter id : Id?
      getter method : String?
      getter jsonrpc : String?
      @[JSON::Field(converter: String::RawConverter)]
      getter params : String?
    end

    getter id : Id?
    getter method : String
    getter params : Params?
    getter protocol_version : String

    # Parses a message and checks the transport fields for its revision.
    def self.parse(body : String, headers : HTTP::Headers) : RequestEnvelope
      parse(Message.from_json(body), headers)
    rescue ex : JSON::SerializableError
      raise JsonRpcError.invalid_request("expected a JSON-RPC object with a string method and a string or integer id")
    rescue ex : JSON::ParseException
      raise JsonRpcError.parse_error(ex.message.to_s)
    end

    private def self.parse(message : Message, headers : HTTP::Headers) : RequestEnvelope
      raise JsonRpcError.invalid_request("jsonrpc must be 2.0") unless message.jsonrpc == "2.0"
      method = message.method
      raise JsonRpcError.invalid_request("missing or non-string \"method\"") unless method
      if message.id_present? && message.id.nil?
        raise JsonRpcError.invalid_request("\"id\" must not be null")
      end

      params = decode_params(message.params)
      metadata = params.try(&.meta)
      body_version = metadata.protocol_version if metadata.is_a?(::MCProtocol::RequestMetaObject)
      header_version = headers[Protocol::PROTOCOL_VERSION_HEADER]?
      if body_version && header_version && body_version != header_version
        raise JsonRpcError.header_mismatch(
          "#{Protocol::PROTOCOL_VERSION_HEADER} header value #{header_version.inspect} does not match body value #{body_version.inspect}"
        )
      end

      handshake = params.try(&.handshake_version) if method == "initialize"
      version = body_version || header_version || handshake || Protocol::LATEST_LEGACY_VERSION
      raise JsonRpcError.unsupported_protocol_version(version) unless Protocol.supported?(version)

      # Only older revisions have an initialize handshake.
      if Protocol.modern?(version)
        if method == "initialize"
          version = Protocol::LATEST_LEGACY_VERSION
        else
          validate_modern_request!(method, headers, params, metadata)
        end
      end
      new(message.id, method, params, version)
    end

    private def initialize(@id : Id?, @method : String, @params : Params?, @protocol_version : String) : Nil
    end

    # Identifies notifications by the absence of an ID.
    def notification? : Bool
      @id.nil?
    end

    # Reports whether the stateless protocol governs this message.
    def modern? : Bool
      Protocol.modern?(@protocol_version)
    end

    private def self.decode_params(raw : String?) : Params?
      Params.from_json(raw) if raw
    rescue ex : JSON::ParseException
      raise JsonRpcError.invalid_params("invalid params.#{parameter_field(ex)}")
    end

    private def self.parameter_field(error : JSON::ParseException) : String
      return "object" unless error.is_a?(JSON::SerializableError)
      error.attribute || "object"
    end

    private def self.validate_modern_request!(method : String, headers : HTTP::Headers, params : Params?, metadata : ::MCProtocol::RequestMetadata?) : Nil
      unless headers[Protocol::PROTOCOL_VERSION_HEADER]?
        raise JsonRpcError.header_mismatch("missing required #{Protocol::PROTOCOL_VERSION_HEADER} header")
      end
      validate_header!(headers, Protocol::METHOD_HEADER, method)

      if Protocol::NAMED_BY_PARAMS_NAME.includes?(method)
        body_name = params.try(&.tool_name)
      elsif Protocol::NAMED_BY_PARAMS_URI.includes?(method)
        body_name = params.try(&.uri)
      end
      validate_header!(headers, Protocol::NAME_HEADER, body_name) if body_name

      raise JsonRpcError.invalid_params("modern requests require a params._meta object") unless metadata
      unless metadata.is_a?(::MCProtocol::RequestMetaObject)
        raise JsonRpcError.invalid_params("params._meta.#{Protocol::META_PROTOCOL_VERSION} is required")
      end
    end

    private def self.validate_header!(headers : HTTP::Headers, key : String, expected : String) : Nil
      raw = headers[key]?
      raise JsonRpcError.header_mismatch("missing required #{key} header") unless raw
      value = key == Protocol::NAME_HEADER ? Protocol.decode_header_value(raw) : raw
      raise JsonRpcError.header_mismatch("#{key} header value is not valid Base64") unless value
      unless value == expected
        raise JsonRpcError.header_mismatch("#{key} header value #{value.inspect} does not match body value #{expected.inspect}")
      end
    end
  end
end
