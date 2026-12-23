require "http/headers"
require "./protocol"
require "./json_rpc_error"

module AmberCLI::MCP
  # Validates one message independently of every previous request.
  #
  # The checks run in the order a caller can act on them: JSON syntax, JSON-RPC
  # shape, protocol revision, mirrored headers, method, metadata. The parameters
  # of a method are decoded by its handler, so a field of one method never
  # decides about another.
  struct RequestEnvelope
    alias Id = String | Int64

    # The deepest nesting of arrays and objects a message may have. `params` is
    # kept as text on the way to its handler, and Crystal writes JSON no deeper.
    MAXIMUM_NESTING = 99_u8

    INVALID_SHAPE = "expected a JSON-RPC object with a string method and a string or integer id"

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

    # :nodoc: The part of `params` that belongs to the protocol, not to a method.
    struct ProtocolParams
      include JSON::Serializable

      struct Metadata
        include JSON::Serializable
        @[JSON::Field(key: "io.modelcontextprotocol/protocolVersion")]
        getter protocol_version : String?
      end

      @[JSON::Field(key: "_meta")]
      getter metadata : Metadata?
    end

    private struct ModernParams
      include JSON::Serializable
      @[JSON::Field(key: "_meta")]
      getter metadata : ::MCProtocol::RequestMetaObject
    end

    # The fields the `Mcp-Name` header mirrors.
    private struct MirroredParams
      include JSON::Serializable
      @[JSON::Field(key: "name")]
      getter target_name : String?
      getter uri : String?
    end

    getter id : Id?
    getter method : String
    getter params_json : String?
    getter protocol_version : String

    # Parses a message and checks the transport fields for its revision.
    def self.parse(body : String, headers : HTTP::Headers) : RequestEnvelope
      check_syntax(body)
      message = begin
        Message.from_json(body)
      rescue JSON::ParseException
        raise JsonRpcError.invalid_request(INVALID_SHAPE)
      end
      parse(message, headers)
    end

    # A field that ends too early and a field of the wrong type raise the same
    # exception while decoding, so the syntax is checked on its own first.
    private def self.check_syntax(body : String) : Nil
      raise JsonRpcError.parse_error("the body is not valid UTF-8") unless body.valid_encoding?

      parser = JSON::PullParser.new(body)
      parser.max_nesting = MAXIMUM_NESTING.to_i32
      parser.skip
      raise JsonRpcError.parse_error("unexpected text after the JSON value") unless parser.kind.eof?
    rescue ex : JSON::ParseException
      raise JsonRpcError.parse_error(ex.message.to_s)
    end

    private def self.parse(message : Message, headers : HTTP::Headers) : RequestEnvelope
      raise JsonRpcError.invalid_request("jsonrpc must be 2.0") unless message.jsonrpc == "2.0"
      method = message.method
      raise JsonRpcError.invalid_request("missing or non-string \"method\"") unless method
      check_id(message, method)

      declared_version = decode(ProtocolParams, message.params).metadata.try(&.protocol_version)
      header_version = headers[Protocol::PROTOCOL_VERSION_HEADER]?
      if method == "initialize" && declared_version.nil? && header_version != Protocol::MODERN_VERSION
        version = negotiate(message.params, header_version)
      else
        version = agreed_version(declared_version, header_version)
        check_request(method, message.params, headers, version) unless message.id.nil?
      end
      new(message.id, method, message.params, version)
    end

    # Only a notification goes without an ID. Anything else would run, or
    # silently not run, with nobody to tell.
    private def self.check_id(message : Message, method : String) : Nil
      return unless message.id.nil?

      raise JsonRpcError.invalid_request("\"id\" must not be null") if message.id_present?
      return if method.starts_with?("notifications/")

      raise JsonRpcError.invalid_request("#{method} is a request and needs an \"id\"")
    end

    # Reads the version a client proposes in its handshake and answers the one
    # this server will speak: the proposal, or the newest handshake revision when
    # the proposal is not one it supports.
    private def self.negotiate(params_json : String?, header_version : String?) : String
      raise JsonRpcError.invalid_params("initialize requires a params object") unless params_json

      proposal = decode(::MCProtocol::InitializeRequestParams, params_json).protocolVersion
      if header_version
        raise JsonRpcError.unsupported_protocol_version(header_version) unless Protocol.supported?(header_version)
        check_same_version(header_version, proposal)
      end
      Protocol.supported?(proposal) && !Protocol.modern?(proposal) ? proposal : Protocol::LATEST_LEGACY_VERSION
    end

    # Every message but a handshake names its revision in the header. Only
    # revisions older than those this server speaks did without it.
    private def self.agreed_version(declared_version : String?, header_version : String?) : String
      unless header_version
        raise JsonRpcError.header_mismatch("missing required #{Protocol::PROTOCOL_VERSION_HEADER} header")
      end
      check_same_version(header_version, declared_version) if declared_version
      raise JsonRpcError.unsupported_protocol_version(header_version) unless Protocol.supported?(header_version)
      header_version
    end

    private def self.check_same_version(header_version : String, body_version : String) : Nil
      return if header_version == body_version

      raise JsonRpcError.header_mismatch(
        "#{Protocol::PROTOCOL_VERSION_HEADER} header value #{header_version.inspect} does not match body value #{body_version.inspect}"
      )
    end

    private def self.check_request(method : String, params_json : String?, headers : HTTP::Headers, version : String) : Nil
      check_mirrored_headers(method, params_json, headers) if Protocol.modern?(version)
      raise JsonRpcError.method_not_found(method, version) unless Protocol.method?(method, version)
      check_modern_metadata(params_json) if Protocol.modern?(version)
    end

    private def self.check_modern_metadata(params_json : String?) : Nil
      metadata = decode(ProtocolParams, params_json).metadata
      raise JsonRpcError.invalid_params("modern requests require a params._meta object") unless metadata
      unless metadata.protocol_version
        raise JsonRpcError.invalid_params("params._meta.#{Protocol::META_PROTOCOL_VERSION} is required")
      end
      decode(ModernParams, params_json)
    end

    private def self.check_mirrored_headers(method : String, params_json : String?, headers : HTTP::Headers) : Nil
      check_header(headers, Protocol::METHOD_HEADER, method)

      if Protocol::NAMED_BY_PARAMS_NAME.includes?(method)
        body_name = decode(MirroredParams, params_json).target_name
      elsif Protocol::NAMED_BY_PARAMS_URI.includes?(method)
        body_name = decode(MirroredParams, params_json).uri
      end
      check_header(headers, Protocol::NAME_HEADER, body_name) if body_name
    end

    private def self.check_header(headers : HTTP::Headers, key : String, expected : String) : Nil
      raw = headers[key]?
      raise JsonRpcError.header_mismatch("missing required #{key} header") unless raw
      value = key == Protocol::NAME_HEADER ? Protocol.decode_header_value(raw) : raw
      raise JsonRpcError.header_mismatch("#{key} header value is not valid Base64") unless value
      unless value == expected
        raise JsonRpcError.header_mismatch("#{key} header value #{value.inspect} does not match body value #{expected.inspect}")
      end
    end

    # Decodes *params_json* as *type*. Absent params count as an empty object.
    # Names the field at fault in the -32602 it raises.
    protected def self.decode(type : T.class, params_json : String?) : T forall T
      T.from_json(params_json || "{}")
    rescue ex : JSON::ParseException
      raise JsonRpcError.invalid_params("invalid params.#{parameter_field(ex)}")
    end

    private def self.parameter_field(error : JSON::ParseException) : String
      return "object" unless error.is_a?(JSON::SerializableError)
      error.attribute || "object"
    end

    private def initialize(@id : Id?, @method : String, @params_json : String?, @protocol_version : String) : Nil
    end

    # Decodes the parameters as *type*, the ones the method's handler needs.
    def params(type : T.class) : T forall T
      self.class.decode(T, @params_json)
    end

    # Identifies notifications by the absence of an ID.
    def notification? : Bool
      @id.nil?
    end

    # Reports whether the stateless protocol governs this message.
    def modern? : Bool
      Protocol.modern?(@protocol_version)
    end
  end
end
