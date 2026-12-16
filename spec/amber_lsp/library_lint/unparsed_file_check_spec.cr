require "./spec_helper"

private UNPARSED_SOURCE = "module Sample\n  def ready : Nil\n    work\n  end\n"

describe "amber-lsp check with library/unparsed-file" do
  context "golden: a file that parses is checked by every rule" do
    it "checks a version file set from a macro expression that runs a command" do
      version_source = "module Sample\n  VERSION = {{ `shards version \#{__DIR__}`.strip.stringify }}\n\n  def self.quiet_call : Nil\n    work\n  rescue\n    nil\n  end\nend\n"
      exit_code, output, error_output = run_library_lint_for_files({"src/sample/version.cr" => version_source}, ["--all"])

      exit_code.should eq(1)
      error_output.should be_empty
      output.should contain("src/sample/version.cr:6:3 [blocking] library/swallowed-rescue")
      output.should_not contain("library/unparsed-file")
    end
  end

  context "at the boundary: an empty file" do
    it "reports nothing" do
      exit_code, output, error_output = run_library_lint_for_files({"src/empty.cr" => ""}, ["--all"])

      exit_code.should eq(0)
      error_output.should be_empty
      output.should contain("0 issues (0 blocking, 0 advisory)")
    end
  end

  context "just past the boundary: a file with one parse error" do
    it "reports exactly one blocking finding with the error and its line" do
      files = {
        "src/broken.cr" => UNPARSED_SOURCE,
        "src/fine.cr"   => "def quiet_call : Nil\n  work\nrescue\n  nil\nend\n",
      }
      exit_code, output, error_output = run_library_lint_for_files(files, ["--all"])

      exit_code.should eq(1)
      error_output.should be_empty
      output.lines.select(&.starts_with?("src/broken.cr")).should eq([
        "src/broken.cr:5:1 [blocking] library/unparsed-file: File could not be parsed, so no other rule checked it: expecting identifier 'end', not 'EOF' (line 5)",
      ])
      output.should contain("src/fine.cr:3:1 [blocking] library/swallowed-rescue")
      output.should contain("2 issues (2 blocking, 0 advisory)")
    end
  end

  context "when --since sees only a deleted line" do
    it "reports the file although the error line was not added" do
      source_before = "module Sample\n  def ready : Nil\n    work\n  end\nend\n"
      exit_code, output, error_output = run_library_lint_with_git_changes(
        {"src/sample.cr" => source_before},
        {"src/sample.cr" => UNPARSED_SOURCE},
      )

      exit_code.should eq(1)
      error_output.should be_empty
      output.should contain("src/sample.cr:5:1 [blocking] library/unparsed-file")
    end
  end

  context "when the rule is disabled in .amber-lsp.yml" do
    it "reports nothing" do
      configuration = "rules:\n  library/unparsed-file:\n    enabled: false\n"
      exit_code, output, error_output = run_library_lint_for_files({"src/broken.cr" => UNPARSED_SOURCE}, ["--all"], configuration)

      exit_code.should eq(0)
      error_output.should be_empty
      output.should contain("0 issues (0 blocking, 0 advisory)")
    end
  end

  context "when an exclusion covers a carried-in path" do
    it "reports the unparsed carried-in file" do
      configuration = "exclude_patterns:\n  - src/vendored/**/*.cr\n"
      exit_code, output, error_output = run_library_lint_for_files(
        {"src/vendored/broken.cr" => UNPARSED_SOURCE},
        ["--all", "--carried-in", "src/vendored"],
        configuration,
      )

      exit_code.should eq(1)
      error_output.should be_empty
      output.should contain("src/vendored/broken.cr:5:1 [blocking] library/unparsed-file")
    end
  end
end
