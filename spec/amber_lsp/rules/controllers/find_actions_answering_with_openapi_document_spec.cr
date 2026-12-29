require "../../spec_helper"
require "../../../../src/amber_lsp/rules/controllers/find_actions_answering_with_openapi_document"

# A method on one line that a location pragma puts on *line_number*, so that no
# spec has to write a file of that many lines.
private def action_on_line(line_number : UInt32) : String
  %(#<loc:"sample.cr",#{line_number},1>def show; Amber::Schema::OpenAPI.generate; end)
end

private def set_of_action_lines(source : String) : Set(UInt32)
  AmberLSP::Rules::Controllers::FindActionsAnsweringWithOpenAPIDocument.new(source).perform
end

describe AmberLSP::Rules::Controllers::FindActionsAnsweringWithOpenAPIDocument do
  describe "#perform" do
    it "returns the line of each method that answers with the document" do
      set_of_action_lines(<<-CRYSTAL).should eq(Set{2_u32, 10_u32})
        class OpenAPIController < ApplicationController
          def show
            Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")
          end

          def index
            nil
          end

          def legacy
            return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")
          end
        end
        CRYSTAL
    end

    context "at the boundary: two answers in one method, and a return after its end" do
      it "names the method once" do
        set_of_action_lines(<<-CRYSTAL).should eq(Set{1_u32})
          def show
            return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1") if true
            Amber::Schema::OpenAPI.generate(title: "Pets", version: "2")
          end
          CRYSTAL
      end

      it "counts a return after the method's end for no method" do
        set_of_action_lines(<<-CRYSTAL).should be_empty
          def show
            nil
          end
          return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")
          CRYSTAL
      end
    end

    context "at the boundary: a method far down in a file" do
      it "counts lines past the largest UInt16" do
        {65_535_u32, 65_536_u32}.each do |line_number|
          source = "\n" * (line_number - 1) + "def show\n  Amber::Schema::OpenAPI.generate\nend\n"
          set_of_action_lines(source).should eq(Set{line_number})
        end
      end
    end

    context "at the boundary: the first and the largest line the parser can number" do
      it "returns the line" do
        {1_u32, 2_147_483_647_u32}.each do |line_number|
          set_of_action_lines(action_on_line(line_number)).should eq(Set{line_number})
        end
      end
    end

    context "just past the boundary: line 0 and a line the parser cannot number" do
      it "returns no line" do
        {0_u32, 2_147_483_648_u32}.each do |line_number|
          set_of_action_lines(action_on_line(line_number)).should be_empty, line_number.to_s
        end
      end
    end

    context "just past the boundary: a method that is declared to return nothing" do
      it "returns no line for Nil and Void, whichever way the document is reached" do
        ["Nil", "::Nil", "Void", "::Void"].each do |return_type|
          set_of_action_lines("def show : #{return_type}\n  Amber::Schema::OpenAPI.generate\nend").should be_empty, return_type
          set_of_action_lines("def show : #{return_type}\n  return Amber::Schema::OpenAPI.generate\nend").should be_empty, return_type
        end
      end

      it "returns the line for String, for a union with Nil and for a longer name" do
        ["String", "String | Int32 | Nil", "String?", "MyApp::Nil", "NilableDocument", "NoReturn", "Bool"].each do |return_type|
          set_of_action_lines("def show : #{return_type}\n  Amber::Schema::OpenAPI.generate\nend").should eq(Set{1_u32}), return_type
          set_of_action_lines("def show : #{return_type}\n  return Amber::Schema::OpenAPI.generate\nend").should eq(Set{1_u32}), return_type
        end
      end

      it "goes on with the method after it" do
        set_of_action_lines("def show : Nil\n  Amber::Schema::OpenAPI.generate\nend\n\ndef index\n  return Amber::Schema::OpenAPI.generate\nend").should eq(Set{5_u32})
      end
    end

    context "just past the boundary: no method, or source that does not parse" do
      it "returns no line" do
        set_of_action_lines("Amber::Schema::OpenAPI.generate").should be_empty
        set_of_action_lines("return Amber::Schema::OpenAPI.generate").should be_empty
        set_of_action_lines("def show\n  Amber::Schema::OpenAPI.generate(").should be_empty
        set_of_action_lines("").should be_empty
      end
    end
  end
end
