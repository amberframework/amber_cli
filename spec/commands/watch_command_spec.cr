require "../amber_cli_spec"
require "../../src/amber_cli/commands/watch"

describe AmberCLI::Commands::WatchCommand do
  it "watches templates and authored assets as part of the default rebuild loop" do
    SpecHelper.within_temp_directory do
      command = AmberCLI::Commands::WatchCommand.new("watch")
      command.parse_and_execute(["--info"])

      command.watch_files.should contain("src/**/*.cr")
      command.watch_files.should contain("src/**/*.ecr")
      command.watch_files.should contain("app/assets/**/*")
    end
  end

  it "keeps plain app names unquoted in default build and run commands" do
    SpecHelper.within_temp_directory do
      command = AmberCLI::Commands::WatchCommand.new("watch")
      command.parse_and_execute(["--name", "my_app", "--info"])

      command.run_command.should eq("./bin/my_app")
      Process.parse_arguments(command.run_command).should eq(["./bin/my_app"])
    end
  end

  context "at the boundary: app name containing spaces" do
    it "quotes the default run and build paths so Process.parse_arguments keeps them intact" do
      SpecHelper.within_temp_directory do
        command = AmberCLI::Commands::WatchCommand.new("watch")
        command.parse_and_execute(["--name", "my app", "--info"])

        Process.parse_arguments(command.run_command).should eq(["./bin/my app"])
        command.build_command.should contain(Process.quote("src/my app.cr"))
        command.build_command.should contain(Process.quote("bin/my app"))
      end
    end
  end
end
