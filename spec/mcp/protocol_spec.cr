require "./spec_helper"

describe AmberCLI::MCP::Protocol do
  describe ".decode_header_value" do
    it "leaves ordinary text unchanged" do
      AmberCLI::MCP::Protocol.decode_header_value("ping").should eq("ping")
    end

    context "at the boundary" do
      it "decodes UTF-8 and a zero-length sentinel" do
        AmberCLI::MCP::Protocol.decode_header_value("=?base64?w6k=?=").should eq("é")
        AmberCLI::MCP::Protocol.decode_header_value("=?base64??=").should eq("")
      end
    end

    context "just past the boundary" do
      it "rejects invalid Base64" do
        AmberCLI::MCP::Protocol.decode_header_value("=?base64?*?=").should be_nil
      end
    end
  end

  describe ".modern?" do
    it "recognizes the stateless revision" do
      AmberCLI::MCP::Protocol.modern?("2026-07-28").should be_true
    end

    context "at the boundary" do
      it "retains the exact unsigned cache lifetime" do
        AmberCLI::MCP::Protocol::LIST_RESULT_TTL_MS.should be_a(UInt64)
        AmberCLI::MCP::Protocol::LIST_RESULT_TTL_MS.should eq(3_600_000_u64)
      end
    end

    context "just past the boundary" do
      it "does not treat the last handshake revision or an absent version as modern" do
        AmberCLI::MCP::Protocol.modern?("2025-11-25").should be_false
        AmberCLI::MCP::Protocol.modern?("").should be_false
      end
    end
  end

  describe ".method?" do
    it "follows the method table of each revision" do
      AmberCLI::MCP::Protocol.method?("ping", "2025-11-25").should be_true
      AmberCLI::MCP::Protocol.method?("server/discover", "2026-07-28").should be_true
    end

    context "at the boundary" do
      it "knows the oldest revision, and methods this server does not implement" do
        AmberCLI::MCP::Protocol.method?("ping", "2025-06-18").should be_true
        AmberCLI::MCP::Protocol.method?("resources/list", "2025-06-18").should be_true
      end
    end

    context "just past the boundary" do
      it "refuses a method of another revision, and every method of an unknown one" do
        AmberCLI::MCP::Protocol.method?("ping", "2026-07-28").should be_false
        AmberCLI::MCP::Protocol.method?("server/discover", "2025-06-18").should be_false
        AmberCLI::MCP::Protocol.method?("ping", "1900-01-01").should be_false
      end
    end
  end

  describe ".supported?" do
    it "accepts the newest version" do
      AmberCLI::MCP::Protocol.supported?("2026-07-28").should be_true
    end

    context "at the boundary" do
      it "accepts the oldest handshake version" do
        AmberCLI::MCP::Protocol.supported?("2025-06-18").should be_true
      end
    end

    context "just past the boundary" do
      it "refuses the previous version and an empty version" do
        AmberCLI::MCP::Protocol.supported?("2025-03-26").should be_false
        AmberCLI::MCP::Protocol.supported?("").should be_false
      end
    end
  end
end

private def refusal(body : String, headers : HTTP::Headers) : AmberCLI::MCP::JsonRpcError
  expect_raises(AmberCLI::MCP::JsonRpcError) { AmberCLI::MCP::RequestEnvelope.parse(body, headers) }
end

