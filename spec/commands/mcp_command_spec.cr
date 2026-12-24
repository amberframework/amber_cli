require "../spec_helper"

private class RecordedMcpExit < Exception
  getter? error : Bool

  def initialize(message : String, @error : Bool) : Nil
    super(message)
  end
end

private class RecordingMcpCommand < AmberCLI::Commands::McpCommand
  getter server : AmberCLI::MCP::Server?

  protected def listen(server : AmberCLI::MCP::Server) : Nil
    @server = server
  end

  protected def exit!(message : String = "", error : Bool = false) : NoReturn
    raise RecordedMcpExit.new(message, error)
  end
end

private class ListeningMcpCommand < AmberCLI::Commands::McpCommand
  protected def exit!(message : String = "", error : Bool = false) : NoReturn
    raise RecordedMcpExit.new(message, error)
  end
end

{% if flag?(:unix) %}
  # Closes its terminal right after the last startup message: the signal arrives,
  # and nothing can be printed any more.
  private class ClosedTerminalMcpCommand < AmberCLI::Commands::McpCommand
    getter list_of_handled_signals : Array(Signal) = [] of Signal

    protected def info(message : String) : Nil
      if message.starts_with?("Amber MCP server listening")
        @list_of_handled_signals = [Signal::HUP, Signal::INT, Signal::TERM].select(&.trap_handler?)
      elsif message.includes?("Ctrl-C")
        raise "nothing handles the signal yet" unless Signal::HUP.trap_handler?
        Process.signal(Signal::HUP, Process.pid)
        # Lets the handler run before the command goes on to serve.
        sleep 200.milliseconds
      elsif message == "Shutting down."
        raise IO::Error.from_os_error("write", Errno::EIO)
      end
    end
  end

  # Fails to print its last startup message with *print_error*.
  private class UnprintableMcpCommand < AmberCLI::Commands::McpCommand
    property print_error : Errno = Errno::EIO

    protected def info(message : String) : Nil
      raise IO::Error.from_os_error("write", @print_error) if message.includes?("Ctrl-C")
    end
  end

  # Runs the block without termination handlers and restores the earlier ones.
  private def without_termination_handlers(& : Array(Signal) ->) : Nil
    signals = [Signal::HUP, Signal::INT, Signal::TERM]
    earlier_handlers = signals.map(&.trap_handler?)
    signals.each(&.reset)
    begin
      yield signals
    ensure
      signals.zip(earlier_handlers) { |signal, handler| handler ? signal.trap(&handler) : signal.reset }
    end
  end

  private def unused_port_argument : String
    probe = TCPServer.new("127.0.0.1", 0)
    "--port=#{probe.local_address.port}"
  ensure
    probe.try(&.close)
  end
{% end %}

private def parsed_command(args : Array(String)) : AmberCLI::Commands::McpCommand
  command = RecordingMcpCommand.new("mcp")
  command.option_parser.unknown_args do |unknown_args, _|
    command.remaining_arguments.concat(unknown_args)
  end
  command.option_parser.parse(args)
  command
end

