require "./spec_helper"
require "../../src/amber_lsp/rules/controllers/action_return_rule"
require "../../src/amber_lsp/rules/controllers/naming_rule"
require "../../src/amber_lsp/check_file_for_diagnostics"

private def check_project_file(manifest : String, & : String, IO::Memory, IO::Memory ->) : Nil
  with_tempdir do |project|
    File.write(File.join(project, "shard.yml"), manifest)
    file_path = File.join(project, "main.cr")
    File.write(file_path, "puts \"hello\"\n")
    yield file_path, IO::Memory.new, IO::Memory.new
  end
end

describe AmberLSP::CheckFileForDiagnostics do
  before_each do
    AmberLSP::Rules::RuleRegistry.clear
  end

  it "prints a file and line for a real rule violation" do
    with_tempdir do |project|
      Dir.mkdir_p(File.join(project, "src/controllers"))
      file_path = File.join(project, "src/controllers/users_controller.cr")
      File.write(file_path, "class UsersHandler < Amber::Controller::Base\nend\n")
      output = IO::Memory.new
      errors = IO::Memory.new
      File.write(File.join(project, "shard.yml"), <<-YAML)
        name: amber_lsp_check_spec
        version: 0.1.0
        dependencies:
          amber:
            github: amberframework/amber
      YAML
      previous_directory = Dir.current
      begin
        Dir.cd(project)
        AmberLSP::Rules::RuleRegistry.register(AmberLSP::Rules::Controllers::NamingRule.new)
        status = AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform
        status.should eq(1)
        output.to_s.lines[0].should eq("amber-lsp: covered 1 diagnostic, 1 error")
        output.to_s.should contain("#{file_path}:1: error: amber/controller-naming")
        errors.to_s.should be_empty
      ensure
        Dir.cd(previous_directory)
      end
    end
  end

  it "accepts an action that answers with the OpenAPI document and warns for a comment about it" do
    with_tempdir do |project|
      Dir.mkdir_p(File.join(project, "src/controllers"))
      Dir.mkdir_p(File.join(project, "spec/controllers"))
      File.write(File.join(project, "shard.yml"), "name: check_file_spec\ndependencies:\n  amber:\n    version: 2.0.0\n")
      File.write(File.join(project, "spec/controllers/open_api_controller_spec.cr"), "# Controller specs.\n")
      file_path = File.join(project, "src/controllers/open_api_controller.cr")
      AmberLSP::Rules::RuleRegistry.register(AmberLSP::Rules::Controllers::ActionReturnRule.new)

      File.write(file_path, "# Serves the API's document.\nclass OpenAPIController < ApplicationController\n  # Answers with the document.\n  def show : String\n    Amber::Schema::OpenAPI.generate(title: \"Pets\", version: \"1\")\n  end\nend\n")
      output = IO::Memory.new
      AmberLSP::CheckFileForDiagnostics.new(file_path, output, IO::Memory.new).perform.should eq(0)
      output.to_s.should eq("amber-lsp: covered no diagnostics\n")

      File.write(file_path, "# Serves the API's document.\nclass OpenAPIController < ApplicationController\n  # Answers with nothing.\n  def show : Nil\n    nil # Amber::Schema::OpenAPI.generate\n  end\nend\n")
      output = IO::Memory.new
      AmberLSP::CheckFileForDiagnostics.new(file_path, output, IO::Memory.new).perform.should eq(0)
      output.to_s.should eq("amber-lsp: covered 1 diagnostic, 0 errors\n#{file_path}:4: warning: amber/action-return-type: Action 'show' does not appear to call render, redirect_to, redirect_back, respond_with, or halt!\n")
    end
  end

  describe "#perform" do
    it "prints the covered status of a readable file on stdout" do
      check_project_file("name: check_file_spec\ndependencies:\n  amber:\n    version: 2.0.0\n") do |file_path, output, errors|
        AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform.should eq(0)
        output.to_s.should eq("amber-lsp: covered no diagnostics\n")
        errors.to_s.should be_empty
      end
    end

    context "at the boundary" do
      it "prints on stdout that it declines a project it does not cover" do
        check_project_file("name: check_file_spec\n") do |file_path, output, errors|
          AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform.should eq(2)
          output.to_s.should eq("amber-lsp: declined project is not an Amber V2 stack project\n")
          errors.to_s.should be_empty
        end
      end
    end

    context "just past the boundary" do
      it "reports a missing file as a failure on stderr" do
        check_project_file("name: check_file_spec\n") do |file_path, output, errors|
          status = AmberLSP::CheckFileForDiagnostics.new("#{file_path}.missing.cr", output, errors).perform
          status.should eq(2)
          output.to_s.should be_empty
          errors.to_s.should start_with("amber-lsp: failed ")
        end
      end
    end
  end

  it "returns zero and covered status for a clean covered file" do
    with_tempdir do |project|
      Dir.mkdir_p(File.join(project, "src/controllers"))
      File.write(File.join(project, "shard.yml"), <<-YAML)
        name: amber_lsp_check_spec
        version: 0.1.0
        dependencies:
          amber:
            github: amberframework/amber
      YAML
      file_path = File.join(project, "src/controllers/posts_controller.cr")
      File.write(file_path, "class PostsController < Amber::Controller::Base\nend\n")
      AmberLSP::Rules::RuleRegistry.register(AmberLSP::Rules::Controllers::NamingRule.new)
      output = IO::Memory.new
      errors = IO::Memory.new

      status = AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform

      status.should eq(0)
      output.to_s.should eq("amber-lsp: covered no diagnostics\n")
      errors.to_s.should be_empty
    end
  end

  it "returns two and declined status for a project outside the stack" do
    with_tempdir do |project|
      File.write(File.join(project, "shard.yml"), "name: plain_crystal_app\nversion: 0.1.0\n")
      file_path = File.join(project, "main.cr")
      File.write(file_path, "puts \"hello\"\n")
      output = IO::Memory.new
      errors = IO::Memory.new

      status = AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform

      status.should eq(2)
      output.to_s.should eq("amber-lsp: declined project is not an Amber V2 stack project\n")
      errors.to_s.should be_empty
    end
  end

  it "checks a file when the rules file holds only a comment" do
    with_tempdir do |project|
      File.write(File.join(project, "shard.yml"), "name: app\nversion: 0.1.0\ndependencies:\n  amber:\n    github: amberframework/amber\n")
      File.write(File.join(project, ".amber-lsp.yml"), "# comment\n")
      file_path = File.join(project, "main.cr")
      File.write(file_path, "answer = 42\n")
      output = IO::Memory.new
      errors = IO::Memory.new

      status = AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform

      status.should eq(0)
      output.to_s.should eq("amber-lsp: covered no diagnostics\n")
      errors.to_s.should be_empty
    end
  end

  it "returns two and failed status for an invalid shard manifest" do
    with_tempdir do |project|
      File.write(File.join(project, "shard.yml"), "{{invalid yaml")
      file_path = File.join(project, "main.cr")
      File.write(file_path, "puts \"hello\"\n")
      output = IO::Memory.new
      errors = IO::Memory.new

      status = AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform

      status.should eq(2)
      output.to_s.should be_empty
      errors.to_s.should start_with("amber-lsp: failed shard.yml")
    end
  end

  it "returns one with a crystal/syntax-error diagnostic for a broken Crystal file" do
    with_tempdir do |project|
      Dir.mkdir_p(File.join(project, "src"))
      File.write(File.join(project, "shard.yml"), <<-YAML)
        name: amber_lsp_syntax_spec
        version: 0.1.0
        dependencies:
          amber:
            github: amberframework/amber
      YAML
      file_path = File.join(project, "src/syntax_repro.cr")
      File.write(file_path, "p(begin\n\"abc\nend)\n")
      output = IO::Memory.new
      errors = IO::Memory.new

      status = AmberLSP::CheckFileForDiagnostics.new(file_path, output, errors).perform

      status.should eq(1)
      output.to_s.lines[0].should eq("amber-lsp: covered 1 diagnostic, 1 error")
      output.to_s.should contain("#{file_path}:4: error: crystal/syntax-error: Unterminated string literal")
      errors.to_s.should be_empty
    end
  end
end
