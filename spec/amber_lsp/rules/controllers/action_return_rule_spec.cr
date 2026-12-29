require "../../spec_helper"
require "../../../../src/amber_lsp/rules/controllers/action_return_rule"

# The warnings for a controller whose only action `show` has *body*.
private def list_of_warnings_for_action(body : String, return_type : String? = nil) : Array(String)
  content = String.build do |source|
    source << "class OpenAPIController < ApplicationController\n  def show"
    source << " : " << return_type if return_type
    source << '\n'
    body.each_line { |line| source << "    " << line << '\n' }
    source << "  end\nend\n"
  end
  list_of_diagnostics = AmberLSP::Rules::Controllers::ActionReturnRule.new.check("src/controllers/open_api_controller.cr", content)
  list_of_diagnostics.map { |diagnostic| "#{diagnostic.code}: #{diagnostic.message}" }
end

describe AmberLSP::Rules::Controllers::ActionReturnRule do
  before_each do
    AmberLSP::Rules::RuleRegistry.clear
    AmberLSP::Rules::RuleRegistry.register(AmberLSP::Rules::Controllers::ActionReturnRule.new)
  end

  describe "#check" do
    it "produces no diagnostics when actions call render" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          render("index.ecr")
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics when actions call redirect_to" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def create
          redirect_to "/home"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics when actions call redirect_back" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def back
          redirect_back
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics when actions call respond_with" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def show
          respond_with do
            json({ name: "test" })
          end
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics when actions call halt!" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def restricted
          halt!(403, "Forbidden")
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics when actions use application response helpers" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          respond_json(200, {ok: true})
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics when actions write the response directly" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          context.response.print("ok")
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics when actions hand the response to a writer helper" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def connect
          send_event(context.response, "endpoint")
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    context "at the boundary: the OpenAPI document is what the action returns" do
      {
        "as its last value, over several lines, as Amber's docs/guides/schema-api.md writes it" => <<-CRYSTAL,
          response.content_type = "application/json"
          Amber::Schema::OpenAPI.generate(
            title: "Pet Tracker API",
            version: "2.0.0"
          )
          CRYSTAL
        "from the top-level namespace"     => %(::Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")),
        "with an explicit return"          => %(return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")),
        "with a return after a proc"       => %(size = -> { 2 }\nreturn Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")),
        "with an early return in a branch" => %(return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1") if params["json"]?\nnil),
        "in the first branch of an if"     => %(if params["json"]?\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nelse\n  nil\nend),
        "in the else branch of an unless"  => %(unless params["html"]?\n  nil\nelse\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nend),
        "in one branch of a case"          => %(case params["format"]?\nwhen "json"\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nend),
        "in the else branch of a case"     => %(case params["format"]?\nwhen "html"\n  nil\nelse\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nend),
        "before a rescue"                  => %(begin\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nrescue ArgumentError\n  nil\nend),
        "after a rescue"                   => %(begin\n  Pet.count\nrescue ArgumentError\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nend),
      }.each do |description, body|
        it "accepts the document #{description}" do
          list_of_warnings_for_action(body).should eq([] of String)
        end
      end
    end

    context "just past the boundary: the action only mentions the OpenAPI document" do
      {
        "a comment line"               => %(# Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")),
        "a comment after the value"    => %(nil # Amber::Schema::OpenAPI.generate),
        "a string"                     => %("Amber::Schema::OpenAPI.generate"),
        "a longer method name"         => %(Amber::Schema::OpenAPI.generated_at),
        "a method name with a mark"    => %(Amber::Schema::OpenAPI.generate!),
        "another type"                 => %(MyApp::OpenAPI.generate(title: "Pets", version: "1")),
        "a longer type name"           => %(OtherAmber::Schema::OpenAPI.generate(title: "Pets", version: "1")),
        "a type inside another one"    => %(MyApp::Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")),
        "a call without a receiver"    => %(generate(title: "Pets", version: "1")),
        "a discarded result"           => %(Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nnil),
        "a result kept in a variable"  => %(document = Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\ndocument.size),
        "a result discarded in ensure" => %(begin\n  nil\nensure\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nend),
        "a value before an else"       => %(begin\n  Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nrescue ArgumentError\n  nil\nelse\n  nil\nend),
        "the return of a proc"         => %(document = -> { return Amber::Schema::OpenAPI.generate(title: "Pets", version: "1") }\nnil),
        "a return of something else"   => %(return nil unless Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")\nnil),
        "source that does not parse"   => %(Amber::Schema::OpenAPI.generate(title: )),
      }.each do |description, body|
        it "warns once for #{description}" do
          list_of_warnings = list_of_warnings_for_action(body)
          list_of_warnings.should_not be_empty
          list_of_warnings.should eq([
            "amber/action-return-type: Action 'show' does not appear to call render, redirect_to, redirect_back, respond_with, or halt!",
          ])
        end
      end

      it "warns once when the action is declared to return nothing" do
        document = %(Amber::Schema::OpenAPI.generate(title: "Pets", version: "1"))
        ["Nil", "Void"].each do |return_type|
          [document, "return #{document}"].each do |body|
            list_of_warnings_for_action(body, return_type).should eq([
              "amber/action-return-type: Action 'show' does not appear to call render, redirect_to, redirect_back, respond_with, or halt!",
            ]), "#{return_type}: #{body}"
          end
        end
      end

      it "accepts the document of an action declared to return it" do
        document = %(Amber::Schema::OpenAPI.generate(title: "Pets", version: "1"))
        ["String", "String | Int32 | Nil"].each do |return_type|
          [document, "return #{document}"].each do |body|
            list_of_warnings_for_action(body, return_type).should eq([] of String), "#{return_type}: #{body}"
          end
        end
      end

      it "warns for the action beside the one that returns the document" do
        content = <<-CRYSTAL
        class OpenAPIController < ApplicationController
          def show
            Amber::Schema::OpenAPI.generate(title: "Pets", version: "1")
          end

          def index
            nil
          end
        end
        CRYSTAL

        list_of_diagnostics = AmberLSP::Rules::Controllers::ActionReturnRule.new.check("src/controllers/open_api_controller.cr", content)
        list_of_diagnostics.map { |diagnostic| {diagnostic.code, diagnostic.range.start.line} }.should eq([{"amber/action-return-type", 5}])
      end
    end

    it "skips class methods and controller support files" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def self.build
          "helper"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      rule.check("src/controllers/home_controller.cr", content).should be_empty
      rule.check("src/controllers/application_controller.cr", content).should be_empty
      rule.check("src/controllers/concerns/session_state.cr", content).should be_empty
    end

    it "reports warning when action does not call any response method" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          @users = User.all
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.size.should eq(1)
      diagnostics[0].code.should eq("amber/action-return-type")
      diagnostics[0].severity.should eq(AmberLSP::Rules::Severity::Warning)
      diagnostics[0].message.should contain("index")
      diagnostics[0].message.should contain("render")
    end

    it "skips private methods" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          render("index.ecr")
        end

        private def get_current_user
          "helper"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "skips methods after private keyword" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          render("index.ecr")
        end

        private

        def logged_in?
          "helper"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "skips methods after protected keyword" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          render("index.ecr")
        end

        protected

        def establish_session
          "helper"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "skips methods declared with protected def" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          render("index.ecr")
        end

        protected def begin_mfa_challenge
          "helper"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.should be_empty
    end

    it "treats methods after public keyword as actions" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        protected

        public

        def index
          @users = User.all
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.size.should eq(1)
      diagnostics[0].message.should contain("index")
    end

    it "resets visibility when the next controller class starts" do
      content = <<-CRYSTAL
      class AuthController < ApplicationController
        private

        def session_helper
          "helper"
        end
      end

      class UsersController < ApplicationController
        def index
          @users = User.all
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/users_controller.cr", content)
      diagnostics.size.should eq(1)
      diagnostics[0].message.should contain("index")
    end

    it "skips files not in controllers/ directory" do
      content = <<-CRYSTAL
      class SomeService
        def call
          "no render needed"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/services/some_service.cr", content)
      diagnostics.should be_empty
    end

    it "produces no diagnostics for empty files" do
      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", "")
      diagnostics.should be_empty
    end

    it "handles multiple actions with mixed compliance" do
      content = <<-CRYSTAL
      class HomeController < ApplicationController
        def index
          render("index.ecr")
        end

        def show
          @user = User.find(params[:id])
        end

        def create
          redirect_to "/home"
        end
      end
      CRYSTAL

      rule = AmberLSP::Rules::Controllers::ActionReturnRule.new
      diagnostics = rule.check("src/controllers/home_controller.cr", content)
      diagnostics.size.should eq(1)
      diagnostics[0].message.should contain("show")
    end
  end
end