describe AmberCLI::Commands::McpCommand do
  describe "registration" do
    it "is reachable as `amber mcp`" do
      AmberCLI::Core::CommandRegistry.find_command("mcp").should eq(AmberCLI::Commands::McpCommand)
    end
  end

  describe "#setup_command_options" do
    it "defaults to the loopback endpoint on port 5757" do
      command = parsed_command(["serve"])

      command.host.should eq("127.0.0.1")
      command.port.should eq(5757)
      command.allow_remote?.should be_false
      command.remaining_arguments.should eq(["serve"])
    end

    it "accepts --host and --port" do
      command = parsed_command(["serve", "--host=127.0.0.1", "--port=9999"])

      command.host.should eq("127.0.0.1")
      command.port.should eq(9999)
    end

    it "collects every --allow-origin" do
      parsed_command(["serve"]).list_of_allowed_origins.should be_empty
      parsed_command(["--allow-origin=https://a.example", "--allow-origin", "http://b.example:81"])
        .list_of_allowed_origins.should eq(["https://a.example", "http://b.example:81"])
    end

    it "accepts --allow-remote" do
      parsed_command(["serve", "--allow-remote"]).allow_remote?.should be_true
    end

    context "at the boundary" do
      it "accepts both ends of the nonzero UInt16 range" do
        parsed_command(["--port=1"]).port.should eq(1_u16)
        parsed_command(["--port=65535"]).port.should eq(UInt16::MAX)
        parsed_command(["--port=65535"]).port.should be_a(UInt16)
      end
    end

    context "just past the boundary" do
      it "rejects zero, overflow, malformed and missing ports" do
        ["0", "65536", "-1", "1.5", ""].each do |port|
          error = expect_raises(RecordedMcpExit) { parsed_command(["--port=#{port}"]) }
          error.message.should eq("Invalid port '#{port}'. Expected an integer between 1 and 65535.")
          error.error?.should be_true
        end
        ["--port", "--host", "--allow-origin"].each do |option|
          error = expect_raises(RecordedMcpExit, "#{option} requires a value.") { parsed_command([option]) }
          error.error?.should be_true
        end
      end

      it "rejects an origin that is no web origin" do
        error = expect_raises(RecordedMcpExit) { parsed_command(["--allow-origin=mcp.example.com"]) }
        error.message.should eq(%(Invalid origin "mcp.example.com". Expected http://HOST[:PORT] or https://HOST[:PORT].))
        error.error?.should be_true
      end
    end
  end

  describe "#validate_bind!" do
    it "allows the default host" do
      parsed_command(["serve"]).validate_bind!.should be_nil
    end

    context "at the boundary" do
      it "accepts only loopback names and literals including the entire 127/8 range" do
        ["127.0.0.0", "127.0.0.1", "127.0.0.2", "127.255.255.255", "localhost", "::1", "[::1]"].each do |host|
          parsed_command(["--host=#{host}"]).validate_bind!.should be_nil
        end
      end
    end

    context "just past the boundary" do
      it "requires explicit opt-in for wildcards, LAN addresses, other names and malformed literals" do
        hosts = %w[0.0.0.0 :: * 192.168.1.10 10.0.0.5 8.8.8.8 example.com 126.255.255.255 128.0.0.0 127.0.0.256 127.0.00.1 127.1 127.0.0.1.example ::ffff:127.0.0.1]
        (hosts << "").each do |host|
          command = parsed_command(["--host=#{host}"])
          error = expect_raises(AmberCLI::Commands::McpCommand::RemoteBindRefusedError) { command.validate_bind! }
          error.message.should eq(
            "Refusing to bind #{host}: `amber mcp serve` performs no authentication. " \
            "Binding a non-loopback address would expose create_new_app and generate_component, " \
            "which write to this machine's filesystem, to anyone who can reach this port. " \
            "Pass --allow-remote to override, and put an authenticating proxy in front of it."
          )
          parsed_command(["--host=#{host}", "--allow-remote"]).validate_bind!
        end
      end
    end
  end
end

describe AmberCLI::Commands::McpCommand do
  describe "#execute" do
    it "defaults to serve" do
      command = RecordingMcpCommand.new("mcp")
      command.execute
      command.server.try(&.endpoint_url).should eq("http://127.0.0.1:5757/mcp")
    end

    context "at the boundary" do
      it "passes an explicit remote override to serve" do
        command = RecordingMcpCommand.new("mcp")
        command.parse_and_execute(["serve", "--host=0.0.0.0", "--allow-remote"])
        command.server.try(&.host).should eq("0.0.0.0")
      end
    end

    context "just past the boundary" do
      it "stops before listening on invalid input" do
        command = RecordingMcpCommand.new("mcp")
        expect_raises(RecordedMcpExit, "Unknown mcp subcommand 'start'. Available: serve") { command.parse_and_execute(["start"]) }
        command.server.should be_nil
        extra = RecordingMcpCommand.new("mcp")
        error = expect_raises(RecordedMcpExit, "Unexpected argument 'extra'. Usage: amber mcp serve [options]") { extra.parse_and_execute(["serve", "extra"]) }
        error.error?.should be_true
        extra.server.should be_nil
        remote = RecordingMcpCommand.new("mcp")
        expect_raises(RecordedMcpExit, /Refusing to bind 10.0.0.5/) { remote.parse_and_execute(["serve", "--host=10.0.0.5"]) }
        remote.server.should be_nil
      end
    end
  end

  {% if flag?(:unix) %}
    describe "a terminal that closes while the server starts" do
      it "ends the command in order once the first message is out" do
        without_termination_handlers do |signals|
          command = ClosedTerminalMcpCommand.new("mcp")
          command.parse_and_execute(["serve", unused_port_argument])
          command.list_of_handled_signals.should eq(signals)
        end
      end

      it "ends the command in order when a message can no longer be written" do
        without_termination_handlers do
          UnprintableMcpCommand.new("mcp").parse_and_execute(["serve", unused_port_argument]).should be_nil
        end
      end

      it "reports any other failure to write" do
        without_termination_handlers do
          command = UnprintableMcpCommand.new("mcp")
          command.print_error = Errno::ENOSPC
          error = expect_raises(IO::Error) { command.parse_and_execute(["serve", unused_port_argument]) }
          error.os_error.should eq(Errno::ENOSPC)
        end
      end
    end
  {% end %}

  describe "a port that is taken" do
    it "explains an address it cannot have" do
      taken = TCPServer.new("127.0.0.1", 0)
      begin
        command = ListeningMcpCommand.new("mcp")
        error = expect_raises(RecordedMcpExit) { command.parse_and_execute(["serve", "--port=#{taken.local_address.port}"]) }
        error.message.to_s.should start_with("Could not listen on 127.0.0.1:#{taken.local_address.port}: ")
        error.error?.should be_true
      ensure
        taken.close
      end
    end
  end
end
