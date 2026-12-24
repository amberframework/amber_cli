require "../core/base_command"
require "../mcp/server"

# The `mcp` command runs an MCP (Model Context Protocol) server so agents can
# inspect and scaffold Amber applications.
#
# ## Usage
# ```
# amber mcp serve [options]
# ```
#
# ## Options
# - `--host HOST` - Address to bind (default: 127.0.0.1)
# - `--port PORT` - Port to bind (default: 5757)
# - `--allow-remote` - Permit binding to a non-loopback address
# - `--allow-origin ORIGIN` - Accept requests whose Origin header names this
#   origin, for a proxy that serves the page and the endpoint under it (repeatable)
#
# ## Examples
# ```
# # Serve on the default loopback endpoint
# amber mcp serve
#
# # Serve on a different port
# amber mcp serve --port 8080
# ```
#
# ## Security
# The server has no authentication: every program that can reach the port can
# write files as the user who started it. It binds to loopback only, and refuses
# a non-loopback bind unless `--allow-remote` is given explicitly. A request
# with an `Origin` header must name the server's own address or an
# `--allow-origin` origin. Browser pages on another origin than the endpoint are
# not supported: the server answers no preflight.
module AmberCLI::Commands
  class McpCommand < AmberCLI::Core::BaseCommand
    # Raised when the requested bind would expose the server beyond this machine
    # without the operator having asked for it.
    #
    # The refusal raises rather than exiting inline so that it is a behavior
    # something can assert against; a guard whose only expression is `exit` can
    # only be tested by launching a process.
    class RemoteBindRefusedError < Exception
    end

    SUBCOMMANDS = ["serve"]

    getter host : String = AmberCLI::MCP::Server::DEFAULT_HOST
    getter port : UInt16 = AmberCLI::MCP::Server::DEFAULT_PORT
    getter? allow_remote : Bool = false
    getter list_of_allowed_origins : Array(String) = [] of String

    # Describes the transport, tools and exposure policy.
    def help_description : String
      <<-HELP
        Run an MCP server exposing Amber CLI tools to agents

        Usage: amber mcp serve [options]

        Serves the Model Context Protocol over Streamable HTTP on a single
        endpoint, POST /mcp. Both the stateless 2026-07-28 revision and the
        initialize-handshake revisions (2025-11-25, 2025-06-18) are answered on
        that endpoint; no session state is kept in either case.

        Tools:
          amber_version       Report CLI, Crystal and protocol versions
          project_info        Inspect a directory for an Amber application
          list_routes         List routes written out in config/routes.cr
          list_generators     List available generators and their arguments
          search_docs         Search the bundled documentation
          read_doc            Read one bundled documentation file
          create_new_app      Scaffold a new application (writes to disk)
          generate_component  Run a generator in an application (writes to disk)

        Security: there is no authentication. Every program that can reach the
        port can write files as you. The server binds to 127.0.0.1 and refuses a
        non-loopback bind unless --allow-remote is passed. A request with an
        Origin header must name the server's own address or an --allow-origin
        origin. Browser pages on another origin than the endpoint are not
        supported: the server answers no preflight.

        Examples:
          amber mcp serve
          amber mcp serve --port 8080
        HELP
    end

    # Registers bind options and rejects invalid ports before opening a socket.
    def setup_command_options : Nil
      option_parser.missing_option do |flag|
        exit!("#{flag} requires a value.", error: true)
      end

      option_parser.on("--host=HOST", "Address to bind (default: #{AmberCLI::MCP::Server::DEFAULT_HOST})") do |value|
        @parsed_options["host"] = value
        @host = value
      end

      option_parser.on("--port=PORT", "Port to bind (default: #{AmberCLI::MCP::Server::DEFAULT_PORT})") do |value|
        parsed = value.to_u16?
        unless parsed && (1_u16..65_535_u16).includes?(parsed)
          exit!("Invalid port '#{value}'. Expected an integer between 1 and 65535.", error: true)
        end
        @parsed_options["port"] = value
        @port = parsed
      end

      option_parser.on("--allow-remote", "Permit binding to a non-loopback address (no authentication is performed)") do
        @parsed_options["allow_remote"] = true
        @allow_remote = true
      end

      option_parser.on("--allow-origin=ORIGIN", "Accept requests whose Origin header names this origin, for a proxy that serves the page and the endpoint under it, e.g. https://mcp.example.com (repeatable)") do |value|
        begin
          AmberCLI::MCP::OriginPolicy.canonical(value)
        rescue ex : AmberCLI::MCP::OriginPolicy::InvalidOriginError
          exit!(ex.message.to_s, error: true)
        end
        @list_of_allowed_origins << value
        @parsed_options["allow_origin"] = @list_of_allowed_origins
      end

      option_parser.separator ""
      option_parser.separator "Usage: amber mcp serve [options]"
    end

    # Starts the requested MCP subcommand.
    def execute : Nil
      subcommand = remaining_arguments.first? || "serve"

      unless SUBCOMMANDS.includes?(subcommand)
        exit!("Unknown mcp subcommand '#{subcommand}'. Available: #{SUBCOMMANDS.join(", ")}", error: true)
      end

      if unexpected_argument = remaining_arguments[1]?
        exit!("Unexpected argument '#{unexpected_argument}'. Usage: amber mcp serve [options]", error: true)
      end

      serve
    end

    # Refuses a remote bind that was not asked for.
    #
    # v1 has no authentication, so a non-loopback bind publishes filesystem-writing
    # tools to every host that can reach the port. The refusal is the security
    # model, not a warning.
    def validate_bind! : Nil
      return if @allow_remote || AmberCLI::MCP::Server.loopback?(@host)

      raise RemoteBindRefusedError.new(
        "Refusing to bind #{@host}: `amber mcp serve` performs no authentication. " \
        "Binding a non-loopback address would expose create_new_app and generate_component, " \
        "which write to this machine's filesystem, to anyone who can reach this port. " \
        "Pass --allow-remote to override, and put an authenticating proxy in front of it."
      )
    end

    private def serve : Nil
      begin
        validate_bind!
      rescue ex : RemoteBindRefusedError
        exit!(ex.message.to_s, error: true)
      end

      listen(AmberCLI::MCP::Server.new(host: @host, port: @port,
        origin_policy: AmberCLI::MCP::OriginPolicy.new(@list_of_allowed_origins)))
    end

    protected def listen(server : AmberCLI::MCP::Server) : Nil
      begin
        address = server.bind
      rescue ex : Socket::Error
        exit!("Could not listen on #{@host}:#{@port}: #{ex.message}", error: true)
      end

      # Before the first message: whoever reads that the server runs may stop it.
      Process.on_terminate do
        is_first_signal = !server.closed?
        # Before the message: when the signal came because the terminal closed,
        # writing to it may wait forever.
        server.close
        begin
          info "Shutting down." if is_first_signal
        rescue IO::Error
          # The terminal is gone, so nobody can read the message.
        end
      end

      begin
        announce(server, address)
      rescue ex : IO::Error
        # The terminal closed while it was written to: the same end as its signal.
        raise ex unless ex.os_error == Errno::EIO
        server.close
      end

      server.listen unless server.closed?
    end

    private def announce(server : AmberCLI::MCP::Server, address : Socket::IPAddress) : Nil
      unless AmberCLI::MCP::Server.loopback?(@host)
        warning "Serving on #{address} with no authentication. Remote exposure is unsupported:"
        warning "there is no OAuth in this release, and every reachable client can write files."
      end

      info "Amber MCP server listening on #{server.endpoint_url}"
      info "Health check: #{server.health_url}"
      info "Protocol revisions: #{AmberCLI::MCP::Protocol::SUPPORTED_VERSIONS.join(", ")}"
      info "Press Ctrl-C to stop."
      # A program that started this server reads the address through a pipe.
      STDOUT.flush
    end
  end
end

# Register the command.
#
# The alias list is built rather than written as `[] of String`, which the parser
# reads as the start of a proc type once a second argument follows it.
AmberCLI::Core::CommandRegistry.register("mcp", Array(String).new, AmberCLI::Commands::McpCommand)
