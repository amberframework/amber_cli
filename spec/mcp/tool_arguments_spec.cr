require "./spec_helper"

private struct SampleArguments
  include JSON::Serializable
  getter query : String
  getter limit : UInt8 = 25_u8
  getter? loud : Bool = false
  getter list : Array(String) = [] of String
end

private def decoded(json : String) : SampleArguments
  properties = {
    "query" => AmberCLI::MCP::ToolArguments::Property.new("Text."),
    "limit" => AmberCLI::MCP::ToolArguments::Property.new("Count.", type: "integer", minimum: 1_u8, maximum: 25_u8),
    "loud"  => AmberCLI::MCP::ToolArguments::Property.new("Volume.", type: "boolean"),
    "list"  => AmberCLI::MCP::ToolArguments::Property.new("Words.", type: "array", items: AmberCLI::MCP::ToolArguments::Item.new("string")),
  }
  AmberCLI::MCP::ToolArguments.new(json).decode(SampleArguments, properties, ["query"])
end

describe AmberCLI::MCP::ToolArguments do
  describe "#decode" do
    it "fills in what was given and the defaults of the rest" do
      input = decoded(%({"query":"amber","loud":true}))
      input.query.should eq("amber")
      input.loud?.should be_true
      input.limit.should eq(25_u8)
    end

    context "at the boundary" do
      it "decodes the ends of the byte that carries a limit" do
        decoded(%({"query":"","limit":0})).limit.should eq(0_u8)
        decoded(%({"query":"","limit":255})).limit.should eq(UInt8::MAX)
      end
    end

    context "just past the boundary" do
      it "names the argument at fault and what the schema asks for" do
        {
          %({})                                         => "`query` is required and must be a string.",
          %({"query":null})                             => "`query` must be a string, not null.",
          %({"query":5})                                => "`query` must be a string.",
          %({"query":"a","limit":256})                  => "`limit` must be an integer from 1 to 25.",
          %({"query":"a","limit":-1})                   => "`limit` must be an integer from 1 to 25.",
          %({"query":"a","limit":1.5})                  => "`limit` must be an integer from 1 to 25.",
          %({"query":"a","limit":"5"})                  => "`limit` must be an integer from 1 to 25.",
          %({"query":"a","limit":99999999999999999999}) => "`limit` must be an integer from 1 to 25.",
          %({"query":"a","limit":null})                 => "`limit` must be an integer from 1 to 25, not null.",
          %({"query":"a","loud":"yes"})                 => "`loud` must be true or false.",
          %({"query":"a","list":"b"})                   => "`list` must be an array of strings.",
          %({"query":"a","list":["b",5]})               => "`list` must be an array of strings.",
          %({"query":"a","list":[null]})                => "`list` must be an array of strings.",
          %({"query":"a","query":"b"})                  => "`query` is given twice.",
          %({"query":"a","color":"red"})                => %(Unknown argument "color". This tool takes: query, limit, loud, list.),
        }.each do |json, message|
          error = expect_raises(AmberCLI::MCP::ToolArguments::InvalidArgumentError) { decoded(json) }
          error.message.should eq(message)
        end
      end
    end
  end
end
