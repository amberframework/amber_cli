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

    context "at the boundary: a method inside another one" do
      it "counts a return for the inner method, and for the outer one after it" do
        list_of_action_lines(<<-CRYSTAL).should eq([2, 1])
          def outer
            def inner
              return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")
            end
            return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1") if true
            nil
          end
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
