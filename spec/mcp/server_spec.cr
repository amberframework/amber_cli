require "./spec_helper"

describe AmberCLI::MCP::Server do
  describe "classic 2025-11-25 flow" do
    it "completes initialize -> initialized -> tools/list -> tools/call" do
      with_mcp_server do |client|
        initialize_response = client.post(
          "/mcp",
          headers: legacy_headers,
          body: {
            jsonrpc: "2.0",
            id:      1,
            method:  "initialize",
            params:  {
              protocolVersion: "2025-11-25",
              capabilities:    {} of String => String,
              clientInfo:      {name: "claude-desktop-spec", version: "1.0.0"},
            },
          }.to_json
        )

        initialize_response.status_code.should eq(200)
        initialize_response.headers["Content-Type"].should eq("application/json")

        body = parse_body(initialize_response)
        body["jsonrpc"].as_s.should eq("2.0")
        body["id"].as_i.should eq(1)
        body["result"]["protocolVersion"].as_s.should eq("2025-11-25")
        body["result"]["serverInfo"]["name"].as_s.should eq("amber-cli")
        body["result"]["serverInfo"]["version"].as_s.should eq(AmberCLI::VERSION)
        body["result"]["capabilities"]["tools"].should_not be_nil
        # `resultType` belongs to 2026-07-28; a legacy result must not carry it.
        body["result"]["resultType"]?.should be_nil

        initialized = client.post(
          "/mcp",
          headers: legacy_headers,
          body: {jsonrpc: "2.0", method: "notifications/initialized"}.to_json
        )
        initialized.status_code.should eq(202)
        initialized.body.should be_empty

        list_response = client.post(
          "/mcp",
          headers: legacy_headers,
          body: {jsonrpc: "2.0", id: 2, method: "tools/list", params: {} of String => String}.to_json
        )
        list_response.status_code.should eq(200)

        tools = parse_body(list_response)["result"]["tools"].as_a
        names = tools.map(&.["name"].as_s)
        names.should contain("amber_version")
        names.should contain("project_info")
        names.should contain("list_routes")
        names.should contain("list_generators")
        names.should contain("search_docs")
        names.should contain("read_doc")
        names.should contain("create_new_app")
        names.should contain("generate_component")

        call_response = client.post(
          "/mcp",
          headers: legacy_headers,
          body: {
            jsonrpc: "2.0",
            id:      3,
            method:  "tools/call",
            params:  {name: "amber_version", arguments: {} of String => String},
          }.to_json
        )
        call_response.status_code.should eq(200)

        result = parse_body(call_response)["result"]
        result["isError"]?.try(&.as_bool?).should be_falsey
        result["content"][0]["type"].as_s.should eq("text")
        result["content"][0]["text"].as_s.should contain(AmberCLI::VERSION)
        result["structuredContent"]["cliVersion"].as_s.should eq(AmberCLI::VERSION)
      end
    end

    it "does not mint a session id" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: legacy_headers,
          body: {
            jsonrpc: "2.0",
            id:      1,
            method:  "initialize",
            params:  {protocolVersion: "2025-11-25", capabilities: {} of String => String},
          }.to_json
        )

        response.headers["Mcp-Session-Id"]?.should be_nil
      end
    end
  end

  describe "stateless 2026-07-28 flow" do
    it "serves tools/call with no prior initialize" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("tools/call", "amber_version"),
          body: {
            jsonrpc: "2.0",
            id:      7,
            method:  "tools/call",
            params:  {
              name:      "amber_version",
              arguments: {} of String => String,
              _meta:     modern_meta,
            },
          }.to_json
        )

        response.status_code.should eq(200)
        body = parse_body(response)
        body["id"].as_i.should eq(7)
        # REQUIRED on every 2026-07-28 result.
        body["result"]["resultType"].as_s.should eq("complete")
        body["result"]["_meta"]["io.modelcontextprotocol/serverInfo"]["name"].as_s.should eq("amber-cli")
        body["result"]["content"][0]["text"].as_s.should contain("Amber CLI")
      end
    end

    it "answers server/discover with every supported version and cache hints" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("server/discover"),
          body: {
            jsonrpc: "2.0",
            id:      1,
            method:  "server/discover",
            params:  {_meta: modern_meta},
          }.to_json
        )

        response.status_code.should eq(200)
        result = parse_body(response)["result"]
        result["supportedVersions"].as_a.map(&.as_s).should eq(["2026-07-28", "2025-11-25", "2025-06-18"])
        result["resultType"].as_s.should eq("complete")
        result["cacheScope"].as_s.should eq("public")
        result["ttlMs"].as_i64.should be > 0
        result["capabilities"]["tools"].should_not be_nil
      end
    end

    it "puts cache hints on tools/list" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("tools/list"),
          body: {jsonrpc: "2.0", id: 2, method: "tools/list", params: {_meta: modern_meta}}.to_json
        )

        result = parse_body(response)["result"]
        result["resultType"].as_s.should eq("complete")
        result["ttlMs"].as_i64.should eq(3_600_000)
        result["cacheScope"].as_s.should eq("public")
      end
    end

    it "rejects a request whose Mcp-Method header disagrees with the body" do
      with_mcp_server do |client|
        headers = modern_headers("tools/list")
        response = client.post(
          "/mcp",
          headers: headers,
          body: {
            jsonrpc: "2.0",
            id:      3,
            method:  "tools/call",
            params:  {name: "amber_version", arguments: {} of String => String, _meta: modern_meta},
          }.to_json
        )

        response.status_code.should eq(400)
        parse_body(response)["error"]["code"].as_i.should eq(-32020)
      end
    end

    it "rejects a request whose Mcp-Name header disagrees with the body" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("tools/call", "project_info"),
          body: {
            jsonrpc: "2.0",
            id:      4,
            method:  "tools/call",
            params:  {name: "amber_version", arguments: {} of String => String, _meta: modern_meta},
          }.to_json
        )

        response.status_code.should eq(400)
        error = parse_body(response)["error"]
        error["code"].as_i.should eq(-32020)
        error["message"].as_s.should contain("Mcp-Name")
      end
    end

    it "rejects a modern request missing the required _meta fields" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("tools/list"),
          body: {jsonrpc: "2.0", id: 5, method: "tools/list", params: {} of String => String}.to_json
        )

        response.status_code.should eq(400)
        parse_body(response)["error"]["code"].as_i.should eq(-32602)
      end
    end

    it "accepts a Base64 sentinel encoded Mcp-Name" do
      with_mcp_server do |client|
        headers = modern_headers("tools/call")
        headers["Mcp-Name"] = "=?base64?#{Base64.strict_encode("amber_version")}?="

        response = client.post(
          "/mcp",
          headers: headers,
          body: {
            jsonrpc: "2.0",
            id:      6,
            method:  "tools/call",
            params:  {name: "amber_version", arguments: {} of String => String, _meta: modern_meta},
          }.to_json
        )

        response.status_code.should eq(200)
      end
    end

    it "returns 404 with -32601 for an unimplemented method" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("resources/list"),
          body: {jsonrpc: "2.0", id: 8, method: "resources/list", params: {_meta: modern_meta}}.to_json
        )

        response.status_code.should eq(404)
        parse_body(response)["error"]["code"].as_i.should eq(-32601)
      end
    end
  end

  describe "version negotiation" do
    it "rejects an unknown protocol version with -32022 and lists what it supports" do
      with_mcp_server do |client|
        headers = legacy_headers
        headers["MCP-Protocol-Version"] = "1900-01-01"

        response = client.post(
          "/mcp",
          headers: headers,
          body: {jsonrpc: "2.0", id: 9, method: "tools/list", params: {} of String => String}.to_json
        )

        response.status_code.should eq(400)
        error = parse_body(response)["error"]
        error["code"].as_i.should eq(-32022)
        error["data"]["requested"].as_s.should eq("1900-01-01")
        error["data"]["supported"].as_a.map(&.as_s).should eq(["2026-07-28", "2025-11-25", "2025-06-18"])
      end
    end

    it "rejects a version that the shard names but no longer negotiates" do
      with_mcp_server do |client|
        headers = legacy_headers
        headers["MCP-Protocol-Version"] = "2025-03-26"

        response = client.post(
          "/mcp",
          headers: headers,
          body: {jsonrpc: "2.0", id: 10, method: "tools/list", params: {} of String => String}.to_json
        )

        response.status_code.should eq(400)
        parse_body(response)["error"]["code"].as_i.should eq(-32022)
      end
    end

    it "rejects a header that disagrees with the body version" do
      with_mcp_server do |client|
        headers = modern_headers("tools/list")
        headers["MCP-Protocol-Version"] = "2025-11-25"

        response = client.post(
          "/mcp",
          headers: headers,
          body: {jsonrpc: "2.0", id: 11, method: "tools/list", params: {_meta: modern_meta}}.to_json
        )

        response.status_code.should eq(400)
        parse_body(response)["error"]["code"].as_i.should eq(-32020)
      end
    end

    it "answers initialize on the newest handshake revision when asked for the stateless one" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: legacy_headers,
          body: {
            jsonrpc: "2.0",
            id:      12,
            method:  "initialize",
            params:  {protocolVersion: "2026-07-28", capabilities: {} of String => String},
          }.to_json
        )

        response.status_code.should eq(200)
        parse_body(response)["result"]["protocolVersion"].as_s.should eq("2025-11-25")
      end
    end
  end

  describe "transport rules" do
    it "refuses GET on the MCP endpoint" do
      with_mcp_server do |client|
        response = client.get("/mcp")
        response.status_code.should eq(405)
        response.body.should eq("Only POST is supported on /mcp.")
        response.headers["Allow"].should eq("POST")
      end
    end

    it "refuses DELETE on the MCP endpoint" do
      with_mcp_server do |client|
        response = client.delete("/mcp")
        response.status_code.should eq(405)
        response.body.should eq("Only POST is supported on /mcp.")
        response.headers["Allow"].should eq("POST")
      end
    end

    it "refuses every other method on the MCP endpoint" do
      ["PUT", "PATCH", "OPTIONS", "HEAD"].each do |method|
        with_mcp_server do |client|
          response = client.exec(method, "/mcp")
          response.status_code.should eq(405)
          response.headers["Allow"].should eq("POST")
          response.body.should eq(method == "HEAD" ? "" : "Only POST is supported on /mcp.")
        end
      end
    end

    it "accepts a loopback origin in any letter case" do
      with_mcp_server do |client|
        response = client.post("/mcp", headers: HTTP::Headers{"Origin" => "http://LOCALHOST:3000"},
          body: {jsonrpc: "2.0", id: 1, method: "ping"}.to_json)
        response.status_code.should eq(200)
      end
    end

    it "returns structured content as an object from the tools that list things" do
      with_fixture_app do |app|
        with_mcp_server do |client|
          {
            {"list_routes", {"path" => app}, "routes"},
            {"read_doc", {} of String => String, "documents"},
          }.each do |tool, tool_arguments, key|
            response = client.post("/mcp", headers: legacy_headers, body: {
              jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: tool, arguments: tool_arguments},
            }.to_json)
            response.status_code.should eq(200)
            parse_body(response)["result"]["structuredContent"][key].as_a.should_not be_empty
          end
        end
      end
    end

    it "serves the health check" do
      with_mcp_server do |client|
        response = client.get("/healthz")
        response.status_code.should eq(200)
        response.body.should eq("ok")
      end
    end

    it "wraps the response in SSE when the client asks only for an event stream" do
      with_mcp_server do |client|
        headers = modern_headers("tools/list")
        headers["Accept"] = "text/event-stream"

        response = client.post(
          "/mcp",
          headers: headers,
          body: {jsonrpc: "2.0", id: 13, method: "tools/list", params: {_meta: modern_meta}}.to_json
        )

        response.status_code.should eq(200)
        response.headers["Content-Type"].should eq("text/event-stream")
        response.headers["X-Accel-Buffering"].should eq("no")
        response.body.should start_with("event: message\ndata: ")

        payload = JSON.parse(response.body.lines[1].lchop("data: "))
        payload["result"]["tools"].as_a.size.should eq(8)
      end
    end

    it "returns JSON when the client accepts both, as conforming clients do" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("tools/list"),
          body: {jsonrpc: "2.0", id: 14, method: "tools/list", params: {_meta: modern_meta}}.to_json
        )

        response.headers["Content-Type"].should eq("application/json")
      end
    end

    it "ignores a session id from an older client instead of echoing it" do
      with_mcp_server do |client|
        headers = legacy_headers
        headers["Mcp-Session-Id"] = "abc123"

        response = client.post(
          "/mcp",
          headers: headers,
          body: {jsonrpc: "2.0", id: 15, method: "tools/list", params: {} of String => String}.to_json
        )

        response.status_code.should eq(200)
        response.headers["Mcp-Session-Id"]?.should be_nil
      end
    end

    it "rejects a cross-origin browser request" do
      with_mcp_server do |client|
        headers = legacy_headers
        headers["Origin"] = "https://evil.example.com"

        response = client.post(
          "/mcp",
          headers: headers,
          body: {jsonrpc: "2.0", id: 16, method: "tools/list", params: {} of String => String}.to_json
        )

        response.status_code.should eq(403)
      end
    end

    it "accepts a localhost origin" do
      with_mcp_server do |client, port|
        headers = legacy_headers
        headers["Origin"] = "http://localhost:#{port}"

        response = client.post(
          "/mcp",
          headers: headers,
          body: {jsonrpc: "2.0", id: 17, method: "tools/list", params: {} of String => String}.to_json
        )

        response.status_code.should eq(200)
      end
    end

    it "reports a malformed body as a parse error" do
      with_mcp_server do |client|
        response = client.post("/mcp", headers: legacy_headers, body: "{not json")
        response.status_code.should eq(400)
        parse_body(response)["error"]["code"].as_i.should eq(-32700)
      end
    end

    it "correlates an error response with the request id" do
      with_mcp_server do |client|
        response = client.post(
          "/mcp",
          headers: modern_headers("tools/list"),
          body: {jsonrpc: "2.0", id: 99, method: "tools/list", params: {} of String => String}.to_json
        )

        response.status_code.should eq(400)
        parse_body(response)["id"].as_i.should eq(99)
      end
    end
  end
