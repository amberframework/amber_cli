require "../spec_helper"
require "../../../src/amber_lsp/lookup/verify_api_query"

describe AmberLSP::Lookup::VerifyAPIQuery do
  describe "#perform" do
    it "reports a return type while the project entry point stays idle" do
      with_probe_project do |project|
        marker = File.join(project, "started")
        main = File.join(project, "src", "amber_lsp_probe_fixture.cr")
        File.write(main, "File.write(#{marker.inspect}, \"started\")\n" + File.read(main))

        File.exists?(marker).should be_false
        result = verify_indexed_class_method(project, "select")
        result.status.should eq("present")
        result.verified_return_type.should eq("String")
        File.exists?(marker).should be_false
      end
    end

    context "at the boundary of the compiler type report" do
      it "keeps a returned class, a second class and their union distinct from Object" do
        with_probe_project do |project|
          {
            "self_class"   => "ProbeAPI::Child.class",
            "string_class" => "String.class",
            "either_class" => "Int32.class | String.class",
          }.each do |name, expected|
            result = verify_indexed_class_method(project, name)
            result.output.should eq("verified type: #{expected}")
            result.verified_return_type.should eq(expected)
            result.list_of_verified_entries.first.verified_return_type.should eq(expected)
          end
        end
      end

      it "keeps the complete compiler type for unions, nested unions and single types" do
        with_probe_project do |project|
          {
            "maybe_text"    => "String | Nil",
            "many_values"   => "Array(Int32 | String)",
            "nothing"       => "Nil",
            "never_returns" => "NoReturn",
            "large_count"   => "UInt64",
          }.each do |name, expected|
            result = verify_indexed_class_method(project, name)
            result.output.should eq("verified type: #{expected}")
            result.verified_return_type.should eq(expected)
            result.list_of_verified_entries.first.verified_return_type.should eq(expected)
          end
        end
      end
    end

    context "just past the boundary of the compiler type report" do
      it "keeps an undefined method in a present overload as a type-check failure" do
        with_probe_project do |project|
          result = verify_indexed_class_method(project, "broken")
          result.status.should eq("present")
          result.verified_return_type.should be_nil
          reason = result.list_of_verified_entries.first.verification_skip_reason
          reason.should_not be_nil
          result.output.should eq("type check skipped: #{reason}")
          result.output.starts_with?("type check skipped: compiler could not type-check this overload: ").should be_true
          result.output.lines.last.should eq("Error: undefined method 'absent_for_this_probe' for String")
        end
      end

      it "accepts only a complete final type error from a failed compiler check" do
        with_probe_project do |project|
          compiler = File.join(project, "diagnostic-compiler")
          File.write(compiler, <<-SH)
            #!/bin/sh
            test "$1" = build && test "$2" = --no-codegen || exit 90
            case "$3" in
              */probe.cr) exit 0 ;;
              --no-color) ;;
              *) exit 91 ;;
            esac
            cat diagnostic >&2
            if test -e success; then exit 0; fi
            exit 1
            SH
          File.chmod(compiler, 0o700_u16)
          marker = "Error: AMBER_LSP_VERIFIED_TYPE:"
          report = "#{marker} UInt64"
          problem = "Error: undefined method"
          ["", marker, "#{marker} ()", "#{marker} ( )", "source: #{report}", report + "\n" + problem, problem, report].each do |line|
            File.write(File.join(project, "diagnostic"), line)
            result = verify_indexed_class_method(project, "select", compiler)
            if line == report
              result.output.should eq("verified type: UInt64")
              result.verified_return_type.should eq("UInt64")
            else
              result.verified_return_type.should be_nil
              result.output.should eq("type check skipped: compiler could not type-check this overload: #{line}")
            end
          end

          File.write(File.join(project, "success"), "")
          result = verify_indexed_class_method(project, "select", compiler)
          result.verified_return_type.should be_nil
          result.output.should eq("type check skipped: compiler did not report a return type")
        end
      end
    end
  end

  it "upgrades unknown instance and inherited class methods to present" do
    with_probe_project do |project|
      instance_result = verify_query(project, "ProbeAPI::Child#inherited_api")
      class_result = verify_query(project, "ProbeAPI::Child.inherited_class_api")
      extension_result = verify_query(project, "ProbeAPI::Child.extended_class_api")
      instance_result.status.should eq("present")
      class_result.status.should eq("present")
      extension_result.status.should eq("present")
      instance_result.elapsed_milliseconds.should be >= 0
    end
  end

  it "upgrades unknown methods and missing types to absent" do
    with_probe_project do |project|
      method_result = verify_query(project, "ProbeAPI::Child#missing_api")
      type_result = verify_query(project, "ProbeAPI::MissingType")

      method_result.status.should eq("absent")
      method_result.output.should contain("AMBER_LSP_PROBE_ABSENT")
      type_result.status.should eq("absent")
    end
  end

  it "narrows bare method candidates to the first verified owner" do
    with_probe_project do |project|
      absent_candidate = probe_method("ProbeAPI::FirstCandidate", "where")
      present_candidate = probe_method("ProbeAPI::SecondCandidate", "where")
      resolution = AmberLSP::Lookup::APIResolution.new(
        "where",
        "bare_method",
        nil,
        [absent_candidate, present_candidate],
      )

      result = AmberLSP::Lookup::VerifyAPIQuery.new(project, "where", resolution).perform

      result.status.should eq("present")
      result.verified_entry.should_not be_nil
      result.verified_entry.try(&.owner).should eq("ProbeAPI::SecondCandidate")
    end
  end

  it "reports the compiler return type for an indexed overload with an unknown docs type" do
    with_probe_project do |project|
      entry = probe_method("ProbeAPI::Child", "select", "class", "()", "unknown")
      resolution = AmberLSP::Lookup::APIResolution.new(
        "ProbeAPI::Child.select",
        "class_method",
        nil,
        [entry],
      )

      result = AmberLSP::Lookup::VerifyAPIQuery.new(project, resolution.query, resolution).perform

      result.status.should eq("present")
      result.output.should contain("verified type: String")
    end
  end

  it "reports a reason when an overload cannot be type checked because it has a splat" do
    with_probe_project do |project|
      entry = probe_method("ProbeAPI::Child", "choices", "class", "(*fields : String)", "unknown")
      resolution = AmberLSP::Lookup::APIResolution.new(
        "ProbeAPI::Child.choices",
        "class_method",
        nil,
        [entry],
      )

      result = AmberLSP::Lookup::VerifyAPIQuery.new(project, resolution.query, resolution).perform

      result.output.should contain("type check skipped: splat parameters are unsupported")
      result.status.should eq("present")
    end
  end

  it "builds a typed call from declared parameter types" do
    with_probe_project do |project|
      entry = probe_method("ProbeAPI::Child", "convert", "instance", "(value : String)", "unknown")
      resolution = AmberLSP::Lookup::APIResolution.new(
        "ProbeAPI::Child#convert",
        "instance_method",
        nil,
        [entry],
      )

      result = AmberLSP::Lookup::VerifyAPIQuery.new(project, resolution.query, resolution).perform

      result.status.should eq("present")
      result.verified_return_type.should eq("String")
      result.list_of_verified_entries.first.verified_return_type.should eq("String")
    end
  end

  it "skips block and untyped parameters with a reason" do
    with_probe_project do |project|
      untyped_entry = probe_method("ProbeAPI::Child", "untyped_parameter", "class", "(value)", "unknown")
      untyped_resolution = AmberLSP::Lookup::APIResolution.new(
        "ProbeAPI::Child.untyped_parameter",
        "class_method",
        nil,
        [untyped_entry],
      )
      block_entry = probe_method("ProbeAPI::Child", "transform", "class", "(&block : String -> Bool)", "unknown")
      block_resolution = AmberLSP::Lookup::APIResolution.new(
        "ProbeAPI::Child.transform",
        "class_method",
        nil,
        [block_entry],
      )

      untyped_result = AmberLSP::Lookup::VerifyAPIQuery.new(project, untyped_resolution.query, untyped_resolution).perform
      block_result = AmberLSP::Lookup::VerifyAPIQuery.new(project, block_resolution.query, block_resolution).perform

      untyped_result.output.should contain("type check skipped: parameters without declared types are unsupported")
      block_result.output.should contain("type check skipped: block parameters are unsupported")
    end
  end

  it "returns unavailable when the query cannot be represented safely" do
    with_probe_project do |project|
      result = verify_query(project, "ProbeAPI::Child#safe_name; puts 1")

      result.status.should eq("unavailable")
    end
  end
