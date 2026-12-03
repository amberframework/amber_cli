require "file_utils"

module AmberCLI::Routes
  # Raised when the app cannot be built into the route audit program.
  class RouteAuditBuildError < Exception
  end

  # Runs Amber's route audit (`Amber::Router::RouteAudit`) over an app's real
  # route table. It writes a small program that loads the app the way its
  # entry point does (the entry point's `require` lines, nothing after them),
  # builds it with the app's compiler, and runs it. The program prints the
  # report and exits 1 when the table holds a duplicate, shadowed or dropped
  # route, so `amber routes --check` can gate CI.
  #
  # ```
  # status = AmberCLI::Routes::CheckRouteTable.new(Dir.current, "src/pet_tracker.cr", "crystal-alpha", json_output: false).perform
  # exit status
  # ```
  class CheckRouteTable
    # Where the program and its binary go, under the app root. Generated
    # apps ignore `/tmp/`.
    PROGRAM_DIRECTORY = "tmp/amber_route_audit"

    # Exit status when the program could not be built or run.
    COULD_NOT_RUN_STATUS = 2

    # Exit status when the route table holds an error.
    ROUTE_ERRORS_STATUS = 1

    # What the audit program exits with when the table holds an error. It is
    # not 1, because a program that crashes while loading the app exits 1.
    PROGRAM_ROUTE_ERRORS_STATUS = 3

    # This run's own folder under `PROGRAM_DIRECTORY`, so two runs at once
    # never share a program or binary. Removed when the run ends.
    getter program_directory : String

    # *report_output* receives the report alone: standard output for the
    # command, a buffer in specs.
    def initialize(@app_root : String, @entry_point : String, @compiler_command : String, @json_output : Bool, @report_output : IO = STDOUT)
      @program_directory = File.join(@app_root, PROGRAM_DIRECTORY, "run-#{Random::Secure.hex(6)}")
    end

    # Builds and runs the audit program, prints its report on standard
    # output, and returns the command's exit status: 0 for a clean table, 1
    # when it holds an error. Raises `RouteAuditBuildError`, and nothing
    # else, when the program could not be written, built or run.
    #
    # The program writes the report to a file, and anything the app prints
    # while loading goes to standard error, so `--json` output stays pure
    # JSON.
    def perform : Int32
      program_path = File.join(@program_directory, "route_audit.cr")
      binary_path = File.join(@program_directory, "route_audit")
      report_path = File.join(@program_directory, "report")

      write_program(program_path)
      build_program(program_path, binary_path)
      status = status_for(run_program(binary_path, report_path))
      @report_output.print(read_report(report_path))
      @report_output.flush
      status
    ensure
      remove_program_directory
    end

    # Maps the audit program's exit to the command's: 0 stays 0,
    # `PROGRAM_ROUTE_ERRORS_STATUS` becomes 1, and anything else (the app
    # raised while loading, or the program was killed) raises, so it ends
    # as `COULD_NOT_RUN_STATUS`.
    def status_for(program_exit_code : Int32?) : Int32
      case program_exit_code
      when 0                           then 0
      when PROGRAM_ROUTE_ERRORS_STATUS then ROUTE_ERRORS_STATUS
      when nil
        raise RouteAuditBuildError.new("The route audit program was stopped by a signal before it finished.")
      else
        raise RouteAuditBuildError.new("The route audit program failed while loading the app (exit #{program_exit_code}); its error is printed above.")
      end
    end

    # The audit program: the entry point's requires, rewritten to reach the
    # same files from `#program_directory`, then the audit.
    def program_source : String
      String.build do |io|
        io << "# Written by `amber routes --check`; rebuilt on every run.\n"
        io << "ENV[\"AMBER_ENV\"] ||= \"development\"\n\n"
        list_of_entry_point_requires.each { |line| io << line << '\n' }
        io << <<-CRYSTAL

        report = Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform
        File.open(ARGV[0], "w") do |report_file|
          if ARGV.includes?("--json")
            report_file.puts report.to_json
          else
            report.print_text(report_file, relative_to: Dir.current)
          end
        end
        exit(report.has_errors? ? #{PROGRAM_ROUTE_ERRORS_STATUS} : 0)

        CRYSTAL
      end
    end

    # The entry point's top-level `require` lines, with relative paths
    # rewritten from the entry point's folder to `#program_directory`.
    def list_of_entry_point_requires : Array(String)
      entry_point_path = File.join(@app_root, @entry_point)
      entry_point_directory = File.dirname(entry_point_path)

      unless File.file?(entry_point_path)
        raise RouteAuditBuildError.new("There is no entry point at #{@entry_point}. Run `amber routes --check` in the app's root folder, the one that holds shard.yml.")
      end

      File.read_lines(entry_point_path).compact_map do |line|
        if required = line.match(/\Arequire\s+"([^"]+)"/)
          required_path = required[1]
          if required_path.starts_with?('.')
            absolute = File.expand_path(required_path, entry_point_directory)
            relative = Path[absolute].relative_to(@program_directory).to_s
            "require \"#{relative.starts_with?('.') ? relative : "./#{relative}"}\""
          else
            "require \"#{required_path}\""
          end
        end
      end
    end

    private def write_program(program_path : String) : Nil
      source = program_source
      Dir.mkdir_p(@program_directory)
      File.write(program_path, source)
    rescue ex : File::Error | IO::Error
      raise RouteAuditBuildError.new("Could not write the route audit program to #{PROGRAM_DIRECTORY}: #{ex.message}")
    end

    private def remove_program_directory : Nil
      FileUtils.rm_rf(@program_directory)
    rescue File::Error
      # Left behind under tmp/, which generated apps ignore.
    end

    # Returns the program's exit code, or `nil` when a signal stopped it.
    # What the app prints while loading goes to standard error.
    private def run_program(binary_path : String, report_path : String) : Int32?
      list_of_arguments = [report_path]
      list_of_arguments << "--json" if @json_output
      Process.run(binary_path, list_of_arguments, output: STDERR, error: :inherit, chdir: @app_root).exit_code?
    rescue ex : File::Error | IO::Error
      raise RouteAuditBuildError.new("Could not start the route audit program: #{ex.message}")
    end

    # The report the program wrote. Missing when the app ended the program
    # itself (an `exit` while loading) before the audit ran.
    private def read_report(report_path : String) : String
      File.read(report_path)
    rescue ex : File::Error | IO::Error
      raise RouteAuditBuildError.new("The app ended the route audit program before the audit ran (an `exit` while loading?): #{ex.message}")
    end

    private def build_program(program_path : String, binary_path : String) : Nil
      compiler_output = IO::Memory.new
      begin
        status = Process.run(@compiler_command, ["build", program_path, "-o", binary_path, "--no-debug"],
          output: compiler_output, error: compiler_output, chdir: @app_root)
      rescue ex : File::NotFoundError | IO::Error
        raise RouteAuditBuildError.new("Could not start the compiler `#{@compiler_command}`: #{ex.message}. Install crystal-alpha, or set CRYSTAL to the compiler to use.")
      end
      exit_code = status.exit_code?
      unless exit_code
        raise RouteAuditBuildError.new("The compiler `#{@compiler_command}` was stopped by a signal before the route audit program was built.")
      end
      return if exit_code == 0

      output = compiler_output.to_s
      if output.includes?("undefined constant Amber::Router::RouteAudit")
        raise RouteAuditBuildError.new("This app's Amber has no route audit. `amber routes --check` needs Amber 2.0.0-beta.18 or later; update the amber pin in shard.yml.")
      end
      raise RouteAuditBuildError.new("The route audit program did not build (#{@compiler_command} exit #{exit_code}):\n#{output}")
    end
  end
end
