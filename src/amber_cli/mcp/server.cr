# :nodoc:
require "http/server"
require "json"
require "./protocol"
require "./json_rpc_error"
require "./request_envelope"
require "./dispatcher"
require "./origin_policy"

module AmberCLI::MCP
  # Streamable HTTP transport for the Amber MCP server.
  #
  # One endpoint, `POST /mcp`, answering each request independently with one JSON
  # object. No session is ever created: no `Mcp-Session-Id` is minted or echoed,
  # `Last-Event-ID` is ignored, and every other method on the endpoint is
  # refused. Both eras are served on the same endpoint: a client that opens with
  # `initialize` gets the classic lifecycle, one that sends header-versioned
  # 2026-07-28 requests is served statelessly, and neither path retains anything
  # between requests.
  #
  # The `Accept` header has no influence. Every MCP client has to take
  # `application/json`, and no answer here has parts that could be streamed;
  # RFC 9110, section 12.5.1, lets a server that has one representation send it.
  class Server
    DEFAULT_HOST = "127.0.0.1"
    DEFAULT_PORT = 5757_u16

    ENDPOINT_PATH = "/mcp"
    HEALTH_PATH   = "/healthz"

    # Ceiling on a request body. A tool call is a small JSON object; anything
    # larger is a mistake or an attempt to exhaust memory.
    MAX_BODY_BYTES = 4_u32 * 1024_u32 * 1024_u32

    # How long a request body may take to arrive.
    BODY_DEADLINE = 30.seconds

    # How long a connection may stay silent, between requests or inside one, and
    # how long a client may leave an answer unread.
    CONNECTION_TIMEOUT = 60.seconds

    # How long `listen` waits, once it has ended the running commands, for the
    # requests that were already admitted.
    SHUTDOWN_LIMIT = 5.seconds

    LOOPBACK_NAMES = {"localhost", "::1", "[::1]"}

    # Gives every accepted connection its timeouts.
    private class Listener < TCPServer
      # Listens on *host* and *port*; *connection_timeout* applies to each read
      # and write of a connection.
      def initialize(host : String, port : Int32, @connection_timeout : Time::Span)
        super(host, port)
      end

      def accept? : TCPSocket?
        socket = super
        if socket
          socket.read_timeout = @connection_timeout
          socket.write_timeout = @connection_timeout
        end
        socket
      end
    end

    getter host : String
    getter port : UInt16
    getter dispatcher : Dispatcher
    @active_requests : UInt32 = 0_u32
    @stopping : Bool = false

    # Accepts only literal loopback addresses and the reserved localhost name.
    def self.loopback?(host : String) : Bool
      LOOPBACK_NAMES.includes?(host.downcase) || (host.starts_with?("127.") && Socket::IPAddress.valid_v4?(host))
    end

    # Creates an unbound server. A zero port asks the operating system to choose.
    def initialize(
      @host : String = DEFAULT_HOST,
      @port : UInt16 = DEFAULT_PORT,
      @origin_policy : OriginPolicy = OriginPolicy.new,
      @dispatcher : Dispatcher = Dispatcher.new,
      @body_deadline : Time::Span = BODY_DEADLINE,
      @connection_timeout : Time::Span = CONNECTION_TIMEOUT,
    ) : Nil
      @host = "::1" if @host == "[::1]"
      @server = HTTP::Server.new { |context| handle(context) }
    end

    # Binds the listening socket and returns the address actually assigned.
    #
    # Binding is separate from listening so a caller — a spec, in practice — can
    # ask for port 0, learn the ephemeral port the kernel chose, and only then
    # start serving.
    def bind : Socket::IPAddress
      listener = Listener.new(@host, @port.to_i32, @connection_timeout)
      begin
        @server.bind(listener)
      rescue ex
        listener.close
        raise ex
      end
      address = listener.local_address
      @port = address.port.to_u16
      address
    end

    # Serves until `close`, then ends the commands that still run and waits for
    # the requests that started them. Blocks the calling fiber.
    def listen : Nil
      @server.listen
    ensure
      @stopping = true
      @dispatcher.registry.close
      wait_for_active_requests
    end

    # Stops accepting requests. Calling it again is harmless.
    def close : Nil
      return if @stopping

      @stopping = true
      @server.close
    end

    # Reports whether the listener has closed.
    def closed? : Bool
      @server.closed?
    end

    # Returns the URL advertised at startup.
    def endpoint_url : String
      "#{base_url}#{ENDPOINT_PATH}"
    end

    # Returns the URL that answers `ok` while the server runs.
    def health_url : String
      "#{base_url}#{HEALTH_PATH}"
    end

    private def base_url : String
      displayed_host = @host.includes?(':') ? "[#{@host}]" : @host
      "http://#{displayed_host}:#{@port}"
    end

    private def wait_for_active_requests : Nil
      deadline = Time.instant + SHUTDOWN_LIMIT
      while @active_requests > 0 && Time.instant < deadline
        sleep 10.milliseconds
      end
    end

    # Answers one request. The answer is flushed before the request stops being
    # active, so a shutdown that waits for it does not cut it off.
    private def handle(context : HTTP::Server::Context) : Nil
      @active_requests += 1
      begin
        route(context)
        # The rest of an unread body would be taken for the next request, so the
        # connection ends here, and the client is told.
        context.response.headers["Connection"] = "close" if context.request.body
        context.response.flush
      ensure
        @active_requests -= 1
      end
    end

    # Every path and method passes the origin policy first.
    private def route(context : HTTP::Server::Context) : Nil
      request = context.request
      unless @origin_policy.allows?(request.headers["Origin"]?, @host, @port)
        return respond_forbidden(context)
      end

      case {request.method, request.path}
      when {"GET", HEALTH_PATH}
        respond(context, HTTP::Status::OK, "text/plain", "ok")
      when {"POST", ENDPOINT_PATH}
        handle_endpoint(context)
      when {_, ENDPOINT_PATH}
        # 2025-03-26..2025-11-25 used GET for a standalone SSE stream and DELETE
        # to end a session. This server offers neither, nor any other method.
        context.response.headers["Allow"] = "POST"
        respond(context, HTTP::Status::METHOD_NOT_ALLOWED, "text/plain", "Only POST is supported on #{ENDPOINT_PATH}.")
      else
        respond(context, HTTP::Status::NOT_FOUND, "text/plain", "Not found. The MCP endpoint is POST #{ENDPOINT_PATH}.")
      end
    end

    private def handle_endpoint(context : HTTP::Server::Context) : Nil
      body = read_body(context.request)
      envelope = RequestEnvelope.parse(body, context.request.headers)
      if @stopping
        raise JsonRpcError.internal_error("the server is shutting down", HTTP::Status::SERVICE_UNAVAILABLE)
      end

      outcome = @dispatcher.dispatch(envelope)
      if payload = outcome.body
        respond(context, outcome.status, "application/json", payload)
      else
        context.response.status = outcome.status
        context.response.content_length = 0
      end
    rescue error : JsonRpcError
      # Only re-read a rejected message if validation failed before dispatch.
      id = envelope ? envelope.id : body.try { |raw| peek_id(raw) }
      respond_error(context, error, id)
    end

    private struct Correlation
      include JSON::Serializable
      getter id : RequestEnvelope::Id?
    end

    private def peek_id(body : String) : RequestEnvelope::Id?
      Correlation.from_json(body).id
    rescue JSON::ParseException
      nil
    end

    private def respond_forbidden(context : HTTP::Server::Context) : Nil
      error = ::MCProtocol::Errors::InvalidRequestError.new("Origin not allowed")
      respond_error(context, JsonRpcError.new(error, HTTP::Status::FORBIDDEN), nil)
    end

    private def respond_error(context : HTTP::Server::Context, error : JsonRpcError, id : RequestEnvelope::Id?) : Nil
      respond(context, error.http_status, "application/json", error.to_response(id))
    end

    # A `HEAD` answer carries the length of the body it leaves out.
    private def respond(context : HTTP::Server::Context, status : HTTP::Status, content_type : String, body : String) : Nil
      context.response.status = status
      context.response.content_type = content_type
      context.response.content_length = body.bytesize
      context.response.print body unless context.request.method == "HEAD"
    end

    # Reads the body in a fiber of its own, so a client that stops sending, or
    # sends one byte at a time, holds the request no longer than the deadline.
    # A body read to its end is taken off *request*; `handle` closes the
    # connection of any other, which ends that fiber.
    private def read_body(request : HTTP::Request) : String
      io = request.body
      raise JsonRpcError.invalid_request("empty request body") unless io

      if (length = request.content_length) && length > MAX_BODY_BYTES
        raise body_too_large
      end

      arrival = Channel(String | IO::Error).new(1)
      spawn(name: "MCP request body") do
        # Chunked requests have no Content-Length. Stop at the first excess byte.
        arrival.send(begin
          IO::Sized.new(io, MAX_BODY_BYTES + 1_u32).gets_to_end
        rescue ex : IO::Error
          ex
        end)
      end

      body = select
      when arrived = arrival.receive
        request.body = nil if arrived.is_a?(String) && arrived.bytesize <= MAX_BODY_BYTES
        arrived
      when timeout(@body_deadline)
        raise JsonRpcError.invalid_request(
          "the request body did not arrive within #{@body_deadline.total_seconds.to_i} seconds", HTTP::Status::REQUEST_TIMEOUT)
      end

      raise JsonRpcError.invalid_request("the request body could not be read: #{body.message}") if body.is_a?(IO::Error)
      raise JsonRpcError.invalid_request("empty request body") if body.empty?
      raise body_too_large if body.bytesize > MAX_BODY_BYTES

      body
    end

    private def body_too_large : JsonRpcError
      JsonRpcError.invalid_request("request body exceeds #{MAX_BODY_BYTES} bytes")
    end
  end
end
