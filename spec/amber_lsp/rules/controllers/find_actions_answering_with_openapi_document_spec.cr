require "../../spec_helper"
require "../../../../src/amber_lsp/rules/controllers/find_actions_answering_with_openapi_document"

private def list_of_action_lines(source : String) : Array(Int32)
  AmberLSP::Rules::Controllers::FindActionsAnsweringWithOpenAPIDocument.new(source).perform
end

describe AmberLSP::Rules::Controllers::FindActionsAnsweringWithOpenAPIDocument do
  describe "#perform" do
    it "returns the line of each method that answers with the document" do
      list_of_action_lines(<<-CRYSTAL).should eq([2, 10])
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
        list_of_action_lines(<<-CRYSTAL).should eq([1])
          def show
            return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1") if true
            Amber::Schema::OpenAPI.generate(title: "Pets", version: "2")
          end
          CRYSTAL
      end

      it "counts a return after the method's end for no method" do
        list_of_action_lines(<<-CRYSTAL).should be_empty
          def show
            nil
          end
          return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")
          CRYSTAL
      end
    end

    context "just past the boundary: no method, or source that does not parse" do
      it "returns no line" do
        list_of_action_lines("Amber::Schema::OpenAPI.generate").should be_empty
        list_of_action_lines("return Amber::Schema::OpenAPI.generate").should be_empty
        list_of_action_lines("def show\n  Amber::Schema::OpenAPI.generate(").should be_empty
        list_of_action_lines("").should be_empty
      end
    end
  end
end
