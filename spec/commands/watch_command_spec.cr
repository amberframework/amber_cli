require "../amber_cli_spec"
require "../../src/amber_cli/commands/watch"

describe AmberCLI::Commands::WatchCommand do
  describe "#setup_command_options" do
    it "names crystal-alpha in the --build help example using the getting-started wording" do
      command = AmberCLI::Commands::WatchCommand.new("watch")
      help_text = command.option_parser.to_s

      help_text.should contain("amber watch --build 'crystal-alpha build src/my_app.cr' --run './my_app'  # or crystal build with Crystal 1.22.3 or later")
      help_text.should_not contain("'crystal build src/my_app.cr'")
    end

    context "at the boundary: explicit --build and --run overrides" do
      it "stores the exact crystal-alpha build and run commands passed on the command line" do
        command = AmberCLI::Commands::WatchCommand.new("watch")
        command.option_parser.parse(["--build", "crystal-alpha build src/my_app.cr", "--run", "./my_app"])

        command.build_command.should eq("crystal-alpha build src/my_app.cr")
        command.run_command.should eq("./my_app")
      end
    end

    context "just past the boundary: missing argument for --build" do
      it "raises OptionParser::MissingOption and names the flag" do
        command = AmberCLI::Commands::WatchCommand.new("watch")

        error = expect_raises(OptionParser::MissingOption) do
          command.option_parser.parse(["--build"])
        end
        error.message.should eq("Missing option: --build")
      end
    end
  end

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
