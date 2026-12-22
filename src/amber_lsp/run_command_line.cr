require "./check_file_for_diagnostics"
require "./lookup/lookup_command"
require "./lookup/hint_command"

module AmberLSP
  # Routes the first argument to a command or the stdio language server.
  class RunCommandLine
    private alias ServerRunner = Proc(IO, IO, Nil)

    # Binds the command streams and the runner for editor sessions.
    def initialize(
      @list_of_arguments : Array(String),
      @input : IO,
      @output : IO,
      @error_output : IO,
      @server_runner : ServerRunner = ServerRunner.new { |source, destination| Server.new(source, destination).run },
    )
    end

    # Runs the selected mode and returns its process exit status.
    def perform : UInt8
      command = @list_of_arguments.first?
      case command
      when nil, "--stdio", "--help", "-h", "help", "--version"
        if extra = @list_of_arguments[1]?
          return usage_error("unexpected argument '#{extra}' after '#{command}'")
        end

        case command
        when nil, "--stdio"
          @server_runner.call(@input, @output)
        when "--version"
          @output << AmberLSP.version_line << '\n'
        else
          @output << USAGE << '\n'
        end
        0_u8
      when "lookup"
        Lookup::RunLookupCommand.new(@list_of_arguments[1..], stdout: @output, stderr: @error_output).perform.to_u8
      when "hint"
        Lookup::RunHintCommand.new(@list_of_arguments[1..], @input, @output, @error_output).perform.to_u8
      when "check"
        LibraryLint::RunLibraryLintCheck.new(@list_of_arguments[1..], @output, @error_output).perform.to_u8
      when "context"
        LibraryRulePacks::PrintDetectedRulePackContexts.new(@list_of_arguments[1..], @output).perform.to_u8
      when "--check"
        unless file_path = @list_of_arguments[1]?
          @error_output << "Usage: amber-lsp --check FILE.cr\n"
          return 2_u8
        end
        CheckFileForDiagnostics.new(file_path, @output, @error_output).perform.to_u8
      when "lint"
        usage_error("unknown command 'lint' (use 'amber-lsp check' to lint)")
      else
        kind = command.starts_with?('-') ? "option" : "command"
        usage_error("unknown #{kind} '#{command}'")
      end
    end

    private def usage_error(message : String) : UInt8
      @error_output << "amber-lsp: " << message << '\n' << USAGE << '\n'
      2_u8
    end
  end
end
