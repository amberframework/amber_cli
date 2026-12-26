require "./spec_helper"
require "../../src/amber_lsp/run_command_line"
require "../../src/amber_lsp/rules/fsdd/method_type_signature_rule"

private def run_command_line(list_of_arguments : Array(String)) : Tuple(UInt8, String, String)
  input = IO::Memory.new("request")
  output = IO::Memory.new
  error_output = IO::Memory.new
  server_runner = ->(source : IO, destination : IO) : Nil { destination << "server: " << source.gets_to_end }
  status = AmberLSP::RunCommandLine.new(list_of_arguments, input, output, error_output, server_runner).perform
  {status, output.to_s, error_output.to_s}
end

private def usage_error(message : String) : Tuple(UInt8, String, String)
  {2_u8, "", "amber-lsp: #{message}\n#{AmberLSP::USAGE}\n"}
end

# Runs the block with the signature rule as the only registered one. Other examples empty
# the shared list of rules, so an example that expects a rule to run has to add it.
private def with_only_the_signature_rule(& : -> Nil) : Nil
  list_of_earlier_rules = AmberLSP::Rules::RuleRegistry.rules.dup
  begin
    AmberLSP::Rules::RuleRegistry.clear
    AmberLSP::Rules::RuleRegistry.register(AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new)
    yield
  ensure
    AmberLSP::Rules::RuleRegistry.clear
    list_of_earlier_rules.each { |rule| AmberLSP::Rules::RuleRegistry.register(rule) }
  end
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

    context "at the boundary" do
      it "runs the server with no arguments or each server argument once, in either order" do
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

      it "emits no signature diagnostics on typed generic getter and setter via --check" do
        with_tempdir do |project|
          Dir.mkdir_p(File.join(project, "src", "amber", "configuration"))
          File.write(
            File.join(project, "shard.yml"),
            "name: amber_fixture\nversion: 0.1.0\ndependencies:\n  amber:\n    github: amberframework/amber\n",
          )
          file_path = File.join(project, "src", "amber", "configuration", "csrf_config.cr")
          File.write(file_path, <<-CRYSTAL)
            module Amber::Configuration
              # Configures CSRF origin verification.
              class CsrfConfig
                @trusted_origins = [] of String

                # Returns the list of trusted origins.
                def trusted_origins : Array(String)
                  @trusted_origins
                end

                # Sets the list of trusted origins.
                def trusted_origins=(list_of_origins : Array(String)) : Array(String)
                  @trusted_origins = list_of_origins
                end
              end
            end
            CRYSTAL

          with_only_the_signature_rule do
            run_command_line(["--check", file_path]).should eq({0_u8, "amber-lsp: covered no diagnostics\n", ""})
          end
        end
      end

      it "reports missing return type and untyped setter parameter via --check" do
        with_tempdir do |project|
          Dir.mkdir_p(File.join(project, "src", "amber", "configuration"))
          File.write(
            File.join(project, "shard.yml"),
            "name: amber_fixture\nversion: 0.1.0\ndependencies:\n  amber:\n    github: amberframework/amber\n",
          )
          file_path = File.join(project, "src", "amber", "configuration", "csrf_config.cr")
          File.write(file_path, <<-CRYSTAL)
            module Amber::Configuration
              # Configures CSRF origin verification.
              class CsrfConfig
                @trusted_origins = [] of String

                # Returns the list of trusted origins.
                def trusted_origins
                  @trusted_origins
                end

                # Sets the list of trusted origins.
                def trusted_origins=(list_of_origins) : Array(String)
                  @trusted_origins = list_of_origins
                end

                # Replaces the list of trusted origins.
                def fallback_origins=(list_of_origins : Array(String))
                  @trusted_origins = list_of_origins
                end
              end
            end
            CRYSTAL

          with_only_the_signature_rule do
            status, output, error_output = run_command_line(["--check", file_path])
            status.should eq(0_u8)
            error_output.should be_empty
            output.should contain("warning: fsdd/method-type-signature: Method 'trusted_origins' has incomplete type signature: missing return type")
            output.should contain("warning: fsdd/method-type-signature: Method 'trusted_origins=' has incomplete type signature: untyped parameter(s)")
            output.should contain("warning: fsdd/method-type-signature: Method 'fallback_origins=' has incomplete type signature: missing return type")
          end
        end
      end

      it "runs hint and context with no argument of their own" do
        run_command_line(["hint"]).should eq({0_u8, "", ""})
        run_command_line(["context"]).should eq({0_u8, "No library rule packs apply to this project.\n", ""})
      end
    end

    context "just past the boundary" do
      {
        # A server argument given twice, side by side or apart
        %w[--stdio --stdio]                                 => "repeated argument '--stdio'",
        %w[--clientProcessId=1 --clientProcessId=1]         => "repeated argument '--clientProcessId=1'",
        %w[--clientProcessId=1 --clientProcessId=2]         => "repeated argument '--clientProcessId=2'",
        %w[--stdio --clientProcessId=1 --stdio]             => "repeated argument '--stdio'",
        %w[--clientProcessId=1 --stdio --clientProcessId=2] => "repeated argument '--clientProcessId=2'",
        %w[--stdio --stdio extra]                           => "repeated argument '--stdio'",
        # A server argument with another one after or before it
        ["--stdio", "extra"]                => "unexpected argument 'extra' after '--stdio'",
        ["extra", "--stdio"]                => "unknown command 'extra'",
        ["--stdio", ""]                     => "unexpected argument '' after '--stdio'",
        ["", "--stdio"]                     => "unknown command ''",
        ["--stdio", "--version"]            => "unexpected argument '--version' after '--stdio'",
        ["--version", "--stdio"]            => "unexpected argument '--stdio' after '--version'",
        ["--stdio", "check"]                => "unexpected argument 'check' after '--stdio'",
        ["--clientProcessId=1", "extra"]    => "unexpected argument 'extra' after '--clientProcessId=1'",
        ["extra", "--clientProcessId=1"]    => "unknown command 'extra'",
        ["--stdio", "--clientProcessId="]   => "unexpected argument '--clientProcessId=' after '--stdio'",
        ["--stdio", "--clientProcessId=1x"] => "unexpected argument '--clientProcessId=1x' after '--stdio'",
        # A client process id that is no number
        ["--clientProcessId"]      => "unknown option '--clientProcessId'",
        ["--clientProcessId="]     => "unknown option '--clientProcessId='",
        ["--clientProcessId=-1"]   => "unknown option '--clientProcessId=-1'",
        ["--clientProcessId=1x"]   => "unknown option '--clientProcessId=1x'",
        ["--clientProcessId", "1"] => "unknown option '--clientProcessId'",
        # Help and version with anything after them
        ["--help", "--bad"]        => "unexpected argument '--bad' after '--help'",
        ["-h", "--bad"]            => "unexpected argument '--bad' after '-h'",
        ["help", "--bad"]          => "unexpected argument '--bad' after 'help'",
        ["--version", "--bad"]     => "unexpected argument '--bad' after '--version'",
        ["--help", "--help"]       => "unexpected argument '--help' after '--help'",
        ["-h", "-h"]               => "unexpected argument '-h' after '-h'",
        ["help", "help"]           => "unexpected argument 'help' after 'help'",
        ["--version", "--version"] => "unexpected argument '--version' after '--version'",
        ["--version", ""]          => "unexpected argument '' after '--version'",
        ["--version", "--help"]    => "unexpected argument '--help' after '--version'",
        ["--help", "--version"]    => "unexpected argument '--version' after '--help'",
        # Words and options that are no command
        [""]                   => "unknown command ''",
        ["bogus"]              => "unknown command 'bogus'",
        ["bogus", "bogus"]     => "unknown command 'bogus'",
        ["bogus", "--version"] => "unknown command 'bogus'",
        ["-"]                  => "unknown option '-'",
        ["--"]                 => "unknown option '--'",
        ["-x"]                 => "unknown option '-x'",
        ["--stdio=1"]          => "unknown option '--stdio=1'",
        ["lint"]               => "unknown command 'lint' (use 'amber-lsp check' to lint)",
        ["lint", "check"]      => "unknown command 'lint' (use 'amber-lsp check' to lint)",
        # --check with more or other than one file
        ["--check", "a.cr", "extra"]           => "unexpected argument 'extra' after 'a.cr'",
        ["--check", "a.cr", "a.cr"]            => "unexpected argument 'a.cr' after 'a.cr'",
        ["--check", "a.cr", ""]                => "unexpected argument '' after 'a.cr'",
        ["--check", "a.cr", "--version"]       => "unexpected argument '--version' after 'a.cr'",
        ["--check", "a.cr", "--check", "b.cr"] => "unexpected argument '--check' after 'a.cr'",
        ["--check", "--check"]                 => "unexpected argument '--check' after '--check'",
        ["--check", "--help"]                  => "unexpected argument '--help' after '--check'",
        ["a.cr", "--check"]                    => "unknown command 'a.cr'",
      }.each do |list_of_arguments, message|
        it "refuses #{list_of_arguments}" do
          run_command_line(list_of_arguments).should eq(usage_error(message))
        end
      end

      it "requires a file after --check" do
        [["--check"], ["--check", ""]].each do |list_of_arguments|
          run_command_line(list_of_arguments).should eq({2_u8, "", "Usage: amber-lsp --check FILE.cr\n"})
        end
      end

      it "reports a file that cannot be checked on stderr" do
        status, output, error_output = run_command_line(%w[--check does/not/exist.cr])
        status.should eq(2)
        output.should be_empty
        error_output.should start_with("amber-lsp: failed ")
      end

      # --version is a mode only as the first argument. After a command it is that
      # command's own argument, and each command refuses it in its own words.
      it "refuses a later --version in lookup" do
        run_command_line(%w[lookup --version]).should eq({2_u8, "", "amber-lsp lookup failed: Unknown lookup option --version\n"})
      end

      it "refuses a later --version in hint" do
        run_command_line(%w[hint --version]).should eq({2_u8, "", %(amber-lsp hint failed: unexpected argument "--version"\n)})
      end

      it "refuses a later --version in check" do
        run_command_line(%w[check --version]).should eq({2_u8, "", "Unknown option `--version`\n"})
      end

      it "refuses a later --version in context" do
        run_command_line(%w[context --version]).should eq({1_u8, "", %(amber-lsp context failed: ArgumentError: unexpected argument "--version"\n)})
      end

      it "refuses a later --version in --check" do
        run_command_line(%w[--check --version]).should eq(usage_error("unexpected argument '--version' after '--check'"))
      end

      it "leaves a missing, empty or repeated word to the command" do
        {
          ["lookup"]             => {2_u8, "", "amber-lsp lookup failed: lookup requires a query or --at FILE:LINE:COL\n"},
          ["lookup", ""]         => {2_u8, "", "amber-lsp lookup failed: lookup requires a query or --at FILE:LINE:COL\n"},
          ["lookup", "A", "A"]   => {2_u8, "", "amber-lsp lookup failed: Only one lookup query is supported\n"},
          ["hint", ""]           => {2_u8, "", %(amber-lsp hint failed: unexpected argument ""\n)},
          ["hint", "hint"]       => {2_u8, "", %(amber-lsp hint failed: unexpected argument "hint"\n)},
          ["check"]              => {2_u8, "", "Provide --since REF or --all\n"},
          ["check", ""]          => {2_u8, "", "PATH must not be empty\n"},
          ["check", "--all", ""] => {2_u8, "", "PATH must not be empty\n"},
          ["check", "check"]     => {2_u8, "", "Path does not exist: check\n"},
          ["context", ""]        => {1_u8, "", %(amber-lsp context failed: ArgumentError: unexpected argument ""\n)},
          ["context", "context"] => {1_u8, "", %(amber-lsp context failed: ArgumentError: unexpected argument "context"\n)},
        }.each do |list_of_arguments, result|
          run_command_line(list_of_arguments).should eq(result)
        end
      end
    end
  end
end
