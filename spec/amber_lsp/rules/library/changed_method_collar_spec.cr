require "../../library_lint/spec_helper"

private COMMENTED_SOURCE = <<-CRYSTAL
  module Sample
    class Widget
      def process(value : Int32) : String
        label = "item#1" # label keeps its hash
        if value > 0 # positive branch
          label
        else
          value.to_s
        end
        label + "!" # step
      end
    end
  end
  CRYSTAL

private UNCOLLARED_SPEC_SOURCE = "describe \"#process\" do\n  it \"handles a value\" do\n    process(5).should eq(\"item#1\")\n  end\nend"

private def run_commented_method_check(source_after : String) : Tuple(Int32, String, String)
  run_library_lint_with_git_changes(
    {"src/widget.cr" => COMMENTED_SOURCE, "spec/widget_spec.cr" => UNCOLLARED_SPEC_SOURCE},
    {"src/widget.cr" => source_after},
  )
end

describe AmberLSP::Rules::Library::ChangedMethodCollar do
  describe "check-project behavior" do
    context "golden: a changed public method has all three collars" do
      it "passes" do
        source_before = "module Sample\n  class Widget\n    def process(value : Int32) : Int32\n      if value > 0\n        value\n      else\n        value\n      end\n      value + 1\n    end\n  end\nend"
        source_after = source_before.sub("value + 1", "value + 2")
        spec_source = <<-CRYSTAL
          describe "#process" do
            context "at the boundary: last accepted value" do
              it "accepts the value" do
                process(10).should eq(10)
              end
            end
            context "just past the boundary: first rejected value" do
              it "rejects the value" do
                expect_raises(ArgumentError) { raise ArgumentError.new("outside") }
              end
            end
            it "handles a typical value" do
              process(5).should eq(5)
            end
          end
          CRYSTAL
        base_files = {
          "src/widget.cr"       => source_before,
          "spec/widget_spec.cr" => spec_source,
        }
        changed_files = {"src/widget.cr" => source_after}
        exit_code, output, error_output = run_library_lint_with_git_changes(base_files, changed_files)

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end
    end

    context "at the boundary: a changed method body line" do
      it "reports at the public def line when its describe has no collars" do
        source_before = "module Sample\n  class Widget\n    def process(value : Int32) : Int32\n      if value > 0\n        value\n      else\n        value\n      end\n      value + 1\n    end\n  end\nend"
        source_after = source_before.sub("value + 1", "value + 2")
        spec_source = "describe \"#process\" do\n  it \"handles a value\" do\n    process(5).should eq(5)\n  end\nend"
        base_files = {
          "src/widget.cr"       => source_before,
          "spec/widget_spec.cr" => spec_source,
        }
        changed_files = {"src/widget.cr" => source_after}
        exit_code, output, error_output = run_library_lint_with_git_changes(base_files, changed_files)

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("src/widget.cr:3:")
        output.should contain("library/changed-method-collar")
        output.should contain("Method #process is missing:")
      end
    end

    context "golden: a changed method whose describe has no collars" do
      it "is reported when one code token changes on a line that also carries a comment" do
        exit_code, output, error_output = run_commented_method_check(COMMENTED_SOURCE.sub(%(label + "!" # step), %(label + "?" # step)))

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("src/widget.cr:3:5 [blocking] library/changed-method-collar: Method #process is missing:")
      end
    end

    context "at the boundary: an edit that changes only comments" do
      it "is not a change when only a trailing comment is edited" do
        exit_code, output, error_output = run_commented_method_check(COMMENTED_SOURCE.sub("# step", "# final step"))

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end

      it "is not a change when a whole-line comment is added inside the body" do
        source_after = COMMENTED_SOURCE.sub(%(      label + "!"), %(      # The label ends with a mark.\n      label + "!"))
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end

      it "is not a change when every comment in the body is reworded" do
        source_after = COMMENTED_SOURCE.sub("# label keeps its hash", "# hash stays").sub("# positive branch", "# above zero").sub("# step", "# done")
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end
    end

    context "just past the boundary: an edit that changes code next to a comment" do
      it "is a change when a string literal holding # changes after the #" do
        exit_code, output, error_output = run_commented_method_check(COMMENTED_SOURCE.sub(%("item#1"), %("item#2")))

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("src/widget.cr:3:5 [blocking] library/changed-method-collar: Method #process is missing:")
      end

      it "is a change when two code lines swap places" do
        source_after = COMMENTED_SOURCE.sub(%(        label\n      else\n        value.to_s), %(        value.to_s\n      else\n        label))
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("library/changed-method-collar: Method #process is missing:")
      end

      it "is a change when a comment edit comes with a visibility change" do
        source_after = COMMENTED_SOURCE.sub("    def process", "    protected def process").sub("# step", "# final step")
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("library/changed-method-collar")
      end
    end
  end
end
