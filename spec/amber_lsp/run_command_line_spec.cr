require "./spec_helper"
require "../../src/amber_lsp/run_command_line"

private def run_command_line(list_of_arguments : Array(String)) : Tuple(UInt8, String, String)
  input = IO::Memory.new("request")
  output = IO::Memory.new
  error_output = IO::Memory.new
  server_runner = ->(source : IO, destination : IO) : Nil { destination << "server: " << source.gets_to_end }
  status = AmberLSP::RunCommandLine.new(list_of_arguments, input, output, error_output, server_runner).perform
  {status, output.to_s, error_output.to_s}
end

describe AmberLSP::RunCommandLine do
  describe "#perform" do
    it "prints usage for each help alias" do
      %w[--help -h help].each do |argument|
        run_command_line([argument]).should eq({0_u8, "#{AmberLSP::USAGE}\n", ""})
      end
    end

    it "prints the version of this build" do
      run_command_line(["--version"]).should eq({0_u8, "#{AmberLSP.version_line}\n", ""})
    end

    it "routes subcommand help to each handler" do
      {
        "lookup"  => AmberLSP::Lookup::RunLookupCommand::USAGE,
        "hint"    => AmberLSP::Lookup::RunHintCommand::USAGE,
        "check"   => AmberLSP::LibraryLint::ParseLibraryLintCheckOptions::USAGE,
        "context" => AmberLSP::LibraryRulePacks::PrintDetectedRulePackContexts::USAGE,
      }.each do |command, usage|
        run_command_line([command, "--help"]).should eq({0_u8, "#{usage}\n", ""})
      end
    end

    it "lets the subcommand handle a later --version" do
      run_command_line(%w[lookup --version]).should eq({2_u8, "", "amber-lsp lookup failed: Unknown lookup option --version\n"})
    end

    context "at the boundary" do
      it "runs the server with no arguments or the ones editors pass" do
        [
          [] of String,
          ["--stdio"],
          ["--clientProcessId=1"],
          ["--stdio", "--clientProcessId=4194304"],
          ["--clientProcessId=4194304", "--stdio"],
        ].each do |list_of_arguments|
          run_command_line(list_of_arguments).should eq({0_u8, "server: request", ""})
        end
      end

      it "checks a single file" do
        run_command_line(%w[--check src/amber_lsp/version.cr]).should eq({0_u8, "amber-lsp: covered no diagnostics\n", ""})
      end
    end

    context "just past the boundary" do
      it "requires a file after --check" do
        run_command_line(["--check"]).should eq({2_u8, "", "Usage: amber-lsp --check FILE.cr\n"})
      end

      it "rejects one extra argument after a standalone mode" do
        %w[--help -h help --version --stdio].each do |argument|
          status, output, error_output = run_command_line([argument, "--bad"])
          status.should eq(2)
          output.should be_empty
          error_output.should eq("amber-lsp: unexpected argument '--bad' after '#{argument}'\n#{AmberLSP::USAGE}\n")
        end
      end

      it "refuses a client process id that is not a number" do
        ["--clientProcessId", "--clientProcessId=", "--clientProcessId=1x"].each do |argument|
          run_command_line([argument]).should eq({2_u8, "", "amber-lsp: unknown option '#{argument}'\n#{AmberLSP::USAGE}\n"})
          run_command_line(["--stdio", argument]).should eq({2_u8, "", "amber-lsp: unexpected argument '#{argument}' after '--stdio'\n#{AmberLSP::USAGE}\n"})
        end
      end

      it "distinguishes an empty word, an unknown option, and the lint typo from server startup" do
        {
          ""     => "unknown command ''",
          "-x"   => "unknown option '-x'",
          "lint" => "unknown command 'lint' (use 'amber-lsp check' to lint)",
        }.each do |word, message|
          run_command_line([word]).should eq({2_u8, "", "amber-lsp: #{message}\n#{AmberLSP::USAGE}\n"})
        end
      end
    end
  end
end
