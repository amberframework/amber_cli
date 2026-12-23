require "./spec_helper"

describe AmberCLI::MCP::JsonRpcError do
  describe "#to_response" do
    it "round trips string IDs including escapes" do
      error = AmberCLI::MCP::JsonRpcError.invalid_request("bad input")
      reply = JSON.parse(error.to_response("a\"b"))
      reply["id"].should eq("a\"b")
      reply["jsonrpc"].should eq("2.0")
    end

    context "at the boundary" do
      it "retains both extremes of signed integer IDs" do
        error = AmberCLI::MCP::JsonRpcError.invalid_request("bad input")
        [Int64::MIN, Int64::MAX].each do |id|
          JSON.parse(error.to_response(id))["id"].as_i64.should eq(id)
        end
      end
    end

    context "just past the boundary" do
      it "leaves out an ID it could not read, as MCP's error response does" do
        error = AmberCLI::MCP::JsonRpcError.parse_error("EOF")
        JSON.parse(error.to_response(nil))["id"]?.should be_nil
        error.to_response(nil).should eq(%({"jsonrpc":"2.0","error":{"code":-32700,"message":"Parse error: EOF"}}))
      end
    end
  end

  describe ".parse_error" do
    it "pairs -32700 with HTTP 400" do
      error = AmberCLI::MCP::JsonRpcError.parse_error("detail")
      error.code.should eq(-32700)
      error.message.should eq("Parse error: detail")
      error.http_status.code.should eq(400)
    end

    context "at the boundary" do
      it "preserves empty detail and an ID of zero" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.parse_error("").to_response(0_i64))
        reply["id"].should eq(0)
        reply["error"]["message"].should eq("Parse error: ")
      end
    end

    context "just past the boundary" do
      it "returns an error without a result when the ID is unavailable" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.parse_error("detail").to_response(nil))
        reply["result"]?.should be_nil
        reply["id"]?.should be_nil
        reply["error"]["code"].should eq(-32700)
      end
    end
  end

  describe ".invalid_request" do
    it "pairs -32600 with HTTP 400" do
      error = AmberCLI::MCP::JsonRpcError.invalid_request("detail")
      error.code.should eq(-32600)
      error.message.should eq("Invalid Request: detail")
      error.http_status.code.should eq(400)
    end

    context "at the boundary" do
      it "preserves empty detail and an ID of zero" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.invalid_request("").to_response(0_i64))
        reply["id"].should eq(0)
        reply["error"]["message"].should eq("Invalid Request: ")
      end
    end

    context "just past the boundary" do
      it "returns an error without a result when the ID is unavailable" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.invalid_request("detail").to_response(nil))
        reply["result"]?.should be_nil
        reply["id"]?.should be_nil
        reply["error"]["code"].should eq(-32600)
      end
    end
  end

  describe ".invalid_params" do
    it "pairs -32602 with HTTP 400" do
      error = AmberCLI::MCP::JsonRpcError.invalid_params("detail")
      error.code.should eq(-32602)
      error.message.should eq("Invalid params: detail")
      error.http_status.code.should eq(400)
    end

    context "at the boundary" do
      it "preserves empty detail and an ID of zero" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.invalid_params("").to_response(0_i64))
        reply["id"].should eq(0)
        reply["error"]["message"].should eq("Invalid params: ")
      end
    end

    context "just past the boundary" do
      it "returns an error without a result when the ID is unavailable" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.invalid_params("detail").to_response(nil))
        reply["result"]?.should be_nil
        reply["id"]?.should be_nil
        reply["error"]["code"].should eq(-32602)
      end
    end
  end

  describe ".header_mismatch" do
    it "pairs -32020 with HTTP 400" do
      error = AmberCLI::MCP::JsonRpcError.header_mismatch("detail")
      error.code.should eq(-32020)
      error.message.should eq("Header mismatch: detail")
      error.http_status.code.should eq(400)
    end

    context "at the boundary" do
      it "preserves empty detail and an ID of zero" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.header_mismatch("").to_response(0_i64))
        reply["id"].should eq(0)
        reply["error"]["message"].should eq("Header mismatch: ")
      end
    end

    context "just past the boundary" do
      it "returns an error without a result when the ID is unavailable" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.header_mismatch("detail").to_response(nil))
        reply["result"]?.should be_nil
        reply["id"]?.should be_nil
        reply["error"]["code"].should eq(-32020)
      end
    end
  end

  describe ".method_not_found" do
    it "pairs -32601 with HTTP 404" do
      error = AmberCLI::MCP::JsonRpcError.method_not_found("detail")
      error.code.should eq(-32601)
      error.message.should eq("Method not found: detail")
      error.http_status.code.should eq(404)
    end

    context "at the boundary" do
      it "preserves empty detail and an ID of zero" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.method_not_found("").to_response(0_i64))
        reply["id"].should eq(0)
        reply["error"]["data"]["method"].should eq("")
        reply["error"]["data"]["protocolVersion"]?.should be_nil
      end
    end

    context "just past the boundary" do
      it "returns an error without a result when the ID is unavailable" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.method_not_found("detail").to_response(nil))
        reply["result"]?.should be_nil
        reply["id"]?.should be_nil
        reply["error"]["code"].should eq(-32601)
      end
    end
  end

  describe ".unsupported_protocol_version" do
    it "pairs -32022 with HTTP 400" do
      error = AmberCLI::MCP::JsonRpcError.unsupported_protocol_version("detail")
      error.code.should eq(-32022)
      error.message.should eq("Unsupported protocol version")
      error.http_status.code.should eq(400)
    end

    context "at the boundary" do
      it "preserves empty detail and an ID of zero" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.unsupported_protocol_version("").to_response(0_i64))
        reply["id"].should eq(0)
        reply["error"]["data"]["requested"].should eq("")
      end
    end

    context "just past the boundary" do
      it "returns an error without a result when the ID is unavailable" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.unsupported_protocol_version("detail").to_response(nil))
        reply["result"]?.should be_nil
        reply["id"]?.should be_nil
        reply["error"]["code"].should eq(-32022)
      end
    end
  end

  describe ".internal_error" do
    it "pairs -32603 with HTTP 500" do
      error = AmberCLI::MCP::JsonRpcError.internal_error("detail")
      error.code.should eq(-32603)
      error.message.should eq("Internal error: detail")
      error.http_status.code.should eq(500)
    end

    context "at the boundary" do
      it "preserves empty detail and an ID of zero" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.internal_error("").to_response(0_i64))
        reply["id"].should eq(0)
        reply["error"]["message"].should eq("Internal error: ")
      end
    end

    context "just past the boundary" do
      it "returns an error without a result when the ID is unavailable" do
        reply = JSON.parse(AmberCLI::MCP::JsonRpcError.internal_error("detail").to_response(nil))
        reply["result"]?.should be_nil
        reply["id"]?.should be_nil
        reply["error"]["code"].should eq(-32603)
      end
    end
  end
end
