require "./spec_helper"

describe AmberCLI::MCP::DocumentIndex do
  describe ".catalog" do
    it "lists every embedded ID in order with byte and line counts" do
      entries = AmberCLI::MCP::DocumentIndex.catalog
      entries.map(&.id).should eq(AmberCLI::MCP::DocumentIndex.ids)
      entries.each do |entry|
        body = AmberCLI::MCP::DocumentIndex::DOCUMENTS[entry.id]
        entry.lines.should be_a(UInt32)
        entry.lines.should eq(body.lines.size)
        entry.bytes.should be_a(UInt32)
        entry.bytes.should eq(body.bytesize)
      end
    end

    context "at the boundary" do
      it "represents the largest pair of counts" do
        entry = AmberCLI::MCP::DocumentIndex::Entry.new("a", "title", UInt32::MAX, UInt32::MAX)
        entry.lines.should eq(4_294_967_295_u32)
        entry.bytes.should eq(UInt32::MAX)
      end
    end

    context "just past the boundary" do
      it "rejects an overflowing count without wrapping" do
        expect_raises(JSON::ParseException) do
          AmberCLI::MCP::DocumentIndex::Entry.from_json(%({"id":"a","title":"title","lines":4294967296,"bytes":0}))
        end
        expect_raises(JSON::ParseException) do
          AmberCLI::MCP::DocumentIndex::Entry.from_json(%({"id":"a","title":"title","lines":0,"bytes":4294967296}))
        end
      end
    end
  end

  describe ".document?" do
    it "reads the bundled README" do
      AmberCLI::MCP::DocumentIndex.document?("README.md").should eq(AmberCLI::MCP::DocumentIndex::DOCUMENTS["README.md"])
    end

    context "at the boundary" do
      it "resolves the last listed ID" do
        AmberCLI::MCP::DocumentIndex.document?(AmberCLI::MCP::DocumentIndex.ids.last).should_not be_nil
      end
    end

    context "just past the boundary" do
      it "does not read arbitrary files or empty IDs" do
        AmberCLI::MCP::DocumentIndex.document?("../README.md").should be_nil
        AmberCLI::MCP::DocumentIndex.document?("").should be_nil
      end
    end
  end

  describe ".search" do
    it "caps the default search at 25 case-insensitive matches" do
      matches = AmberCLI::MCP::DocumentIndex.search("AmBeR")
      matches.size.should eq(25)
      matches.first.line_number.should be_a(UInt32)
      matches.first.context.should contain(matches.first.line)
    end

    context "at the boundary" do
      it "returns exactly the first match and supports the largest limit and line number" do
        all = AmberCLI::MCP::DocumentIndex.search("amber", UInt32::MAX)
        AmberCLI::MCP::DocumentIndex.search("amber", 1_u32).should eq(all.first(1))
        line = AmberCLI::MCP::DocumentIndex::Match.new("doc", UInt32::MAX, "", "")
        line.line_number.should eq(UInt32::MAX)
        AmberCLI::MCP::ToolArguments.from_json(%({"limit":4294967295})).limit.should eq(UInt32::MAX)
      end
    end

    context "just past the boundary" do
      it "returns no matches for zero or blank input and rejects overflow" do
        AmberCLI::MCP::DocumentIndex.search("amber", 0_u32).should be_empty
        AmberCLI::MCP::DocumentIndex.search(" ").should be_empty
        expect_raises(JSON::ParseException) { AmberCLI::MCP::ToolArguments.from_json(%({"limit":4294967296})) }
        expect_raises(JSON::ParseException) do
          AmberCLI::MCP::DocumentIndex::Match.from_json(%({"document":"doc","lineNumber":4294967296,"line":"","context":""}))
        end
      end
    end
  end
end
