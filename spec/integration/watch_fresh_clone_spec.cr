require "../amber_cli_spec"
require "../../src/amber_cli/commands/new_command"

describe "amber watch in a fresh clone" do
  # `amber watch` ends the process when its first build fails, so the build
  # command here records that bin/ exists and then fails, and the CLI runs as a
  # program of its own.
  it "creates bin/ before the first build" do
    repository = File.expand_path("../..", __DIR__)
    SpecHelper.within_temp_directory do |temp_dir|
      amber = File.join(temp_dir, "amber")
      build_output = IO::Memory.new
      compiler = ENV["CRYSTAL"]? || Process.find_executable("crystal-alpha") || "crystal"
      build_status = Process.run(compiler, ["build", "--no-debug", "-Dwithout_openssl", "src/amber_cli.cr", "-o", amber],
        chdir: repository, output: build_output, error: build_output)
      fail "the CLI did not build:\n#{build_output}" unless build_status.success?

      destination = File.join(temp_dir, "my_app")
      AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])
      FileUtils.rm_rf(File.join(destination, "bin"))

      output = IO::Memory.new
      status = Process.run(amber, ["watch", "--build", "test -d bin && touch bin_was_there; false", "--run", "true"],
        chdir: destination, output: output, error: output)

      status.exit_code.should eq(1)
      fail "bin/ was missing when the build ran:\n#{output}" unless File.exists?(File.join(destination, "bin_was_there"))
    end
  end
end