describe AmberCLI::MCP::RequestEnvelope do
  describe ".parse" do
    it "reads a modern request" do
      body = {jsonrpc: "2.0", id: "abc", method: "tools/list", params: {_meta: modern_meta}}.to_json
      envelope = AmberCLI::MCP::RequestEnvelope.parse(body, modern_headers("tools/list"))
      envelope.id.should eq("abc")
      envelope.modern?.should be_true
    end

    it "reads a request of each handshake revision by its header" do
      ["2025-06-18", "2025-11-25"].each do |version|
        envelope = AmberCLI::MCP::RequestEnvelope.parse(%({"jsonrpc":"2.0","id":1,"method":"ping"}), legacy_headers(version))
        envelope.protocol_version.should eq(version)
        envelope.modern?.should be_false
      end
    end

    it "answers a handshake with the proposal, or with the newest handshake revision" do
      {
        "2025-11-25" => "2025-11-25",
        "2025-06-18" => "2025-06-18",
        "2025-03-26" => "2025-11-25",
        "2026-07-28" => "2025-11-25",
        "2099-01-01" => "2025-11-25",
      }.each do |proposal, answer|
        AmberCLI::MCP::RequestEnvelope.parse(handshake_body(proposal), legacy_headers(nil)).protocol_version.should eq(answer)
      end
    end

    context "at the boundary" do
      it "accepts legacy progress metadata and a zero ID" do
        body = %({"jsonrpc":"2.0","id":0,"method":"ping","params":{"_meta":{"progressToken":0}}})
        envelope = AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers)
        envelope.id.should eq(0)
        envelope.notification?.should be_false
      end

      it "accepts both ends of the integer IDs and an empty string" do
        [Int64::MIN, Int64::MAX, ""].each do |id|
          body = {jsonrpc: "2.0", id: id, method: "ping"}.to_json
          AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers).id.should eq(id)
        end
      end

      it "accepts the deepest nesting, also inside the arguments of a tool" do
        arguments_json = %({"path":#{"[" * 96}#{"]" * 96}})
        body = %({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"project_info","arguments":#{arguments_json}}})
        envelope = AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers)
        AmberCLI::MCP::Dispatcher.new.dispatch(envelope).body.to_s.should contain("`path` must be a string.")
      end

      it "accepts a notification without metadata in every revision" do
        body = %({"jsonrpc":"2.0","method":"notifications/cancelled"})
        AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers).notification?.should be_true
        AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers("2026-07-28")).notification?.should be_true
      end

      it "accepts a handshake whose version header repeats the proposal" do
        AmberCLI::MCP::RequestEnvelope.parse(handshake_body("2025-06-18"), legacy_headers("2025-06-18")).protocol_version.should eq("2025-06-18")
      end
    end

    context "just past the boundary" do
      it "tells invalid JSON from valid JSON that is no request" do
        whole = %({"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"cursor":"abc"}})
        (1...whole.size).each do |length|
          refusal(whole[0, length], legacy_headers).code.should eq(-32700)
        end
        refusal("#{whole} x", legacy_headers).code.should eq(-32700)
        expect_raises(AmberCLI::MCP::JsonRpcError, "Parse error: the body is not valid UTF-8") do
          AmberCLI::MCP::RequestEnvelope.parse("\xff", legacy_headers)
        end
        ["[]", "[#{whole}]", "null", "5", %("text"), %({"jsonrpc":"2.0","id":1,"method":5})].each do |body|
          refusal(body, legacy_headers).message.should eq("Invalid Request: #{AmberCLI::MCP::RequestEnvelope::INVALID_SHAPE}")
        end
      end

      it "refuses nesting one level too deep" do
        [99, 512, 100_000].each do |depth|
          error = refusal(%({"jsonrpc":"2.0","id":1,"method":"ping","params":#{"[" * depth}#{"]" * depth}}), legacy_headers)
          error.code.should eq(-32700)
          error.message.to_s.should start_with("Parse error: Nesting of 100 is too deep")
        end
      end

      it "refuses an ID that is null, of another type or past the integers" do
        shape = "Invalid Request: #{AmberCLI::MCP::RequestEnvelope::INVALID_SHAPE}"
        {
          "null"                 => %(Invalid Request: "id" must not be null),
          "false"                => shape,
          "1.5"                  => shape,
          "{}"                   => shape,
          "9223372036854775808"  => shape,
          "-9223372036854775809" => shape,
        }.each do |id, message|
          error = refusal(%({"jsonrpc":"2.0","method":"ping","id":#{id}}), legacy_headers)
          error.code.should eq(-32600)
          error.message.should eq(message)
        end
      end

      it "refuses a missing method, a missing jsonrpc and a request without an ID" do
        {
          %({"jsonrpc":"2.0","id":3})                 => %(Invalid Request: missing or non-string "method"),
          %({"id":3,"method":"ping"})                 => "Invalid Request: jsonrpc must be 2.0",
          %({"jsonrpc":"1.0","id":3,"method":"ping"}) => "Invalid Request: jsonrpc must be 2.0",
          %({"jsonrpc":"2.0","method":"tools/call"})  => %(Invalid Request: tools/call is a request and needs an "id"),
        }.each { |body, message| refusal(body, legacy_headers).message.should eq(message) }
      end

      it "refuses a handshake that is incomplete" do
        {
          %({"jsonrpc":"2.0","id":1,"method":"initialize"})                                                                      => "initialize requires a params object",
          %({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{}}})          => "invalid params.clientInfo",
          %({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{},"clientInfo":{"name":"a","version":"1"}}}) => "invalid params.protocolVersion",
          %({"jsonrpc":"2.0","id":1,"method":"initialize","params":[]})                                                          => "invalid params.object",
        }.each do |body, detail|
          error = refusal(body, legacy_headers(nil))
          error.code.should eq(-32602)
          error.message.should eq("Invalid params: #{detail}")
        end
      end

      it "refuses a handshake whose version header says something else" do
        refusal(handshake_body("2025-06-18"), legacy_headers("2025-11-25")).code.should eq(-32020)
        refusal(handshake_body("2025-06-18"), legacy_headers("1900-01-01")).code.should eq(-32022)
      end

      it "refuses every other message without a version header" do
        [
          %({"jsonrpc":"2.0","id":1,"method":"tools/list"}),
          %({"jsonrpc":"2.0","method":"notifications/initialized"}),
          {jsonrpc: "2.0", id: 1, method: "tools/list", params: {_meta: modern_meta}}.to_json,
        ].each do |body|
          error = refusal(body, legacy_headers(nil))
          error.code.should eq(-32020)
          error.message.should eq("Header mismatch: missing required MCP-Protocol-Version header")
        end
      end

      it "refuses a method its revision does not have" do
        {
          {"ping", modern_headers("ping")},
          {"initialize", modern_headers("initialize")},
          {"logging/setLevel", modern_headers("logging/setLevel")},
          {"server/discover", legacy_headers},
          {"tasks/get", legacy_headers("2025-06-18")},
          {"no/such", legacy_headers},
        }.each do |method, headers|
          body = headers["MCP-Protocol-Version"] == "2026-07-28" ? {jsonrpc: "2.0", id: 1, method: method, params: {_meta: modern_meta}}.to_json : {jsonrpc: "2.0", id: 1, method: method}.to_json
          error = refusal(body, headers)
          error.code.should eq(-32601)
          error.http_status.code.should eq(404)
          error.message.should eq("Method not found: #{method}")
        end
      end

      it "refuses missing mirrors, invalid Base64 and mismatched values" do
        body = {jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "read_doc", _meta: modern_meta}}.to_json
        ["MCP-Protocol-Version", "Mcp-Method", "Mcp-Name"].each do |key|
          headers = modern_headers("tools/call", "read_doc")
          headers.delete(key)
          error = refusal(body, headers)
          error.code.should eq(-32020)
          error.message.should eq("Header mismatch: missing required #{key} header")
        end
        {"=?base64?*?=" => "header value is not valid Base64", "READ_DOC" => %(header value "READ_DOC" does not match body value "read_doc")}.each do |name, detail|
          refusal(body, modern_headers("tools/call", name)).message.should eq("Header mismatch: Mcp-Name #{detail}")
        end
      end

      it "rejects missing, incomplete or malformed modern metadata" do
        cases = {
          %({})                                                                                                                 => "modern requests require a params._meta object",
          %({"_meta":{}})                                                                                                       => "params._meta.io.modelcontextprotocol/protocolVersion is required",
          %({"_meta":[]})                                                                                                       => "invalid params._meta",
          %({"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}})                                                 => "invalid params._meta",
          %({"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":[]}}) => "invalid params._meta",
        }
        cases.each do |params, detail|
          error = refusal(%({"jsonrpc":"2.0","id":1,"method":"tools/list","params":#{params}}), modern_headers("tools/list"))
          error.code.should eq(-32602)
          error.message.should eq("Invalid params: #{detail}")
        end
      end
    end
  end
end

private struct NamedParams
  include JSON::Serializable
  @[JSON::Field(key: "name")]
  getter target_name : String
end

private def params_of(params_json : String) : NamedParams
  body = %({"jsonrpc":"2.0","id":1,"method":"prompts/get"#{params_json}})
  AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers).params(NamedParams)
end

describe AmberCLI::MCP::RequestEnvelope do
  describe "#params" do
    it "decodes the parameters as the type a handler asks for" do
      params_of(%(,"params":{"name":"greeting","other":1})).target_name.should eq("greeting")
    end

    context "at the boundary" do
      it "keeps an empty value" do
        params_of(%(,"params":{"name":""})).target_name.should eq("")
      end
    end

    context "just past the boundary" do
      it "names the field that is missing or of the wrong type" do
        ["", %(,"params":{}), %(,"params":{"name":5})].each do |params_json|
          expect_raises(AmberCLI::MCP::JsonRpcError, "Invalid params: invalid params.name") { params_of(params_json) }
        end
      end
    end
  end
end

private def dispatched(body : String, headers : HTTP::Headers = legacy_headers) : AmberCLI::MCP::Dispatcher::Outcome
  AmberCLI::MCP::Dispatcher.new.dispatch(AmberCLI::MCP::RequestEnvelope.parse(body, headers))
end

private class RaisingTool < AmberCLI::MCP::BaseTool
  def tool_name : String
    "raising"
  end

  def title : String
    "Raising"
  end

  def description : String
    "Fails in a way nobody foresaw."
  end

  def call(arguments : AmberCLI::MCP::ToolArguments) : AmberCLI::MCP::ToolOutcome
    raise KeyError.new("no such key")
  end
end

describe AmberCLI::MCP::Dispatcher do
  describe "#dispatch" do
    it "echoes a string ID and omits modern result fields on legacy calls" do
      response = dispatched(%({"jsonrpc":"2.0","id":"x","method":"ping"}))
      response.status.should eq(HTTP::Status::OK)
      response.body.should eq(%({"id":"x","result":{"_meta":{"io.modelcontextprotocol/serverInfo":{"name":"amber-cli","version":"#{AmberCLI::VERSION}"}}},"jsonrpc":"2.0"}))
    end

    it "lists the tools without a cursor" do
      ["{}", %({"cursor":null})].each do |params|
        response = dispatched(%({"jsonrpc":"2.0","id":1,"method":"tools/list","params":#{params}}))
        JSON.parse(response.body.to_s)["result"]["tools"].as_a.size.should eq(8)
      end
    end

    it "answers a tool that raised with a failed result" do
      registry = AmberCLI::MCP::ToolRegistry.new
      registry.register(RaisingTool.new)
      envelope = AmberCLI::MCP::RequestEnvelope.parse(legacy_call_body("raising", {} of String => String), legacy_headers)
      result = JSON.parse(AmberCLI::MCP::Dispatcher.new(registry).dispatch(envelope).body.to_s)["result"]
      result["isError"].should eq(true)
      result["content"][0]["text"].should eq("raising failed: no such key")
    end

    context "at the boundary" do
      it "acknowledges a notification without a body" do
        response = dispatched(%({"jsonrpc":"2.0","method":"notifications/initialized"}))
        response.status.should eq(HTTP::Status::ACCEPTED)
        response.body.should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses a cursor it never handed out" do
        one_page = "unknown cursor; tools/list answers in one page"
        {"\"stale\"" => one_page, "\"\"" => one_page, "5" => "invalid params.cursor"}.each do |cursor, detail|
          error = expect_raises(AmberCLI::MCP::JsonRpcError) { dispatched(%({"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"cursor":#{cursor}}})) }
          error.code.should eq(-32602)
          error.message.should eq("Invalid params: #{detail}")
        end
      end

      it "refuses a tools/call it cannot read or whose tool does not exist" do
        {
          "{}"                                    => "tools/call requires params.name",
          %({"name":5})                           => "invalid params.name",
          %({"name":"absent"})                    => %(unknown tool "absent"),
          %({"name":"read_doc","arguments":null}) => "params.arguments must be an object",
          %({"name":"read_doc","arguments":[]})   => "params.arguments must be an object",
          %({"name":"read_doc","arguments":"id"}) => "params.arguments must be an object",
        }.each do |params, detail|
          error = expect_raises(AmberCLI::MCP::JsonRpcError) { dispatched(%({"jsonrpc":"2.0","id":1,"method":"tools/call","params":#{params}})) }
          error.code.should eq(-32602)
          error.http_status.code.should eq(400)
          error.message.should eq("Invalid params: #{detail}")
        end
      end

      it "reports a method of the revision that this server does not implement" do
        error = expect_raises(AmberCLI::MCP::JsonRpcError) { dispatched(%({"jsonrpc":"2.0","id":1,"method":"resources/list"})) }
        error.code.should eq(-32601)
      end
    end
  end
end
