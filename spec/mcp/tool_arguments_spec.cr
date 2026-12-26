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
    "list"  => AmberCLI::MCP::ToolArguments::Property.new("Words.", type: "array", items: AmberCLI::MCP::ToolArguments::Item.new("string"),
      maximum_entry_count: 100_u8),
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

      it "accepts a list of 100 entries" do
        list_of_words = (1..100).map(&.to_s)
        decoded({query: "", list: list_of_words}.to_json).list.should eq(list_of_words)
      end
    end

    context "just past the boundary" do
      it "refuses a list of 101 entries, whatever the rest of it holds" do
        [Array.new(101, "a").to_json, "[#{Array.new(100, %("a")).join(",")},5]", Array.new(400_000, "a").to_json].each do |list|
          error = expect_raises(AmberCLI::MCP::ToolArguments::InvalidArgumentError) { decoded(%({"query":"a","list":#{list}})) }
          error.message.should eq("`list` must have at most 100 entries.")
        end
      end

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
          %({"query":"a","list":"b"})                   => "`list` must be an array of at most 100 strings.",
          %({"query":"a","list":["b",5]})               => "`list` must be an array of at most 100 strings.",
          %({"query":"a","list":[null]})                => "`list` must be an array of at most 100 strings.",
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

describe AmberCLI::MCP::ToolArguments do
  describe ".absolute_path" do
    it "answers the path without its detours" do
      AmberCLI::MCP::ToolArguments.absolute_path("/srv/apps/../shop/").should eq(File.expand_path("/srv/shop/"))
    end

    context "at the boundary" do
      it "accepts the root" do
        AmberCLI::MCP::ToolArguments.absolute_path("/").should eq("/")
      end
    end

    context "just past the boundary" do
      it "refuses a relative path, an empty one and a null character" do
        ["shop", "", "./shop", "~/shop"].each do |path|
          expect_raises(AmberCLI::MCP::ToolArguments::InvalidArgumentError, "`path` must be absolute, got #{path.inspect}.") do
            AmberCLI::MCP::ToolArguments.absolute_path(path)
          end
        end
        expect_raises(AmberCLI::MCP::ToolArguments::InvalidArgumentError, "`path` must not contain a null character.") do
          AmberCLI::MCP::ToolArguments.absolute_path("/srv/a\0b")
        end
      end
    end
  end

  describe ".absolute_path_to_write" do
    it "answers a plain path as it is" do
      AmberCLI::MCP::ToolArguments.absolute_path_to_write("/srv/shop").should eq("/srv/shop")
    end

    context "at the boundary" do
      it "accepts names that only start or end with dots" do
        AmberCLI::MCP::ToolArguments.absolute_path_to_write("/srv/..shop/a..").should eq("/srv/..shop/a..")
      end
    end

    context "just past the boundary" do
      it "refuses a parent segment wherever it stands" do
        ["/srv/../shop", "/srv/..", "../shop", "/srv\\..\\shop"].each do |path|
          expect_raises(AmberCLI::MCP::ToolArguments::InvalidArgumentError, "`path` must not contain parent directory segments.") do
            AmberCLI::MCP::ToolArguments.absolute_path_to_write(path)
          end
        end
      end
    end
  end
end

describe AmberCLI::MCP::ToolArguments::Property do
  describe "#requirement" do
    it "names the type in words" do
      AmberCLI::MCP::ToolArguments::Property.new("Text.").requirement.should eq("a string")
      AmberCLI::MCP::ToolArguments::Property.new("Volume.", type: "boolean").requirement.should eq("true or false")
      AmberCLI::MCP::ToolArguments::Property.new("Words.", type: "array").requirement.should eq("an array of strings")
      AmberCLI::MCP::ToolArguments::Property.new("Words.", type: "array", maximum_entry_count: 100_u8).requirement
        .should eq("an array of at most 100 strings")
    end

    context "at the boundary" do
      it "names both ends of a range" do
        AmberCLI::MCP::ToolArguments::Property.new("Count.", type: "integer", minimum: 0_u8, maximum: UInt8::MAX).requirement
          .should eq("an integer from 0 to 255")
      end
    end

    context "just past the boundary" do
      it "names no range when an end is missing" do
        AmberCLI::MCP::ToolArguments::Property.new("Text.", maximum: 5_u8).requirement.should_not contain("from")
      end
    end
  end
end
