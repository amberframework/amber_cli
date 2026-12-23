require "../spec_helper"
require "file_utils"
require "http/client"
require "json"

# A directory that exists only for the duration of the block.
def with_mcp_tempdir(& : String ->) : Nil
  dir = File.join(Dir.tempdir, "amber_mcp_spec_#{Random::Secure.hex(8)}")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

# Writes a minimal Amber application into *dir* and yields its path.
#
# The fixture is written directly rather than produced by `amber new`: running
# the real generator would need a compiled binary and a `shards install`, which
# would make every tool spec depend on the network.
def with_fixture_app(name : String = "fixture_app", & : String ->) : Nil
  with_mcp_tempdir do |dir|
    app = File.join(dir, name)
    Dir.mkdir_p(File.join(app, "config"))
    Dir.mkdir_p(File.join(app, "src"))
    Dir.mkdir_p(File.join(app, "spec"))

    File.write(File.join(app, "shard.yml"), <<-YAML)
      name: #{name}
      version: 0.1.0

      dependencies:
        amber:
          github: amberframework/amber
          version: 2.0.0-beta.2
      YAML

    File.write(File.join(app, ".amber.yml"), <<-YAML)
      database: sqlite
      language: ecr
      model: none
      YAML

    File.write(File.join(app, "config", "routes.cr"), <<-CRYSTAL)
      Amber::Server.configure do |app|
        pipeline :web do
          plug Amber::Pipe::Logger.new
        end

        routes :web do
          get "/", HomeController, :index
          post "/sessions", SessionsController, :create
          resources "/posts", PostsController
        end
      end
      CRYSTAL

    yield app
  end
end

# Boots the MCP server on an ephemeral port, yields a client bound to it, and
# shuts it down afterwards.
def with_mcp_server(server : AmberCLI::MCP::Server = AmberCLI::MCP::Server.new(port: 0_u16), & : HTTP::Client, UInt16 ->) : Nil
  address = server.bind
  spawn(name: "MCP test server") { server.listen }
  # Yield to the scheduler so the accept loop is running before the first request.
  Fiber.yield

  client = HTTP::Client.new("127.0.0.1", address.port)
  begin
    yield client, server.port
  ensure
    client.close
    server.close
  end
end

# Headers a conforming 2026-07-28 client sends.
def modern_headers(method : String, name : String? = nil) : HTTP::Headers
  headers = HTTP::Headers{
    "Content-Type"         => "application/json",
    "Accept"               => "application/json, text/event-stream",
    "MCP-Protocol-Version" => "2026-07-28",
    "Mcp-Method"           => method,
  }
  headers["Mcp-Name"] = name if name
  headers
end

# The `_meta` block every modern request must carry.
def modern_meta(version : String = "2026-07-28") : MCProtocol::RequestMetaObject
  MCProtocol::RequestMetaObject.new(version, MCProtocol::ClientCapabilities.new,
    MCProtocol::Implementation.new("amber-spec", "1.0.0"))
end

# Headers a client of a handshake revision sends after the handshake. The
# handshake itself has no version header: `legacy_headers(nil)`.
def legacy_headers(version : String? = "2025-11-25") : HTTP::Headers
  headers = HTTP::Headers{
    "Content-Type" => "application/json",
    "Accept"       => "application/json, text/event-stream",
  }
  headers["MCP-Protocol-Version"] = version if version
  headers
end

# A complete `initialize` request that proposes *version*.
def handshake_body(version : String, id : Int64 | String = 1_i64) : String
  {
    jsonrpc: "2.0",
    id:      id,
    method:  "initialize",
    params:  {
      protocolVersion: version,
      capabilities:    {} of String => String,
      clientInfo:      {name: "amber-spec", version: "1.0.0"},
    },
  }.to_json
end

# A `tools/call` request in a handshake revision.
def legacy_call_body(tool_name : String, tool_arguments, id : Int64 = 1_i64) : String
  {jsonrpc: "2.0", id: id, method: "tools/call", params: {name: tool_name, arguments: tool_arguments}}.to_json
end

# Waits until the block answers true, for at most *patience*.
def eventually(patience : Time::Span = 5.seconds, & : -> Bool) : Bool
  deadline = Time.instant + patience
  until yield
    return false if Time.instant >= deadline
    sleep 10.milliseconds
  end
  true
end

# Runs the block and answers its result, or fails the example when it has not
# finished within *patience*. For steps that would wait forever if they broke.
def within(patience : Time::Span, &block : -> T) : T forall T
  finished = Channel(T | Exception).new(1)
  spawn(name: "MCP spec step") do
    finished.send(begin
      block.call
    rescue ex
      ex
    end)
  end
  select
  when result = finished.receive
    raise result if result.is_a?(Exception)
    result
  when timeout(patience)
    fail("not finished within #{patience.total_seconds.to_i} seconds")
  end
end

def parse_body(response : HTTP::Client::Response) : JSON::Any
  JSON.parse(response.body)
end
