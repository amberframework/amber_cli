require "./spec_helper"

private def with_project_below_git_top_level(& : String, String -> Nil) : Nil
  with_tempdir do |top_level_path|
    root_path = File.join(top_level_path, "project")
    write_library_lint_fixture_files(root_path, {"src/widget.cr" => "def ready : Nil\nend\n"})
    run_library_lint_git_command(top_level_path, ["init", "-q"])
    run_library_lint_git_command(top_level_path, ["config", "user.name", "Spec Runner"])
    run_library_lint_git_command(top_level_path, ["config", "user.email", "spec@example.invalid"])
    run_library_lint_git_command(top_level_path, ["add", "-A"])
    run_library_lint_git_command(top_level_path, ["commit", "-m", "base fixture"])
    yield top_level_path, root_path
  end
end

describe AmberLSP::Rules::Library::Support::GitChangedLines do
  describe "#base_source_for" do
    it "returns the file at the merge base from a root below the git top level" do
      with_project_below_git_top_level do |_top_level_path, root_path|
        File.write(File.join(root_path, "src/widget.cr"), "def ready : Nil\n  # changed\nend\n")
        changed_lines = AmberLSP::Rules::Library::Support::GitChangedLines.new(root_path, "HEAD").perform

        changed_lines.base_source_for("src/widget.cr").should eq("def ready : Nil\nend\n")
        changed_lines.base_source_for("./src/widget.cr").should eq("def ready : Nil\nend\n")
      end
    end

    context "at the boundary: a file added since the merge base" do
      it "returns nil" do
        with_project_below_git_top_level do |_top_level_path, root_path|
          write_library_lint_fixture_files(root_path, {"src/added.cr" => "def added : Nil\nend\n"})
          changed_lines = AmberLSP::Rules::Library::Support::GitChangedLines.new(root_path, "HEAD").perform

          changed_lines.base_source_for("src/added.cr").should be_nil
        end
      end
    end

    context "just past the boundary: the merge base has not been read" do
      it "returns nil before #perform" do
        with_project_below_git_top_level do |_top_level_path, root_path|
          changed_lines = AmberLSP::Rules::Library::Support::GitChangedLines.new(root_path, "HEAD")

          changed_lines.base_source_for("src/widget.cr").should be_nil
        end
      end
    end
  end
end
