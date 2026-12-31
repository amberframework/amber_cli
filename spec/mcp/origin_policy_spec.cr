require "./spec_helper"

describe AmberCLI::MCP::OriginPolicy do
  describe "#allows?" do
    it "accepts a request without an origin and the server's own address" do
      policy = AmberCLI::MCP::OriginPolicy.new
      [nil, "http://127.0.0.1:5757", "http://localhost:5757", "http://[::1]:5757", "HTTP://LocalHost:5757"].each do |origin|
        policy.allows?(origin, "127.0.0.1", 5757_u16).should be_true
      end
    end

    context "at the boundary" do
      it "reads a missing port as the scheme's default" do
        AmberCLI::MCP::OriginPolicy.new.allows?("http://localhost", "127.0.0.1", 80_u16).should be_true
        approved = AmberCLI::MCP::OriginPolicy.new(["https://mcp.example.com"])
        approved.allows?("https://mcp.example.com:443", "127.0.0.1", 5757_u16).should be_true
      end

      it "accepts the address a remote bind was given" do
        AmberCLI::MCP::OriginPolicy.new.allows?("http://192.168.1.10:5757", "192.168.1.10", 5757_u16).should be_true
      end
    end

    context "just past the boundary" do
      it "refuses another port, scheme or host, and what is no single origin" do
        policy = AmberCLI::MCP::OriginPolicy.new(["https://mcp.example.com"])
        [
          "http://localhost:5758", "http://localhost:3000", "http://localhost", "https://localhost:5757",
          "http://127.0.0.1.example:5757", "http://192.168.1.10:5757", "http://mcp.example.com", "https://mcp.example.com:8443",
          "https://sub.mcp.example.com", "", "null", "http://user@localhost:5757", "file://localhost",
          "http://localhost:5757/", "http://localhost:5757?", "http://localhost:5757,http://localhost:5757",
        ].each do |origin|
          policy.allows?(origin, "127.0.0.1", 5757_u16).should be_false
        end
      end

      it "does not open up because the server is bound to every address" do
        AmberCLI::MCP::OriginPolicy.new.allows?("http://pages.example.com:5757", "0.0.0.0", 5757_u16).should be_false
      end
    end
  end

  describe ".canonical" do
    it "writes two spellings of one origin alike" do
      AmberCLI::MCP::OriginPolicy.canonical("HTTPS://MCP.Example.com").should eq("https://mcp.example.com:443")
    end

    context "at the boundary" do
      it "accepts a one-letter host, an IPv6 address and the last port" do
        AmberCLI::MCP::OriginPolicy.canonical("http://a").should eq("http://a:80")
        AmberCLI::MCP::OriginPolicy.canonical("http://[::1]:65535").should eq("http://[::1]:65535")
      end
    end

    context "just past the boundary" do
      it "refuses a value that is no web origin" do
        ["", "*", "null", "mcp.example.com", "ftp://mcp.example.com", "https://", "https://mcp.example.com/mcp", "https://a b"].each do |origin|
          expect_raises(AmberCLI::MCP::OriginPolicy::InvalidOriginError, "Invalid origin #{origin.inspect}. Expected http://HOST[:PORT] or https://HOST[:PORT].") do
            AmberCLI::MCP::OriginPolicy.canonical(origin)
          end
        end
      end
    end
  end
end
