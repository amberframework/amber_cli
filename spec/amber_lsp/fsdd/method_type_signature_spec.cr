require "../spec_helper"
require "../../../src/amber_lsp/rules/fsdd/method_type_signature_rule"

private class MethodTypeSignatureScannerProbe < AmberLSP::Rules::FSDD::MethodTypeSignatureRule
  def matching_closing_paren(text : String, open_index : UInt32) : UInt32?
    closing_paren_index(text, open_index)
  end
end

describe AmberLSP::Rules::FSDD::MethodTypeSignatureRule do
  before_each do
    AmberLSP::Rules::RuleRegistry.clear
    AmberLSP::Rules::RuleRegistry.register(AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new)
  end

  describe "#check" do
    it "flags a method with an untyped parameter" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/models/user.cr", "def foo(x)\nend\n")
      diagnostics.size.should eq(1)
      diagnostics[0].code.should eq("fsdd/method-type-signature")
      diagnostics[0].severity.should eq(AmberLSP::Rules::Severity::Warning)
      diagnostics[0].message.should contain("foo")
      diagnostics[0].message.should contain("untyped parameter")
    end

    it "flags a method with typed params but no return type" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/models/user.cr", "def bar(x : Int32)\nend\n")
      diagnostics.size.should eq(1)
      diagnostics[0].code.should eq("fsdd/method-type-signature")
      diagnostics[0].message.should contain("bar")
      diagnostics[0].message.should contain("missing return type")
    end

    it "stays quiet on a controller action with no parameters" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("/app/src/controllers/home_controller.cr", "def index\nend\n")
      diagnostics.should be_empty
    end

    it "flags an untyped parameter in a controller file" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("/app/src/controllers/home_controller.cr", "def lookup(id)\nend\n")
      diagnostics.size.should eq(1)
      diagnostics[0].message.should contain("untyped parameter")
    end

    it "stays quiet on a fully typed method" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/models/user.cr", "def baz(x : Int32) : String\nend\n")
      diagnostics.should be_empty
    end

    it "flags a method with no params and no return type" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/models/user.cr", "def greet\nend\n")
      diagnostics.size.should eq(1)
      diagnostics[0].message.should contain("missing return type")
    end

    it "stays quiet on a no-param method with return type" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/models/user.cr", "def count : Int32\nend\n")
      diagnostics.should be_empty
    end

    it "flags both issues when params are untyped AND return type is missing" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/services/calculator.cr", "def add(a, b)\nend\n")
      diagnostics.size.should eq(1)
      diagnostics[0].message.should contain("untyped parameter")
      diagnostics[0].message.should contain("missing return type")
    end

    it "stays quiet on a method with multiple typed params and return type" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      content = "def add(a : Int32, b : Int32) : Int32\nend\n"
      diagnostics = rule.check("src/services/calculator.cr", content)
      diagnostics.should be_empty
    end

    it "skips initialize methods" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/models/user.cr", "def initialize(@name : String)\nend\n")
      diagnostics.should be_empty
    end

    it "flags a method with a mix of typed and untyped params" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      content = "def process(name, count : Int32) : Bool\nend\n"
      diagnostics = rule.check("src/models/user.cr", content)
      diagnostics.size.should eq(1)
      diagnostics[0].message.should contain("untyped parameter")
    end

    it "handles multiple methods in one file" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      content = <<-CRYSTAL
      def foo(x : Int32) : String
        x.to_s
      end

      def bar(y)
        y
      end

      def qux
        42
      end
      CRYSTAL
      diagnostics = rule.check("src/models/user.cr", content)
      diagnostics.size.should eq(2)
    end

    it "produces no diagnostics for an empty file" do
      rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
      diagnostics = rule.check("src/models/user.cr", "")
      diagnostics.should be_empty
    end

    context "at the boundary: typed accessors and generic types with parentheses" do
      it "stays quiet on a no-parameter getter with a generic return type" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def trusted_origins : Array(String)
          @trusted_origins
        end
        CRYSTAL
        rule.check("src/amber/configuration/csrf_config.cr", content).should be_empty
      end

      it "stays quiet on a typed setter with generic parameter and generic return types" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def trusted_origins=(list_of_origins : Array(String)) : Array(String)
          @trusted_origins = list_of_origins
        end
        CRYSTAL
        rule.check("src/amber/configuration/csrf_config.cr", content).should be_empty
      end

      it "stays quiet on a typed class method with a generic return type" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def self.trusted_origins : Array(String)
          [] of String
        end
        CRYSTAL
        rule.check("src/amber/configuration/csrf_config.cr", content).should be_empty
      end

      it "stays quiet on nested generic parameters with commas and a generic return type" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def grouped_entries(entries : Hash(String, Array(Int32)), active : Bool) : Tuple(Int32, Array(String))
          {entries.size, entries.keys}
        end
        CRYSTAL
        rule.check("src/models/index.cr", content).should be_empty
      end

      it "stays quiet on a multi-line signature whose first line ends in a comment containing a closing parenthesis" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def build_report(title : String, # see note)
          count : Int32,
        ) : String
          title
        end
        CRYSTAL
        rule.check("src/models/report.cr", content).should be_empty
      end

      it "scans past # inside quoted defaults before the closing parenthesis" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        typed_content = <<-CRYSTAL
        def format_tag(prefix : String = "#)", marker : Char = '#') : String
          prefix
        end
        CRYSTAL
        rule.check("src/models/tag.cr", typed_content).should be_empty

        missing_return_content = <<-CRYSTAL
        def format_tag(prefix : String = "#)", marker : Char = '#')
          prefix
        end
        CRYSTAL
        diagnostics = rule.check("src/models/tag.cr", missing_return_content)
        diagnostics.size.should eq(1)
        diagnostics[0].message.should eq("Method 'format_tag' has incomplete type signature: missing return type")
      end
    end

    context "just past the boundary: missing return type or untyped setter parameter" do
      it "flags a getter missing its return type" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def trusted_origins
          @trusted_origins
        end
        CRYSTAL
        diagnostics = rule.check("src/amber/configuration/csrf_config.cr", content)
        diagnostics.should_not be_empty
        diagnostics.size.should eq(1)
        diagnostics[0].message.should eq("Method 'trusted_origins' has incomplete type signature: missing return type")
      end

      it "flags a setter missing its return type" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def trusted_origins=(list_of_origins : Array(String))
          @trusted_origins = list_of_origins
        end
        CRYSTAL
        diagnostics = rule.check("src/amber/configuration/csrf_config.cr", content)
        diagnostics.size.should eq(1)
        diagnostics[0].message.should eq("Method 'trusted_origins=' has incomplete type signature: missing return type")
      end

      it "flags a setter missing its parameter type" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def trusted_origins=(list_of_origins) : Array(String)
          @trusted_origins = list_of_origins
        end
        CRYSTAL
        diagnostics = rule.check("src/amber/configuration/csrf_config.cr", content)
        diagnostics.size.should eq(1)
        diagnostics[0].message.should eq("Method 'trusted_origins=' has incomplete type signature: untyped parameter(s)")
      end

      it "flags a setter missing both parameter type and return type" do
        rule = AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new
        content = <<-CRYSTAL
        def trusted_origins=(list_of_origins)
          @trusted_origins = list_of_origins
        end
        CRYSTAL
        diagnostics = rule.check("src/amber/configuration/csrf_config.cr", content)
        diagnostics.size.should eq(1)
        diagnostics[0].message.should eq("Method 'trusted_origins=' has incomplete type signature: untyped parameter(s), missing return type")
      end
    end
  end

  describe "#closing_paren_index" do
    it "accepts and returns UInt32 indices at the boundaries" do
      probe = MethodTypeSignatureScannerProbe.new
      result = probe.matching_closing_paren("()", 0_u32)
      result.should eq(1_u32)
      result.should be_a(UInt32)

      probe.matching_closing_paren("  (a : Array(String))", 2_u32).should eq(20_u32)
      probe.matching_closing_paren("(x : Int32, # see note)", 0_u32).should be_nil
      probe.matching_closing_paren(")", 0_u32).should be_nil
      probe.matching_closing_paren("()", 2_u32).should be_nil
    end
  end
end
