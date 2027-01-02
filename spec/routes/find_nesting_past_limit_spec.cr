require "../spec_helper"
require "../../src/amber_cli/routes/find_nesting_past_limit"

# The line of the first node of *source* that is deeper than three levels.
private def line_past_three_levels(source : String) : UInt32?
  AmberCLI::Routes::FindNestingPastLimit.new(Crystal::Parser.parse(source), 3_u8).perform
end

# A chain of *link_count* calls that no file holds, so no node has a line.
private def call_without_a_place(link_count : UInt16) : Crystal::Call
  call = Crystal::Call.new(nil, "shop")
  (link_count - 1).times { call = Crystal::Call.new(call, "shelf") }
  call
end

describe AmberCLI::Routes::FindNestingPastLimit do
  describe "#perform" do
    it "answers the line of the node that is too deep" do
      line_past_three_levels("shop\nshop.shelf\nshop\n  .shelf\n  .box\n  .part").should eq(3)
    end

    context "at the boundary" do
      it "answers nil for a tree of exactly three levels" do
        line_past_three_levels("shop.shelf.box").should be_nil
      end

      it "answers nil for 254 and for 255 levels with the largest limit" do
        [254_u16, 255_u16].each do |level_count|
          AmberCLI::Routes::FindNestingPastLimit.new(call_without_a_place(level_count), 255_u8).perform.should be_nil
        end
      end

      it "counts the annotations of a parameter one level below it" do
        parameter_with_an_annotation = Crystal::Parser.parse("\ndef shop(\n@[A] shelf)\nend")
        AmberCLI::Routes::FindNestingPastLimit.new(parameter_with_an_annotation, 4_u8).perform.should be_nil
        AmberCLI::Routes::FindNestingPastLimit.new(parameter_with_an_annotation, 3_u8).perform.should eq(3)
      end
    end

    context "just past the boundary" do
      it "answers a line, and no longer nil, for one level more" do
        line_past_three_levels("shop.shelf.box.part").should_not be_nil
        line_past_three_levels("shop.shelf.box.part").should eq(1)
      end

      it "answers the line for 256 levels with the largest limit" do
        AmberCLI::Routes::FindNestingPastLimit.new(call_without_a_place(256_u16), 255_u8).perform.should eq(1)
      end
    end
  end

  describe "#visit" do
    it "keeps a node for later and goes no deeper itself" do
      node = Crystal::Parser.parse("shop.shelf")
      AmberCLI::Routes::FindNestingPastLimit.new(node, 3_u8).visit(node).should eq(false)
    end

    context "at the boundary" do
      it "accepts nodes without a place of their own up to the limit" do
        AmberCLI::Routes::FindNestingPastLimit.new(call_without_a_place(3_u16), 3_u8).perform.should be_nil
      end
    end

    context "just past the boundary" do
      it "gives a node without a place of its own the line of the node around it" do
        line_number = AmberCLI::Routes::FindNestingPastLimit.new(call_without_a_place(4_u16), 3_u8).perform
        line_number.should_not be_nil
        line_number.should eq(1)
      end
    end
  end
end
