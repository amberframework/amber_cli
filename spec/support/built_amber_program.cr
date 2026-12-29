require "file_utils"

# The `amber` program of this checkout, built once for all the examples that run it.
class BuiltAmberProgram
  FOLDER = File.join(Dir.tempdir, "built_amber_program_#{Process.pid}")

  # Where the program is, after a build with crystal-alpha.
  class_getter path : String do
    executable = File.join(FOLDER, "amber")
    Dir.mkdir_p(FOLDER)
    output = IO::Memory.new
    status = Process.run("crystal-alpha", ["build", "--no-debug", "-Dwithout_openssl", "src/amber_cli.cr", "-o", executable],
      chdir: File.expand_path("../..", __DIR__), output: output, error: output)
    raise "the CLI did not build:\n#{output}" unless status.success?
    executable
  end

  # Runs `amber` with *list_of_arguments* and returns its exit code and
  # everything that it and the programs it starts printed.
  def self.run(list_of_arguments : Array(String), environment : Hash(String, String) = {} of String => String) : {Int32, String}
    output = IO::Memory.new
    status = Process.run(path, list_of_arguments, output: output, error: output, env: environment)
    {status.exit_code, output.to_s}
  end
end

Spec.after_suite { FileUtils.rm_rf(BuiltAmberProgram::FOLDER) }
