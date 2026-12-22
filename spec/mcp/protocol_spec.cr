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

describe AmberCLI::MCP::RequestEnvelope do
  describe ".parse" do
    it "decodes modern metadata including client identity" do
      body = {jsonrpc: "2.0", id: "abc", method: "ping", params: {_meta: modern_meta}}.to_json
      envelope = AmberCLI::MCP::RequestEnvelope.parse(body, modern_headers("ping"))
      envelope.id.should eq("abc")
      meta = envelope.params.try(&.meta)
      meta.should be_a(MCProtocol::RequestMetaObject)
      if meta.is_a?(MCProtocol::RequestMetaObject)
        meta.client_info.try(&.name).should eq("amber-spec")
      end
    end

    context "at the boundary" do
      it "accepts legacy progress metadata with no mirrors and a zero ID" do
        body = %({"jsonrpc":"2.0","id":0,"method":"ping","params":{"_meta":{"progressToken":0}}})
        envelope = AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers)
        envelope.params.try(&.meta).should be_a(MCProtocol::LegacyRequestMetaObject)
        envelope.notification?.should be_false
        envelope.protocol_version.should eq("2025-11-25")
      end

      it "accepts the oldest handshake and the largest integer ID" do
        body = {jsonrpc: "2.0", id: Int64::MAX, method: "initialize", params: {protocolVersion: "2025-06-18"}}.to_json
        envelope = AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers)
        envelope.id.should eq(Int64::MAX)
        envelope.protocol_version.should eq("2025-06-18")
      end
    end

    context "just past the boundary" do
      it "distinguishes null, invalid IDs and missing methods from notifications" do
        cases = {
          %({"jsonrpc":"2.0","method":"ping","id":null})  => %("id" must not be null),
          %({"jsonrpc":"2.0","method":"ping","id":false}) => "expected a JSON-RPC object with a string method and a string or integer id",
          %({"jsonrpc":"2.0","id":3})                     => %(missing or non-string "method"),
          %({"method":"ping"})                            => "jsonrpc must be 2.0",
        }
        cases.each do |body, detail|
          error = expect_raises(AmberCLI::MCP::JsonRpcError) { AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers) }
          error.code.should eq(-32600)
          error.message.should eq("Invalid Request: #{detail}")
        end
      end

      it "refuses missing mirrors, invalid Base64 and mismatched values" do
        body = {jsonrpc: "2.0", id: 1, method: "tools/call", params: {name: "read_doc", _meta: modern_meta}}.to_json
        {
          "MCP-Protocol-Version" => "missing required MCP-Protocol-Version header",
          "Mcp-Method"           => "missing required Mcp-Method header",
          "Mcp-Name"             => "missing required Mcp-Name header",
        }.each do |key, detail|
          headers = modern_headers("tools/call", "read_doc")
          headers.delete(key)
          error = expect_raises(AmberCLI::MCP::JsonRpcError) { AmberCLI::MCP::RequestEnvelope.parse(body, headers) }
          error.code.should eq(-32020)
          error.message.should eq("Header mismatch: #{detail}")
        end
        {"=?base64?*?=" => "header value is not valid Base64", "READ_DOC" => %(header value "READ_DOC" does not match body value "read_doc")}.each do |name, detail|
          error = expect_raises(AmberCLI::MCP::JsonRpcError) { AmberCLI::MCP::RequestEnvelope.parse(body, modern_headers("tools/call", name)) }
          error.message.should eq("Header mismatch: Mcp-Name #{detail}")
        end
      end

      it "rejects missing, incomplete or malformed modern metadata" do
        cases = {
          "{}"                                                                                                                  => "modern requests require a params._meta object",
          %({"_meta":{}})                                                                                                       => "params._meta.io.modelcontextprotocol/protocolVersion is required",
          %({"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}})                                                 => "invalid params._meta",
          %({"_meta":{"io.modelcontextprotocol/clientCapabilities":{}}})                                                        => "invalid params._meta",
          %({"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":[]}}) => "invalid params._meta",
        }
        cases.each do |params, detail|
          body = %({"jsonrpc":"2.0","id":1,"method":"ping","params":#{params}})
          error = expect_raises(AmberCLI::MCP::JsonRpcError) { AmberCLI::MCP::RequestEnvelope.parse(body, modern_headers("ping")) }
          error.code.should eq(-32602)
          error.message.should eq("Invalid params: #{detail}")
        end
      end
    end
  end
end

describe AmberCLI::MCP::Dispatcher do
  describe "#dispatch" do
    it "echoes a string ID and omits modern result fields on legacy calls" do
      envelope = AmberCLI::MCP::RequestEnvelope.parse(%({"jsonrpc":"2.0","id":"x","method":"ping"}), legacy_headers)
      response = AmberCLI::MCP::Dispatcher.new.dispatch(envelope)
      response.status.should eq(HTTP::Status::OK)
      response.body.should eq(%({"id":"x","result":{"_meta":{"io.modelcontextprotocol/serverInfo":{"name":"amber-cli","version":"#{AmberCLI::VERSION}"}}},"jsonrpc":"2.0"}))
    end

    context "at the boundary" do
      it "acknowledges a missing ID as a notification" do
        envelope = AmberCLI::MCP::RequestEnvelope.parse(%({"jsonrpc":"2.0","method":"ping"}), legacy_headers)
        response = AmberCLI::MCP::Dispatcher.new.dispatch(envelope)
        response.status.should eq(HTTP::Status::ACCEPTED)
        response.body.should be_nil
      end
    end

    context "just past the boundary" do
      it "distinguishes a missing tool name from a tool outside the registry" do
        {"{}" => "Invalid params: tools/call requires params.name", %({"name":"absent"}) => "Method not found: tools/call: absent"}.each do |params, message|
          body = %({"jsonrpc":"2.0","id":1,"method":"tools/call","params":#{params}})
          envelope = AmberCLI::MCP::RequestEnvelope.parse(body, legacy_headers)
          error = expect_raises(AmberCLI::MCP::JsonRpcError) { AmberCLI::MCP::Dispatcher.new.dispatch(envelope) }
          error.message.should eq(message)
        end
      end
    end
  end
end
