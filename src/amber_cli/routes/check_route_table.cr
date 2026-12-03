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

    def initialize(@app_root : String, @entry_point : String, @compiler_command : String, @json_output : Bool)
    end

    # Builds and runs the audit program, and returns its exit status: 0 for a
    # clean table, 1 when it holds an error, 2 when it could not run.
    def perform : Int32
      program_directory = File.join(@app_root, PROGRAM_DIRECTORY)
      Dir.mkdir_p(program_directory)
      program_path = File.join(program_directory, "route_audit.cr")
      binary_path = File.join(program_directory, "route_audit")
      File.write(program_path, program_source)

      build_program(program_path, binary_path)
      list_of_arguments = @json_output ? ["--json"] : [] of String
      status = Process.run(binary_path, list_of_arguments, output: :inherit, error: :inherit, chdir: @app_root)
      status.exit_code
    end

    # The audit program: the entry point's requires, rewritten to reach the
    # same files from `PROGRAM_DIRECTORY`, then the audit.
    def program_source : String
      String.build do |io|
        io << "# Written by `amber routes --check`; rebuilt on every run.\n"
        io << "ENV[\"AMBER_ENV\"] ||= \"development\"\n\n"
        list_of_entry_point_requires.each { |line| io << line << '\n' }
        io << <<-CRYSTAL

        report = Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform
        if ARGV.includes?("--json")
          STDOUT.puts report.to_json
        else
          report.print_text(STDOUT, relative_to: Dir.current)
        end
        exit report.exit_status

        CRYSTAL
      end
    end

    # The entry point's top-level `require` lines, with relative paths
    # rewritten from the entry point's folder to `PROGRAM_DIRECTORY`.
    def list_of_entry_point_requires : Array(String)
      entry_point_path = File.join(@app_root, @entry_point)
      entry_point_directory = File.dirname(entry_point_path)
      program_directory = File.join(@app_root, PROGRAM_DIRECTORY)

      File.read_lines(entry_point_path).compact_map do |line|
        if required = line.match(/\Arequire\s+"([^"]+)"/)
          required_path = required[1]
          if required_path.starts_with?('.')
            absolute = File.expand_path(required_path, entry_point_directory)
            relative = Path[absolute].relative_to(program_directory).to_s
            "require \"#{relative.starts_with?('.') ? relative : "./#{relative}"}\""
          else
            "require \"#{required_path}\""
          end
        end
      end
    end

    private def build_program(program_path : String, binary_path : String) : Nil
      compiler_output = IO::Memory.new
      status = Process.run(@compiler_command, ["build", program_path, "-o", binary_path, "--no-debug"],
        output: compiler_output, error: compiler_output, chdir: @app_root)
      return if status.success?

      output = compiler_output.to_s
      if output.includes?("RouteAudit")
        raise RouteAuditBuildError.new("This app's Amber has no route audit. `amber routes --check` needs Amber 2.0.0-beta.18 or later; update the amber pin in shard.yml.")
      end
      raise RouteAuditBuildError.new("The route audit program did not build (#{@compiler_command} exit #{status.exit_code}):\n#{output}")
    end
  end
end
