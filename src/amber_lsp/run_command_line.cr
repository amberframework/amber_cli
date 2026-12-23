require "./check_file_for_diagnostics"
require "./lookup/lookup_command"
require "./lookup/hint_command"

module AmberLSP
  # Routes the first argument to a command or the stdio language server.
  class RunCommandLine
    private alias ServerRunner = Proc(IO, IO, Nil)

    # LSP 3.17 asks an editor to add its process id to the server's arguments.
    # The initialize request carries the same id, so this one is only accepted.
    CLIENT_PROCESS_ID = /\A--clientProcessId=[0-9]+\z/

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
      return run_server if command.nil? || server_argument?(command)

      case command
      when "--help", "-h", "help", "--version"
        if extra = @list_of_arguments[1]?
          return usage_error("unexpected argument '#{extra}' after '#{command}'")
        end

        @output << (command == "--version" ? AmberLSP.version_line : USAGE) << '\n'
        0_u8
      when "lookup"
        Lookup::RunLookupCommand.new(@list_of_arguments[1..], stdout: @output, stderr: @error_output).perform.to_u8
      when "hint"
        Lookup::RunHintCommand.new(@list_of_arguments[1..], @input, @output, @error_output).perform.to_u8
      when "check"
        LibraryLint::RunLibraryLintCheck.new(@list_of_arguments[1..], @output, @error_output).perform.to_u8
      when "context"
        LibraryRulePacks::PrintDetectedRulePackContexts.new(@list_of_arguments[1..], @output, @error_output).perform.to_u8
      when "--check"
        check_file
      when "lint"
        usage_error("unknown command 'lint' (use 'amber-lsp check' to lint)")
      else
        kind = command.starts_with?('-') ? "option" : "command"
        usage_error("unknown #{kind} '#{command}'")
      end
    end

    # Checks exactly one file. A file whose name starts with a dash is given as ./-name.
    private def check_file : UInt8
      file_path = @list_of_arguments[1]? || ""
      if file_path.empty?
        @error_output << "Usage: amber-lsp --check FILE.cr\n"
        return 2_u8
      end
      return usage_error("unexpected argument '#{file_path}' after '--check'") if file_path.starts_with?('-')
      if extra = @list_of_arguments[2]?
        return usage_error("unexpected argument '#{extra}' after '#{file_path}'")
      end

      CheckFileForDiagnostics.new(file_path, @output, @error_output).perform.to_u8
    end

    private def server_argument?(argument : String) : Bool
      argument == "--stdio" || argument.matches?(CLIENT_PROCESS_ID)
    end

    # Starts the server only when each argument is one of its own, given once.
    private def run_server : UInt8
      has_stdio = false
      has_client_process_id = false
      @list_of_arguments.each_with_index do |argument, index|
        if argument == "--stdio"
          is_repeated = has_stdio
          has_stdio = true
        elsif server_argument?(argument)
          is_repeated = has_client_process_id
          has_client_process_id = true
        else
          return usage_error("unexpected argument '#{argument}' after '#{@list_of_arguments[index - 1]}'")
        end
        return usage_error("repeated argument '#{argument}'") if is_repeated
      end

      @server_runner.call(@input, @output)
      0_u8
    end

    private def usage_error(message : String) : UInt8
      @error_output << "amber-lsp: " << message << '\n' << USAGE << '\n'
      2_u8
    end
  end
end
