require "spec"
require "file_utils"

# The `amber` program, built once for all specs that run it.
class BuiltAmberProgram
  FOLDER = File.join(Dir.tempdir, "amber_program_spec_#{Process.pid}")

  class_getter path : String do
    executable = File.join(FOLDER, "amber")
    Dir.mkdir_p(FOLDER)
    output = IO::Memory.new
    compiler = ENV["CRYSTAL"]? || Process.find_executable("crystal-alpha") || "crystal"
    status = Process.run(compiler, ["build", "--no-debug", "-Dwithout_openssl", "src/amber_cli.cr", "-o", executable],
      chdir: File.expand_path("../..", __DIR__), output: output, error: output)
    raise "the CLI did not build:\n#{output}" unless status.success?
    executable
  end
end

Spec.after_suite { FileUtils.rm_rf(BuiltAmberProgram::FOLDER) }