end

# Records whether the server closed it.
private class ClosingTool < AmberCLI::MCP::BaseTool
  getter? closed : Bool = false

  def name : String
    "closing"
  end

  def title : String
    "Closing"
  end

  def description : String
    "Records its own close."
  end

  def input_schema : MCProtocol::ToolInputSchema
    schema({} of String => Property, [] of String)
  end

  def call(arguments : AmberCLI::MCP::ToolArguments) : AmberCLI::MCP::ToolOutcome
    AmberCLI::MCP::ToolOutcome.new("")
  end

  def close : Nil
    @closed = true
  end
end

private def ping_body(size : UInt32) : String
  %({"jsonrpc":"2.0","id":1,"method":"ping"}).ljust(size.to_i32)
end

describe AmberCLI::MCP::Server do
  describe ".new" do
    it "keeps the requested port until it binds and retains the assigned port after close" do
      server = AmberCLI::MCP::Server.new(port: 0_u16)
      server.port.should eq(0_u16)
      server.closed?.should be_false
      address = server.bind
      begin
        server.port.should be > 0_u16
        server.port.should eq(address.port.to_u16)
        server.closed?.should be_false
      ensure
        server.close
      end
      server.closed?.should be_true
      server.port.should eq(address.port.to_u16)
    end

    context "at the boundary" do
      it "accepts exactly four MiB with and without Content-Length" do
        limit = AmberCLI::MCP::Server::MAX_BODY_BYTES
        limit.should be_a(UInt32)
        limit.should eq(4_194_304_u32)
        body = ping_body(limit)
        with_mcp_server do |client|
          client.post("/mcp", body: body).status_code.should eq(200)
          client.post("/mcp", body: IO::Sized.new(IO::Memory.new(body), body.bytesize)).status_code.should eq(200)
        end
      end

      it "uses JSON for a missing Accept or wildcard and SSE only for an accepted stream" do
        with_mcp_server do |client|
          [nil, "text/event-stream, */*", "text/event-stream;q=0", "text/event-stream-extra", "application/json"].each do |accept|
            headers = HTTP::Headers.new
            headers["Accept"] = accept if accept
            response = client.post("/mcp", headers: headers, body: ping_body(64_u32))
            response.headers["Content-Type"].should eq("application/json")
            parse_body(response)["id"].should eq(1)
          end
          headers = HTTP::Headers{"Accept" => "TEXT/EVENT-STREAM, application/json;q=0"}
          response = client.post("/mcp", headers: headers, body: ping_body(64_u32))
          response.headers["Content-Type"].should eq("text/event-stream")
          response.headers["Cache-Control"].should eq("no-cache")
          response.body.should end_with("\n\n")
        end
      end
    end

    context "just past the boundary" do
      it "refuses an oversize Content-Length before reading the payload" do
        with_mcp_server do |_, port|
          TCPSocket.open("127.0.0.1", port) do |socket|
            socket.read_timeout = 5.seconds
            socket << "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4194305\r\nConnection: close\r\n\r\n"
            socket.flush
            response = HTTP::Client::Response.from_io(socket)
            response.status_code.should eq(400)
            parse_body(response)["error"]["message"].should eq("Invalid Request: request body exceeds 4194304 bytes")
          end
        end
      end

      it "rejects the first excess byte and a missing body with null IDs" do
        body = ping_body(AmberCLI::MCP::Server::MAX_BODY_BYTES + 1_u32)
        [IO::Sized.new(IO::Memory.new(body), body.bytesize), ""].each do |payload|
          with_mcp_server do |client|
            response = client.post("/mcp", body: payload)
            response.status_code.should eq(400)
            reply = parse_body(response)
            reply["id"].raw.should be_nil
            reply["error"]["code"].should eq(-32600)
            detail = payload == "" ? "empty request body" : "request body exceeds 4194304 bytes"
            reply["error"]["message"].should eq("Invalid Request: #{detail}")
          end
        end
      end

      it "refuses foreign or malformed origins before parsing the body" do
        ["https://localhost.example", "http://127.0.0.1.example", "null", "https://user@localhost", "file://localhost", "http://localhost/path"].each do |origin|
          with_mcp_server do |client|
            response = client.post("/mcp", headers: HTTP::Headers{"Origin" => origin}, body: "{}")
            response.status_code.should eq(403)
            reply = parse_body(response)
            reply["id"].raw.should be_nil
            reply["error"]["code"].should eq(-32600)
            reply["error"]["message"].should eq("Origin not allowed")
          end
        end
      end
    end
  end

  describe "#listen" do
    it "serves until close, then closes the tools" do
      tool = ClosingTool.new
      registry = AmberCLI::MCP::ToolRegistry.new
      registry.register(tool)
      server = AmberCLI::MCP::Server.new(port: 0_u16, dispatcher: AmberCLI::MCP::Dispatcher.new(registry))
      address = server.bind
      stopped = Channel(Nil).new(1)
      spawn(name: "MCP listening server") do
        server.listen
        stopped.send(nil)
      end
      HTTP::Client.get("http://127.0.0.1:#{address.port}/healthz").body.should eq("ok")
      tool.closed?.should be_false
      server.close
      stopped.receive
      tool.closed?.should be_true
    end

    context "at the boundary" do
      it "stops cleanly with no tools registered" do
        server = AmberCLI::MCP::Server.new(port: 0_u16, dispatcher: AmberCLI::MCP::Dispatcher.new(AmberCLI::MCP::ToolRegistry.new))
        server.bind
        stopped = Channel(Nil).new(1)
        spawn(name: "MCP empty server") do
          server.listen
          stopped.send(nil)
        end
        Fiber.yield
        server.close
        stopped.receive.should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses to serve again after close" do
        server = AmberCLI::MCP::Server.new(port: 0_u16)
        server.bind
        server.close
        expect_raises(Exception, "Can't re-start closed server") { server.listen }
      end
    end
  end

  describe ".loopback?" do
    it "recognizes localhost" do
      AmberCLI::MCP::Server.loopback?("localhost").should be_true
    end

    context "at the boundary" do
      it "includes the last IPv4 loopback address" do
        AmberCLI::MCP::Server.loopback?("127.255.255.255").should be_true
      end
    end

    context "just past the boundary" do
      it "refuses hosts beyond the address range and an empty host" do
        AmberCLI::MCP::Server.loopback?("128.0.0.0").should be_false
        AmberCLI::MCP::Server.loopback?("").should be_false
      end
    end
  end

  describe "#endpoint_url" do
    it "defaults to the local HTTP endpoint" do
      AmberCLI::MCP::Server.new.endpoint_url.should eq("http://127.0.0.1:5757/mcp")
    end

    context "at the boundary" do
      it "formats IPv6 at the last port" do
        AmberCLI::MCP::Server.new("::1", UInt16::MAX).endpoint_url.should eq("http://[::1]:65535/mcp")
      end
    end

    context "just past the boundary" do
      it "never adds a second pair of brackets or accepts an oversized port" do
        url = AmberCLI::MCP::Server.new("[::1]").endpoint_url
        url.should_not contain("[[")
        url.should eq("http://[::1]:5757/mcp")
        expect_raises(OverflowError) { AmberCLI::MCP::Server.new(port: 65_536.to_u16) }
      end
    end
  end
end