end

private def verify_query(project : String, query : String) : AmberLSP::Lookup::APIProbeResult
  resolution = AmberLSP::Lookup::APIResolution.new(query, "unknown")
  AmberLSP::Lookup::VerifyAPIQuery.new(project, query, resolution).perform
end

private def verify_indexed_class_method(project : String, name : String, compiler : String = AmberLSP::Lookup.default_compiler_command) : AmberLSP::Lookup::APIProbeResult
  entry = probe_method("ProbeAPI::Child", name, "class", "()", "unknown")
  resolution = AmberLSP::Lookup::APIResolution.new("ProbeAPI::Child.#{name}", "class_method", nil, [entry])
  AmberLSP::Lookup::VerifyAPIQuery.new(project, resolution.query, resolution, compiler).perform
end

private def probe_method(
  owner : String,
  name : String,
  method_kind : String = "instance",
  args_string : String = "",
  declared_return_type : String = "",
) : AmberLSP::Lookup::APIIndexMethod
  AmberLSP::Lookup::APIIndexMethod.new(
    owner,
    name,
    method_kind,
    args_string,
    declared_return_type,
    nil,
    "src/probe_api.cr",
    1,
    "fixture",
    false,
    false,
  )
end

private def with_probe_project(&)
  with_tempdir do |project|
    Dir.mkdir_p(File.join(project, "src"))
    File.write(File.join(project, "shard.yml"), <<-YAML)
      name: amber_lsp_probe_fixture
      version: 0.1.0
      targets:
        amber_lsp_probe_fixture:
          main: src/amber_lsp_probe_fixture.cr
      YAML
    File.write(File.join(project, "src", "amber_lsp_probe_fixture.cr"), <<-CRYSTAL)
      module ProbeAPI
        module ClassExtensions
          def extended_class_api
          end
        end

        module InstanceExtensions
          def where
          end
        end

        class Parent
          def inherited_api
          end

          def self.inherited_class_api
          end
        end

        class Child < Parent
          extend ClassExtensions

          def self.select : String
            "selected"
          end

          def self.maybe_text : String?
            "yes" if ARGV.empty?
          end

          def self.many_values : Array(Int32 | String)
            [1, "two"]
          end

          def self.nothing : Nil
          end

          def self.never_returns : NoReturn
            raise "This method is inspected only"
          end

          def self.large_count : UInt64
            UInt64::MAX
          end

          def self.self_class
            self
          end

          def self.string_class
            String
          end

          def self.either_class
            ARGV.empty? ? Int32 : String
          end

          def self.broken
            "text".absent_for_this_probe
          end

          def self.choices(*fields : String) : Array(String)
            fields.to_a
          end

          def self.untyped_parameter(value)
            value.to_s
          end

          def self.transform(&block : String -> Bool) : String
            block.call("value") ? "yes" : "no"
          end

          def convert(value : String) : String
            value
          end
        end

        class FirstCandidate
        end

        class SecondCandidate
          include InstanceExtensions
        end
      end
      CRYSTAL
    yield project
  end
end
