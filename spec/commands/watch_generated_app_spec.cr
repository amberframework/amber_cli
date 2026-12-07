require "../amber_cli_spec"
require "../../src/amber_cli/commands/new_command"
require "../../src/amber_cli/commands/watch"

private def watch_info_command : AmberCLI::Commands::WatchCommand
  command = AmberCLI::Commands::WatchCommand.new("watch")
  command.parse_and_execute(["--info"])
  command
end

describe "amber watch app name" do
  it "builds src/my_app.cr in a generated app, named by .amber.yml or by shard.yml" do
    SpecHelper.within_temp_directory do |temp_dir|
      destination = File.join(temp_dir, "my_app")
      AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

      Dir.cd(destination) do
        2.times do
          command = watch_info_command
          command.name.should eq("my_app")
          command.build_command.should end_with(" build src/my_app.cr -o bin/my_app")
          command.run_command.should eq("./bin/my_app")
          File.delete?(".amber.yml")
        end
      end
    end
  end

  {
    "quoted"             => %(app: "my_app"\n),
    "single-quoted"      => "app: 'my_app'\n",
    "unquoted"           => "app: my_app\n",
    "followed by a note" => "app: my_app # the shop\n",
  }.each do |form, content|
    it "reads a name that is #{form}" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", content)
        watch_info_command.name.should eq("my_app")
      end
    end
  end

  it "reads an unquoted number as it is written" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "app: 2048\n")
      watch_info_command.name.should eq("2048")
    end
  end

  ["", "type: web\n", "app:\n", %(app: ""\n), "app: [unclosed\n"].each do |content|
    it "uses shard.yml when .amber.yml is #{content.inspect}" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", content)
        File.write("shard.yml", "name: my_app\n")
        watch_info_command.name.should eq("my_app")
      end
    end
  end

  it "uses the folder's name when neither file gives one" do
    SpecHelper.within_temp_directory do
      File.write("shard.yml", "version: 0.1.0\n")
      watch_info_command.name.should eq(File.basename(Dir.current))
    end
  end
end
