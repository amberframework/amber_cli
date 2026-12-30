require "file_utils"
require "../spec_helper"

{% skip_file unless flag?(:unix) %}

private class BuiltCli
  FOLDER = File.join(Dir.tempdir, "amber_help_spec_#{Process.pid}")

  # The CLI, built once for this file.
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

Spec.after_suite { FileUtils.rm_rf(BuiltCli::FOLDER) }

# Runs `amber` with *args* and returns the exit code and everything it printed.
private def run_amber(args : Array(String) = [] of String) : {Int32, String}
  output = IO::Memory.new
  status = Process.run(BuiltCli.path, args, output: output, error: output)
  {status.exit_code, output.to_s}
end

describe "AmberCLI" do
  describe ".run" do
    it "prints the same list of commands for each request for help" do
      exit_code, help = run_amber(["--help"])
      exit_code.should eq(0)
      help.should contain("Available commands:")
      help.should contain("--help, -h      Show this help")
      run_amber(["-h"]).should eq({0, help})
      run_amber(["help"]).should eq({0, help})
    end

    it "still prints the version, and the help of one command" do
      exit_code, version = run_amber(["--version"])
      {exit_code, version.starts_with?("Amber CLI v")}.should eq({0, true})
      exit_code, routes_help = run_amber(["routes", "--help"])
      exit_code.should eq(0)
      routes_help.should contain("Usage: amber routes [options]")
      routes_help.should_not contain("Available commands:")
    end

    context "at the boundary" do
      it "prints the list of commands when no word follows" do
        run_amber.should eq(run_amber(["--help"]))
      end
    end

    context "just past the boundary" do
      it "names a wrong option of a command once" do
        exit_code, refusal = run_amber(["new", "my_app", "--skip-gits", "--no-color"])
        exit_code.should eq(1)
        refusal.lines.first.gsub(/\e\[\d+m/, "").should eq("Error: Invalid option: --skip-gits")
      end

      it "refuses a word that is no command" do
        exit_code, refusal = run_amber(["--helps"])
        {exit_code, refusal.lines.first}.should eq({1, "Unknown command: --helps"})
        refusal.should_not contain("Usage: amber <command>")
      end
    end
  end
end
