require "http/client"
require "../amber_cli_spec"
require "../../src/amber_cli/commands/setup_agent_command"
require "../../src/amber_cli/commands/setup_permissions_command"

private alias Choices = AmberCLI::Agent::AgentPermissionChoices
private alias Page = AmberCLI::Agent::AgentPermissionsPage
private alias PageAnswer = AmberCLI::Agent::AgentPermissionsAnswer
private alias PermissionsError = AmberCLI::Agent::AgentPermissionsError
private alias Apply = AmberCLI::Agent::ApplyAgentPermissions
private alias Files = AmberCLI::Agent::AgentSettingsFiles
private alias Guidance = AmberCLI::Agent::AgentSetupGuidance
private alias Save = AmberCLI::Agent::SaveAgentPermissions

private HOST       = "127.0.0.1:4000"
private NAMES_HELP = "is not one of: lookup, watch, format, tests, generate, migrate, install. You can also write all or none by itself."

private class StoppedWithFailure < Exception
end

# Records what the person reads and acts as the browser.
private class RecordPermissionsMessages < AmberCLI::Commands::SetupPermissionsCommand
  getter list_of_messages : Array(String) = [] of String
  getter list_of_opened_addresses : Array(String) = [] of String
  property act_as_browser : Proc(String, Nil) = ->(_address : String) { }

  protected def info(message : String)
    list_of_messages << message
  end

  protected def success(message : String)
    list_of_messages << message
  end

  protected def error(message : String)
    list_of_messages << "Error: #{message}"
  end

  protected def stop_with_failure : Nil
    raise StoppedWithFailure.new("status 1")
  end

  protected def open_in_browser(address : String) : Nil
    list_of_opened_addresses << address
    act_as_browser.call(address)
  end
end

# Receives from *channel*, or raises after 5 seconds, so that broken code fails
# an example instead of stopping the whole run.
private def receive_soon(channel : Channel(T)) : T forall T
  select
  when value = channel.receive then value
  when timeout(5.seconds) then raise "nothing arrived within 5 seconds"
  end
end

# Waits in the middle of a save until the example lets it go on.
private class PageWithSlowSave < Page
  getter arrivals : Channel(Nil) = Channel(Nil).new(2)
  getter started : Channel(Nil) = Channel(Nil).new(2)
  getter may_finish : Channel(Nil) = Channel(Nil).new(2)

  def save(answer : PageAnswer) : PageAnswer
    arrivals.send(nil) if answer.choices
    super
  end

  protected def save_choices(choices : Choices) : Nil
    started.send(nil)
    receive_soon(may_finish)
    super
  end
end

# The browser is gone when the answer to a save is sent.
private class PageWithLostAnswer < Page
  protected def write(answer : PageAnswer, response : HTTP::Server::Response) : Nil
    raise IO::Error.new("Broken pipe") if answer.choices
    super
  end
end

# An editor saves another choice right after the save has put its file in place.
private class FilesChangedByAnEditor < AmberCLI::Agent::AgentSettingsFiles
  protected def rename_file(from : String, to : String) : Nil
    super
    File.write(to, %({"allow":["Bash(minecart install *)"]})) if to.ends_with?("agent_permissions.json")
  end
end

# Every save writes the choices and then finds the settings full.
private class FilesWithoutRoomForSettings < AmberCLI::Agent::AgentSettingsFiles
  protected def write_file(place : String, content : String) : Nil
    raise IO::Error.new("no space left") if place.includes?("settings.json") && !content.empty?
    super
  end
end

# The settings cannot be written while there is no room.
private class PageWithoutRoom < Page
  property? has_room : Bool = false

  protected def save_choices(choices : Choices) : Nil
    return super if has_room?
    AmberCLI::Agent::SaveAgentPermissions.new(Dir.current, choices, FilesWithoutRoomForSettings.new(Dir.current)).perform
  end
end

# Opens the page of a project whose settings cannot be written.
private class CommandWithoutRoom < RecordPermissionsMessages
  protected def new_page(project_name : String) : AmberCLI::Agent::AgentPermissionsPage
    PageWithoutRoom.new(Dir.current, project_name, AmberCLI::Agent::AgentPermissionChoices.at_first)
  end
end

private UNFINISHED_SAVE = "Your choices are saved in .amber/agent_permissions.json, but .claude/settings.json cannot be written: no space left. Repair that, then run amber setup:permissions --allow tests to finish."

private def send_save(address : String, body : String) : HTTP::Client::Response
  HTTP::Client.post(address, HTTP::Headers{"Origin" => address.rchop("/secret")}, body)
end

private def within_project(&)
  SpecHelper.within_temp_directory do |root|
    File.write("shard.yml", "name: home_garage\n")
    yield root
  end
end

private def run_command(arguments : Array(String), wait_limit : Time::Span = 10.seconds) : RecordPermissionsMessages
  command = RecordPermissionsMessages.new("setup:permissions", Dir.current, wait_limit)
  command.parse_and_execute(arguments)
  command
end

private def failed_messages(arguments : Array(String), wait_limit : Time::Span = 10.seconds) : Array(String)
  command = RecordPermissionsMessages.new("setup:permissions", Dir.current, wait_limit)
  expect_raises(StoppedWithFailure, "status 1") { command.parse_and_execute(arguments) }
  command.list_of_messages
end

private def page(root : String = Dir.current) : Page
  Page.new(root, "home_garage", Choices.at_first, "secret")
end

private def post(body : String, path : String = "/secret", host : String = HOST, origin : String? = "http://#{HOST}") : HTTP::Request
  headers = HTTP::Headers{"Host" => host, "Content-Length" => body.bytesize.to_s}
  headers["Origin"] = origin if origin
  HTTP::Request.new("POST", path, headers, body)
end

private def saved_allow_list : Array(String)
  JSON.parse(File.read(".claude/settings.json"))["permissions"]["allow"].as_a.map(&.as_s)
end

describe AmberCLI::Agent::AgentPermission do
  it "writes the command as a Claude Code entry" do
    AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.first.rule.should eq("Bash(amber-lsp lookup *)")
  end
end

describe AmberCLI::Agent::AgentPermissionChoices do
  it "orders the entries like the page" do
    permissions = AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS
    Choices.new([permissions[3], permissions[0]]).list_of_allowed_rules.should eq(["Bash(amber-lsp lookup *)", "Bash(crystal-alpha spec *)"])
  end

  it "starts with looking up, building, tidying and testing" do
    Choices.at_first.list_of_allowed_rules.should eq([
      "Bash(amber-lsp lookup *)", "Bash(crystal-alpha watch *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha spec *)",
    ])
  end

  describe ".from_names" do
    it "reads a name that comes twice once" do
      Choices.from_names(["tests", "tests"]).list_of_allowed_rules.should eq(["Bash(crystal-alpha spec *)"])
    end

    context "at the boundary with no name" do
      it "allows nothing" do
        Choices.from_names([] of String).list_of_allowed_rules.should be_empty
      end
    end

    context "just past the boundary with an eighth name" do
      it "names the seven" do
        expect_raises(PermissionsError, "'deploy' #{NAMES_HELP}") { Choices.from_names(["tests", "deploy"]) }
      end
    end
  end

  describe ".from_option" do
    it "reads names around commas and spaces" do
      Choices.from_option("lookup, tests").list_of_allowed_rules.should eq(["Bash(amber-lsp lookup *)", "Bash(crystal-alpha spec *)"])
    end

    context "at the boundary with all and none" do
      it "switches seven and zero on" do
        Choices.from_option("all").list_of_allowed_rules.size.should eq(7)
        Choices.from_option("none").list_of_allowed_rules.size.should eq(0)
      end
    end

    context "just past the boundary with an empty list, or all beside a name" do
      it "names the seven" do
        expect_raises(PermissionsError, "'' #{NAMES_HELP}") { Choices.from_option("") }
        expect_raises(PermissionsError, "'all' #{NAMES_HELP}") { Choices.from_option("all,tests") }
      end
    end
  end

  describe ".load" do
    it "reads entries in any order" do
      within_project do |root|
        Dir.mkdir(".amber")
        File.write(Choices::FILE_PATH, %({"allow":["Bash(minecart install *)","Bash(amber-lsp lookup *)"]}))
        Choices.load(root).list_of_allowed_rules.should eq(["Bash(amber-lsp lookup *)", "Bash(minecart install *)"])
      end
    end

    context "at the boundary with an empty list or no file" do
      it "keeps everything off, or starts with four on" do
        within_project do |root|
          Choices.load(root).list_of_allowed_rules.size.should eq(4)
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, %({"allow":[]}))
          Choices.load(root).list_of_allowed_rules.should be_empty
          Choices.load(root).chosen?.should be_true
        end
      end
    end

    context "at the boundary with only a watch entry of setup" do
      it "keeps the entry, and nobody has chosen" do
        within_project do |root|
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, %({"watch_entries_of_setup":["Bash(crystal-alpha watch src/a.cr)"]}))
          choices = Choices.load(root)
          choices.chosen?.should be_false
          choices.list_of_setup_watch_rules.should eq(["Bash(crystal-alpha watch src/a.cr)"])
          choices.list_of_allowed_rules.should eq(Choices.at_first.list_of_allowed_rules)
        end
      end
    end

    context "just past the boundary with content that is not a choice" do
      it "names the file and the problem" do
        within_project do |root|
          Dir.mkdir(".amber")
          {
            %({"allow":["Bash(rm *)"]})                                                            => "#{Choices::FILE_PATH} holds an entry this page does not know: Bash(rm *). Remove it and try again.",
            %({"allow":[],"deny":[]})                                                              => "#{Choices::FILE_PATH} cannot be read: Unknown JSON attribute: deny. Repair or delete it and try again.",
            %({})                                                                                  => "#{Choices::FILE_PATH} cannot be read: Missing JSON attribute: allow. Repair or delete it and try again.",
            %({"allow":[],"watch_entries_of_setup":["Bash(crystal-alpha watch src/a.cr)","Read"]}) => "#{Choices::FILE_PATH} holds an entry this page does not know: Read. Remove it and try again.",
            %({"allow":["Bash)                                                                     => "#{Choices::FILE_PATH} cannot be read: Unterminated string at line 1, column 16. Repair or delete it and try again.",
          }.each do |content, message|
            File.write(Choices::FILE_PATH, content)
            expect_raises(PermissionsError, message) { Choices.load(root) }
          end
          File.delete(Choices::FILE_PATH)
          Dir.mkdir(Choices::FILE_PATH)
          expect_raises(PermissionsError, "#{Choices::FILE_PATH} cannot be read: ") { Choices.load(root) }
        end
      end
    end
  end

  describe "#chosen?" do
    it "knows a choice" do
      Choices.from_names(["tests"]).chosen?.should be_true
    end

    context "at the boundary with everything off" do
      it "is a choice too" do
        Choices.from_option("none").chosen?.should be_true
      end
    end

    context "just past the boundary without a saved file" do
      it "is no choice" do
        within_project { |root| Choices.load(root).chosen?.should be_false }
      end
    end
  end

  describe "#list_of_allowed_rules" do
    it "returns the chosen rules" do
      Choices.from_names(["tests"]).list_of_allowed_rules.should eq(["Bash(crystal-alpha spec *)"])
    end

    context "at the boundary with an empty choice" do
      it "stays empty" do
        Choices.new([] of String, [] of String).list_of_allowed_rules.should be_empty
      end
    end

    context "just past the boundary without a choice" do
      it "returns the four that start on" do
        choices = Choices.new(nil, [] of String)
        choices.list_of_chosen_rules.should be_nil
        choices.list_of_allowed_rules.should eq(Choices.at_first.list_of_allowed_rules)
      end
    end
  end

  describe "#recording" do
    it "keeps the choice and writes the entries beside it" do
      choices = Choices.from_names(["tests"]).recording(["Bash(crystal-alpha watch src/a.cr)"])
      choices.to_json.should eq(%({"allow":["Bash(crystal-alpha spec *)"],"watch_entries_of_setup":["Bash(crystal-alpha watch src/a.cr)"]}))
    end

    context "at the boundary with one entry and no choice" do
      it "writes the entry alone" do
        Choices.new(nil, [] of String).recording(["Bash(crystal-alpha watch a.cr)"]).to_json
          .should eq(%({"watch_entries_of_setup":["Bash(crystal-alpha watch a.cr)"]}))
      end
    end

    context "just past the boundary with no entry" do
      it "writes the choice alone" do
        json = Choices.from_option("none").recording([] of String).to_json
        json.should eq(%({"allow":[]}))
        json.should_not contain("watch_entries_of_setup")
      end
    end
  end

  describe "#to_option" do
    it "writes names in the order of the page" do
      Choices.from_names(["tests", "lookup"]).to_option.should eq("lookup,tests")
    end

    context "at the boundary with one name and with all seven" do
      it "writes them so that --allow reads them back" do
        Choices.from_names(["install"]).to_option.should eq("install")
        Choices.from_option("all").to_option.should eq("lookup,watch,format,tests,generate,migrate,install")
      end
    end

    context "just past the boundary with nothing on" do
      it "writes none" do
        Choices.from_option("none").to_option.should eq("none")
        Choices.from_option("none").to_option.should_not be_empty
      end
    end
  end

  describe "#allows?" do
    it "finds a switch that is on" do
      Choices.at_first.allows?(AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.first).should be_true
    end

    context "at the boundary with the last switch that starts on" do
      it "finds it" do
        Choices.at_first.allows?(AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS[3]).should be_true
      end
    end

    context "just past the boundary with the first switch that starts off" do
      it "does not find it" do
        Choices.at_first.allows?(AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS[4]).should be_false
      end
    end
  end
end

describe AmberCLI::Agent::ClaudePermissionSettings do
  describe ".read" do
    it "reads the entries" do
      AmberCLI::Agent::ClaudePermissionSettings.read(%({"permissions":{"allow":["Read"]}})).list_of_allowed_rules.should eq(["Read"])
    end

    context "at the boundary with no text" do
      it "starts empty" do
        AmberCLI::Agent::ClaudePermissionSettings.read("").permissions.should be_nil
      end
    end

    context "just past the boundary with one brace" do
      it "raises" do
        expect_raises(JSON::ParseException, "Unexpected token: <EOF> at line 1, column 2") { AmberCLI::Agent::ClaudePermissionSettings.read("{") }
      end
    end
  end

  describe "#list_of_allowed_rules" do
    it "returns the entries in their order" do
      AmberCLI::Agent::ClaudePermissionSettings.read(%({"permissions":{"allow":["Write","Read"]}})).list_of_allowed_rules.should eq(["Write", "Read"])
    end

    context "at the boundary with an empty list" do
      it "is empty" do
        AmberCLI::Agent::ClaudePermissionSettings.read(%({"permissions":{"allow":[]}})).list_of_allowed_rules.should be_empty
      end
    end

    context "just past the boundary without the list or without permissions" do
      it "is empty as well" do
        ["{}", %({"permissions":{}})].each do |settings|
          AmberCLI::Agent::ClaudePermissionSettings.read(settings).list_of_allowed_rules.should be_empty
        end
      end
    end
  end
end

describe AmberCLI::Agent::ApplyAgentPermissions do
  describe "#decided_by_a_switch?" do
    it "knows the entries of the switches and of setup:agent" do
      ["Bash(minecart install *)", "Bash(crystal-alpha spec)", "Bash(crystal-alpha watch src/app.cr)", "Bash(amber setup:agent)"].each do |rule|
        Apply.new("", Choices.at_first, "src/app.cr").decided_by_a_switch?(rule).should be_true
      end
    end

    context "at the boundary with a watch entry that setup added for an earlier main file" do
      it "knows the exact entry" do
        apply = Apply.new("", Choices.at_first.recording(["Bash(crystal-alpha watch src/old.cr)"]), "src/app.cr")
        apply.decided_by_a_switch?("Bash(crystal-alpha watch src/old.cr)").should be_true
        apply.decided_by_a_switch?("Bash(crystal-alpha watch src/old.cr --run)").should be_false
      end
    end

    context "at the boundary without a main file" do
      it "still knows the four other entries of setup:agent, and no watch entry" do
        Apply.new("", Choices.at_first).decided_by_a_switch?("Bash(amber setup:agent)").should be_true
        Apply.new("", Choices.at_first).decided_by_a_switch?("Bash(crystal-alpha watch src/app.cr)").should be_false
      end
    end

    context "just past the boundary with another file or an option" do
      it "belongs to the owner" do
        ["Bash(crystal-alpha watch src/worker.cr)", "Bash(crystal-alpha watch src/*.cr)", "Bash(crystal-alpha watch a.txt)", "Bash(crystal-alpha watch src/app+dev.cr)", "Bash(crystal-alpha watch src/app.cr --run)", "Bash(crystal-alpha watch app.cr)", "Bash(crystal-alpha spec a.cr)", "Read"].each do |rule|
          Apply.new("", Choices.at_first, "src/app.cr").decided_by_a_switch?(rule).should be_false
        end
      end
    end
  end

  describe "#perform" do
    it "replaces the entries of setup:agent and keeps the owner's" do
      settings = %({"permissions":{"allow":["Read","Bash(crystal-alpha spec)","Bash(amber setup:agent)"],"deny":["Write"]}})
      JSON.parse(AmberCLI::Agent::ApplyAgentPermissions.new(settings, Choices.from_names(["tests"])).perform)
        .should eq(JSON.parse(%({"permissions":{"allow":["Read","Bash(crystal-alpha spec *)"],"deny":["Write"]}})))
    end

    context "at the boundary without settings" do
      it "starts a file" do
        AmberCLI::Agent::ApplyAgentPermissions.new("", Choices.from_names(["tests"])).perform
          .should eq(%({\n  "permissions": {\n    "allow": [\n      "Bash(crystal-alpha spec *)"\n    ]\n  }\n}\n))
      end
    end

    context "at the boundary while nobody has chosen" do
      it "takes away only the watch entry setup added for an earlier main file" do
        settings = %({"permissions":{"allow":["Bash(crystal-alpha watch src/old.cr)","Bash(crystal-alpha watch src/worker.cr)","Bash(crystal-alpha watch src/app.cr)","Bash(crystal-alpha spec *)"]}})
        choices = Choices.new(nil, ["Bash(crystal-alpha watch src/old.cr)", "Bash(crystal-alpha watch src/app.cr)"])
        AmberCLI::Agent::ClaudePermissionSettings.read(Apply.new(settings, choices, "src/app.cr").perform).list_of_allowed_rules
          .should eq(["Bash(crystal-alpha watch src/worker.cr)", "Bash(crystal-alpha watch src/app.cr)", "Bash(crystal-alpha spec *)"])
      end
    end

    context "just past the boundary with settings that are cut off" do
      it "raises instead of starting over" do
        expect_raises(JSON::ParseException, "Unterminated string at line 1, column 10") do
          AmberCLI::Agent::ApplyAgentPermissions.new(%({"permiss), Choices.at_first).perform
        end
      end
    end
  end
end

describe AmberCLI::Agent::SaveAgentPermissions do
  describe "#perform" do
    it "writes the project's file and Claude Code's settings" do
      within_project do |root|
        AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.from_names(["tests"])).perform
        File.read(Choices::FILE_PATH).should eq(%({\n  "allow": [\n    "Bash(crystal-alpha spec *)"\n  ]\n}\n))
        saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
      end
    end

    context "at the boundary with nothing switched on" do
      it "takes back what an earlier save allowed" do
        within_project do |root|
          AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.from_option("all")).perform
          saved_allow_list.size.should eq(7)
          AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.from_option("none")).perform
          saved_allow_list.should be_empty
        end
      end
    end

    context "just past the boundary with settings that cannot be read" do
      it "names the file and saves nothing" do
        within_project do |root|
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", %({"permissions":{"allow":false}}))
          expect_raises(PermissionsError, ".claude/settings.json cannot be read: Expected BeginArray but was Bool at line 1, column 30. Repair it and save again. Nothing was saved.") do
            AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.at_first).perform
          end
          File.exists?(Choices::FILE_PATH).should be_false
        end
      end
    end

    context "just past the boundary with files that are not what they should be" do
      it "names each file and leaves everything as it was" do
        within_project do |root|
          Dir.mkdir(".amber")
          Dir.mkdir(".claude")
          choices, settings = %({"allow":[]}), %({"model":"opus"})
          [
            {Choices::FILE_PATH, %({"allow":["Bash(rm *)"]}), "#{Choices::FILE_PATH} holds an entry this page does not know: Bash(rm *). Remove it and try again."},
            {".claude/settings.json", "{", ".claude/settings.json cannot be read: Unexpected token: <EOF> at line 1, column 2. Repair it and save again. Nothing was saved."},
            {"shard.yml", "name: [", "shard.yml cannot be read: "},
          ].each do |path, broken_content, message|
            File.write(Choices::FILE_PATH, choices)
            File.write(".claude/settings.json", settings)
            File.write("shard.yml", "name: home_garage\n")
            File.write(path, broken_content)
            contents = [Choices::FILE_PATH, ".claude/settings.json", "shard.yml"].map { |file| File.read(file) }
            expect_raises(PermissionsError, message) { AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.at_first).perform }
            [Choices::FILE_PATH, ".claude/settings.json", "shard.yml"].map { |file| File.read(file) }.should eq(contents)
          end
        end
      end
    end

    context "just past the boundary with a manifest that nobody may read" do
      it "names it and saves nothing" do
        within_project do |root|
          File.chmod("shard.yml", 0o000)
          expect_raises(PermissionsError, "shard.yml cannot be read: Error opening file with mode 'r': '#{File.join(root, "shard.yml")}': Permission denied. Nothing was saved.") do
            Save.new(root, Choices.at_first).perform
          end
          File.exists?(Choices::FILE_PATH).should be_false
        end
      end
    end

    context "just past the boundary with a file where the folder should be" do
      it "leaves the project's file as it was, or missing" do
        within_project do |root|
          File.write(".claude", "a file where the folder should be")
          [nil, %({"allow":[]})].each do |previous_content|
            File.write(Choices::FILE_PATH, previous_content) if previous_content
            expect_raises(PermissionsError, ".claude/settings.json cannot be written: File exists. Nothing was saved.") do
              AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.at_first).perform
            end
            Dir.children(".amber").sort!.should eq(previous_content ? ["agent_permissions.json", "agent_settings.lock"] : ["agent_settings.lock"])
            File.read(Choices::FILE_PATH).should eq(previous_content) if previous_content
          end
        end
      end
    end

    it "keeps a link and the mode of the file, and refuses a read-only file" do
      within_project do |root|
        Dir.mkdir(".claude")
        Dir.mkdir("shared")
        File.write("shared/settings.json", "{}")
        File.chmod("shared/settings.json", 0o600)
        File.symlink("../shared/settings.json", ".claude/settings.json")
        AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.from_names(["tests"])).perform
        File.symlink?(".claude/settings.json").should be_true
        File.read("shared/settings.json").should contain("Bash(crystal-alpha spec *)")
        File.info("shared/settings.json").permissions.value.should eq(0o600)

        File.chmod("shared/settings.json", 0o400)
        contents = [File.read(Choices::FILE_PATH), File.read("shared/settings.json")]
        expect_raises(PermissionsError, ".claude/settings.json cannot be written: it is read-only. Nothing was saved.") do
          AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.at_first).perform
        end
        [File.read(Choices::FILE_PATH), File.read("shared/settings.json")].should eq(contents)
      end
    end

    it "makes the absent file that a link names, and keeps the link" do
      [{Choices::FILE_PATH, "../shared/choices.json"}, {".claude/settings.json", "../shared/settings.json"}].each do |path, target|
        within_project do |root|
          ["shared", ".amber", ".claude"].each { |folder| Dir.mkdir(folder) }
          File.symlink(target, path)
          Save.new(root, Choices.from_names(["tests"])).perform
          File.readlink(path).should eq(target)
          File.read(File.join("shared", File.basename(target))).should contain("Bash(crystal-alpha spec *)")
          Dir.children("shared").should eq([File.basename(target)])
          Choices.load(root).to_option.should eq("tests")
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    context "at the boundary with a link to a link, and with a full path" do
      it "follows both to the absent file" do
        within_project do |root|
          ["shared", ".claude"].each { |folder| Dir.mkdir(folder) }
          File.symlink("../shared/next.json", ".claude/settings.json")
          File.symlink(File.join(root, "shared/settings.json"), "shared/next.json")
          Save.new(root, Choices.from_names(["tests"])).perform
          File.symlink?("shared/next.json").should be_true
          File.file?("shared/settings.json").should be_true
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    context "just past the boundary with a link that cannot be followed" do
      it "gives the exact reason and saves nothing" do
        {
          "../missing/settings.json" => "No such file or directory",
          "settings.json"            => "its links lead back to themselves",
        }.each do |target, reason|
          within_project do |root|
            Dir.mkdir(".claude")
            File.symlink(target, ".claude/settings.json")
            expect_raises(PermissionsError, ".claude/settings.json cannot be written: #{reason}. Nothing was saved.") do
              Save.new(root, Choices.at_first).perform
            end
            File.readlink(".claude/settings.json").should eq(target)
            Dir.children(".amber").should eq(["agent_settings.lock"])
          end
        end
      end
    end

    it "takes the settings from the choices file as it is on the disk" do
      within_project do |root|
        Save.new(root, Choices.from_names(["tests"]), FilesChangedByAnEditor.new(root)).perform
        Choices.load(root).to_option.should eq("install")
        saved_allow_list.should eq(["Bash(minecart install *)"])
      end
    end

    it "turns off the watch entry setup added after the main file changed, and keeps the owner's" do
      within_project do |root|
        ["src", ".claude"].each { |folder| Dir.mkdir(folder) }
        ["src/home_garage.cr", "src/new.cr"].each { |path| File.write(path, "") }
        File.write(".claude/settings.json", %({"permissions":{"allow":["Bash(crystal-alpha watch src/worker.cr)"]}}))
        AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
        saved_allow_list.should contain("Bash(crystal-alpha watch src/home_garage.cr)")
        File.write("shard.yml", "name: home_garage\ntargets:\n  new:\n    main: src/new.cr\n")

        Save.new(root, Choices.from_option("none")).perform
        saved_allow_list.should eq(["Bash(crystal-alpha watch src/worker.cr)"])
        Save.new(root, Choices.from_names(["tests"])).perform
        saved_allow_list.should eq(["Bash(crystal-alpha watch src/worker.cr)", "Bash(crystal-alpha spec *)"])
      end
    end

    it "turns off the watch entry of the main file without a record too" do
      within_project do |root|
        ["src", ".claude"].each { |folder| Dir.mkdir(folder) }
        File.write("src/home_garage.cr", "")
        File.write(".claude/settings.json", %({"permissions":{"allow":["Bash(crystal-alpha watch src/home_garage.cr)","Bash(crystal-alpha watch src/worker.cr)"]}}))
        Save.new(root, Choices.from_option("none")).perform
        saved_allow_list.should eq(["Bash(crystal-alpha watch src/worker.cr)"])
      end
    end

    it "turns off the watch entry of a main file named like the placeholder" do
      within_project do |root|
        Dir.mkdir("src")
        File.write("src/__AMBER_MAIN__.cr", "")
        File.write("shard.yml", "name: home_garage\ntargets:\n  app:\n    main: src/__AMBER_MAIN__.cr\n")
        AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
        saved_allow_list.should contain("Bash(crystal-alpha watch src/__AMBER_MAIN__.cr)")
        saved_allow_list.size.should eq(5)
        Save.new(root, Choices.from_option("none")).perform
        saved_allow_list.should be_empty
      end
    end
  end
end

describe AmberCLI::Agent::AgentSettingsFiles do
  describe "#lock" do
    it "returns what the block returns and leaves the lock free" do
      within_project do |root|
        Files.new(root).lock { "done" }.should eq("done")
        File.open(Files::LOCK_PATH, &.flock_exclusive(blocking: false))
      end
    end

    context "at the boundary with a second command" do
      it "lets it wait until the first one is done" do
        within_project do |root|
          finished = Channel(String).new(2)
          Files.new(root).lock do
            spawn { Files.new(root).lock { finished.send("second") } }
            sleep 150.milliseconds
            finished.send("first")
          end
          receive_soon(finished).should eq("first")
          receive_soon(finished).should eq("second")
        end
      end
    end

    context "just past the boundary with a block that fails, or no place for the lock" do
      it "frees the lock, or names the reason" do
        within_project do |root|
          expect_raises(KeyError, "broken") { Files.new(root).lock { raise KeyError.new("broken") } }
          File.open(Files::LOCK_PATH, &.flock_exclusive(blocking: false))
          File.delete(Files::LOCK_PATH)
          Dir.delete(".amber")
          File.write(".amber", "a file where the folder should be")
          expect_raises(AmberCLI::Agent::AgentSettingsFileError, ".amber/agent_settings.lock cannot be written: File exists.") { Files.new(root).lock { } }
        end
      end
    end
  end

  describe "#read" do
    it "returns the text" do
      within_project { |root| Files.new(root).read("shard.yml").should eq("name: home_garage\n") }
    end

    context "at the boundary without the file" do
      it "is empty" do
        within_project { |root| Files.new(root).read(".claude/settings.json").should be_empty }
      end
    end

    context "just past the boundary with a folder in its place" do
      it "names the reason" do
        within_project do |root|
          Dir.mkdir_p(".claude/settings.json")
          expect_raises(AmberCLI::Agent::AgentSettingsFileError, ".claude/settings.json cannot be read: Is a directory.") { Files.new(root).read(".claude/settings.json") }
        end
      end
    end
  end

  describe "#prepare" do
    it "changes no file, and nothing is left when the work ends there" do
      within_project do |root|
        files = Files.new(root)
        files.lock do
          files.prepare(["shard.yml"])
          Dir.children(root).size.should eq(3)
          File.read("shard.yml").should eq("name: home_garage\n")
        end
        Dir.children(root).sort!.should eq([".amber", "shard.yml"])
      end
    end

    context "at the boundary with no path" do
      it "does nothing" do
        within_project do |root|
          Files.new(root).prepare([] of String)
          Dir.children(root).should eq(["shard.yml"])
        end
      end
    end

    context "just past the boundary with a second path that is read-only" do
      it "names it and removes what it started" do
        within_project do |root|
          File.write("fixed.json", "{}", perm: 0o400)
          files = Files.new(root)
          expect_raises(AmberCLI::Agent::AgentSettingsFileError, "fixed.json cannot be written: it is read-only.") do
            files.lock { files.prepare(["shard.yml", "fixed.json"]) }
          end
          Dir.children(root).sort!.should eq([".amber", "fixed.json", "shard.yml"])
        end
      end
    end
  end

  describe "#replace" do
    it "puts the new text in place" do
      within_project do |root|
        files = Files.new(root)
        files.lock do
          files.prepare([".claude/settings.json"])
          files.replace(".claude/settings.json", "{}")
        end
        File.read(".claude/settings.json").should eq("{}")
        Dir.children(".claude").should eq(["settings.json"])
      end
    end

    context "at the boundary with an empty text" do
      it "empties the file" do
        within_project do |root|
          files = Files.new(root)
          files.lock { files.prepare(["shard.yml"]); files.replace("shard.yml", "") }
          File.read("shard.yml").should be_empty
        end
      end
    end

    context "just past the boundary with a file that nobody prepared" do
      it "raises and changes nothing" do
        within_project do |root|
          expect_raises(KeyError, %(Missing hash key: "shard.yml")) { Files.new(root).replace("shard.yml", "") }
          File.read("shard.yml").should eq("name: home_garage\n")
        end
      end

      it "takes one replacement for each time it was prepared, inside one lock" do
        within_project do |root|
          files = Files.new(root)
          files.lock do
            files.prepare(["done.txt", "left.txt"])
            files.replace("done.txt", "new")
            expect_raises(KeyError, %(Missing hash key: "done.txt")) { files.replace("done.txt", "newer") }
          end
          files.lock do
            expect_raises(KeyError, %(Missing hash key: "left.txt")) { files.replace("left.txt", "late") }
          end
          File.read("done.txt").should eq("new")
          File.exists?("left.txt").should be_false
        end
      end
    end
  end
end

describe AmberCLI::Agent::InstallAgentSettings do
  describe "#perform" do
    it "records the watch entry it adds and names the files it wrote" do
      within_project do |root|
        AmberCLI::Agent::InstallAgentSettings.new(root, "src/a.cr").perform
          .should eq([".amber/agent_permissions.json", ".claude/settings.json", ".codex/hooks.json"])
        File.read(Choices::FILE_PATH).should eq(%({\n  "watch_entries_of_setup": [\n    "Bash(crystal-alpha watch src/a.cr)"\n  ]\n}\n))
        saved_allow_list.should eq(Guidance.list_of_rules("src/a.cr"))
        File.read(".codex/hooks.json").should contain("amber-agent-hook")
        AmberCLI::Agent::InstallAgentSettings.new(root, "src/a.cr").perform.should be_empty
      end
    end

    it "replaces its entry when the main file changes, and back again" do
      within_project do |root|
        ["src/a.cr", "src/b.cr", "src/a.cr"].each do |main_file|
          AmberCLI::Agent::InstallAgentSettings.new(root, main_file).perform
          saved_allow_list.select(&.includes?(" watch ")).should eq(["Bash(crystal-alpha watch #{main_file})"])
        end
        Choices.load(root).list_of_setup_watch_rules.should eq(["Bash(crystal-alpha watch src/a.cr)", "Bash(crystal-alpha watch src/b.cr)"])
      end
    end

    context "at the boundary with the same entry of the owner's" do
      it "records nothing, so the entry stays when the main file changes" do
        within_project do |root|
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", %({"permissions":{"allow":["Bash(crystal-alpha watch src/a.cr)"]}}))
          AmberCLI::Agent::InstallAgentSettings.new(root, "src/a.cr").perform
          File.exists?(Choices::FILE_PATH).should be_false
          AmberCLI::Agent::InstallAgentSettings.new(root, "src/b.cr").perform
          saved_allow_list.should contain("Bash(crystal-alpha watch src/a.cr)")
        end
      end
    end

    context "at the boundary with a saved choice" do
      it "brings the settings in line with it and leaves its file alone" do
        within_project do |root|
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, %({"allow":["Bash(minecart install *)"]}))
          AmberCLI::Agent::InstallAgentSettings.new(root, "src/a.cr").perform.should eq([".claude/settings.json", ".codex/hooks.json"])
          File.read(Choices::FILE_PATH).should eq(%({"allow":["Bash(minecart install *)"]}))
          saved_allow_list.should eq(["Bash(minecart install *)"])
        end
      end
    end

    context "just past the boundary with a file that cannot be read or written" do
      it "names it, and changes nothing" do
        within_project do |root|
          [".amber", ".claude"].each { |folder| Dir.mkdir(folder) }
          File.write(Choices::FILE_PATH, "[")
          expect_raises(PermissionsError, "#{Choices::FILE_PATH} cannot be read: ") { AmberCLI::Agent::InstallAgentSettings.new(root, "src/a.cr").perform }
          File.delete(Choices::FILE_PATH)
          File.write(".claude/settings.json", "{}", perm: 0o400)
          expect_raises(PermissionsError, ".claude/settings.json cannot be written: it is read-only. Repair that, then run amber setup:agent again.") do
            AmberCLI::Agent::InstallAgentSettings.new(root, "src/a.cr").perform
          end
          Dir.children(".amber").should eq(["agent_settings.lock"])
          File.read(".claude/settings.json").should eq("{}")
          Dir.exists?(".codex").should be_false
        end
      end
    end
  end
end

describe AmberCLI::Agent::InstallClaudeAmberLSPPlugin do
  describe "#perform" do
    it "adds the plugin and keeps the entries" do
      within_project do |root|
        Save.new(root, Choices.from_names(["tests"])).perform
        AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform.last.should eq(".claude/settings.json")
        saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        File.read(".claude/settings.json").should contain("amber-lsp@amber")
      end
    end

    context "at the boundary with nothing left to change" do
      it "writes nothing" do
        within_project do
          AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform.size.should eq(4)
          AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform.should be_empty
        end
      end
    end

    context "just past the boundary with read-only settings" do
      it "names the file and keeps every byte" do
        within_project do
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", "{}", perm: 0o400)
          expect_raises(PermissionsError, ".claude/settings.json cannot be written: it is read-only.") { AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform }
          File.read(".claude/settings.json").should eq("{}")
        end
      end
    end
  end
end

describe AmberCLI::Agent::FindProjectMainFile do
  describe "#perform" do
    it "finds the first target" do
      within_project do |root|
        Dir.mkdir("src")
        File.write("src/worker.cr", "")
        File.write("shard.yml", "name: home_garage\ntargets:\n  worker:\n    main: src/worker.cr\n")
        AmberCLI::Agent::FindProjectMainFile.new(root).perform.should eq("src/worker.cr")
      end
    end

    context "at the boundary without targets" do
      it "takes the file with the project's name" do
        within_project do |root|
          Dir.mkdir("src")
          File.write("src/home_garage.cr", "")
          ["name: home_garage\n", "name: home_garage\ntargets:\n"].each do |manifest|
            File.write("shard.yml", manifest)
            AmberCLI::Agent::FindProjectMainFile.new(root).perform.should eq("src/home_garage.cr")
          end
        end
      end
    end

    context "just past the boundary" do
      it "finds nothing" do
        within_project do |root|
          Dir.mkdir("src")
          ["src/home_garage.cr", "src/home+dev.cr", "src/home.txt"].each { |path| File.write(path, "") }
          AmberCLI::Agent::FindProjectMainFile.new(File.join(root, "src")).perform.should be_nil
          [
            "name: other", "version: 1.0.0", "[]", "just text",
            "name: home_garage\ntargets:\n  app: src/home_garage.cr", "name: home_garage\ntargets:\n  app: {}",
            "targets:\n  app:\n    main: src/home+dev.cr", "targets:\n  app:\n    main: src/home.txt",
            "targets:\n  app:\n    main: src/../src/home_garage.cr", "targets:\n  app:\n    main: src/missing.cr",
          ].each do |manifest|
            File.write("shard.yml", manifest)
            AmberCLI::Agent::FindProjectMainFile.new(root).perform.should be_nil
          end
        end
      end
    end
  end
end

describe AmberCLI::Agent::AgentSetupGuidance do
  describe ".list_of_rules" do
    it "puts the main file in the watch entry" do
      AmberCLI::Agent::AgentSetupGuidance.list_of_rules("src/app.cr").should eq([
        "Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha watch src/app.cr)",
        "Bash(crystal-alpha spec)", "Bash(amber setup:agent)",
      ])
    end

    context "at the boundary with the shortest file name" do
      it "still has five entries" do
        AmberCLI::Agent::AgentSetupGuidance.list_of_rules("a.cr").should contain("Bash(crystal-alpha watch a.cr)")
      end
    end

    context "just past the boundary without a main file" do
      it "has no watch entry" do
        AmberCLI::Agent::AgentSetupGuidance.list_of_rules(nil).should eq([
          "Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha spec)", "Bash(amber setup:agent)",
        ])
        AmberCLI::Agent::AgentSetupGuidance.list_of_rules(nil).join(' ').should_not contain("watch")
      end
    end
  end

  describe ".watch_rule" do
    it "names the main file" do
      Guidance.watch_rule("src/app.cr").should eq("Bash(crystal-alpha watch src/app.cr)")
    end

    context "at the boundary with the shortest file name" do
      it "names it" do
        Guidance.watch_rule("a.cr").should eq("Bash(crystal-alpha watch a.cr)")
      end
    end

    context "just past the boundary with a file named like the placeholder" do
      it "fills it in once and keeps the entry" do
        Guidance.watch_rule("src/__AMBER_MAIN__.cr").should eq("Bash(crystal-alpha watch src/__AMBER_MAIN__.cr)")
        Guidance.list_of_rules("src/__AMBER_MAIN__.cr").should contain("Bash(crystal-alpha watch src/__AMBER_MAIN__.cr)")
      end
    end
  end

  describe ".watch_rule?" do
    it "knows its own entry" do
      Guidance.watch_rule?("Bash(crystal-alpha watch src/app.cr)").should be_true
    end

    context "at the boundary with the shortest file name" do
      it "knows it" do
        Guidance.watch_rule?("Bash(crystal-alpha watch a.cr)").should be_true
      end
    end

    context "just past the boundary with the entry of a switch or another command" do
      it "does not know it" do
        ["Bash(crystal-alpha watch *)", "Bash(crystal-alpha spec a.cr)", "Read"].each { |rule| Guidance.watch_rule?(rule).should be_false }
      end
    end
  end
end

describe AmberCLI::Agent::AgentPermissionsPage do
  describe "#answer" do
    it "reads the switches the page sends" do
      answer = page.answer(post("allow=lookup&allow=install"), HOST)
      answer.status.should eq(HTTP::Status::OK)
      answer.choices.try(&.list_of_allowed_rules).should eq(["Bash(amber-lsp lookup *)", "Bash(minecart install *)"])
    end

    it "opens with the secret address" do
      page.answer(HTTP::Request.new("GET", "/secret", HTTP::Headers{"Host" => HOST}), HOST).should eq(PageAnswer.new(:ok))
    end

    context "at the boundary with no switch on, and with 1,024 bytes" do
      it "reads both" do
        page.answer(post(""), HOST).choices.try(&.list_of_allowed_rules).should eq([] of String)
        longest_body = "allow=tests&".ljust(1024, '&')
        page.answer(post(longest_body), HOST).choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
      end
    end

    context "just past the boundary" do
      it "refuses each request that the page itself never sends, with its reason" do
        exact_address = "Open the exact address that amber setup:permissions printed."
        only_this_page = "Only this page can save the choices."
        cut_off = HTTP::Request.from_io(IO::Memory.new("POST /secret HTTP/1.1\r\nHost: #{HOST}\r\nOrigin: http://#{HOST}\r\nContent-Length: 12\r\n\r\nallow=tes")).as(HTTP::Request)
        without_a_size = post("allow=tests")
        without_a_size.headers.delete("Content-Length")
        {
          post("allow=tests", host: "evil.example:4000") => PageAnswer.new(:forbidden, exact_address),
          post("allow=tests", host: "localhost:4000") => PageAnswer.new(:forbidden, exact_address),
          post("allow=tests", path: "/secreT") => PageAnswer.new(:not_found, exact_address),
          post("allow=tests", path: "/") => PageAnswer.new(:not_found, exact_address),
          post("allow=tests", origin: "https://evil.example") => PageAnswer.new(:forbidden, only_this_page),
          post("allow=tests", origin: "null") => PageAnswer.new(:forbidden, only_this_page),
          post("allow=tests", origin: nil) => PageAnswer.new(:forbidden, only_this_page),
          HTTP::Request.new("PUT", "/secret", HTTP::Headers{"Host" => HOST}) => PageAnswer.new(:method_not_allowed, "This page only opens and saves."),
          post("allow=tests&".ljust(1025, '&')) => PageAnswer.new(:payload_too_large, "The page sent more than 1024 bytes."),
          cut_off => PageAnswer.new(:bad_request, "The choices did not arrive in full."),
          without_a_size => PageAnswer.new(:bad_request, "The choices did not arrive in full."),
          post("deny=tests") => PageAnswer.new(:bad_request, "The page sent an unknown field."),
          post("allow=deploy") => PageAnswer.new(:bad_request, "'deploy' #{NAMES_HELP}"),
        }.each do |request, expected|
          answer = page.answer(request, HOST)
          answer.should eq(expected)
          answer.choices.should be_nil
        end
      end
    end
  end

  describe "#render" do
    it "shows the name of the project, each switch with its command, and the first four on" do
      html = String.build { |io| page.render(PageAnswer.new(:ok), io) }
      html.should contain("<title>home_garage: what may your agent do without asking?</title>")
      html.should contain("<span>Install libraries</span><code>minecart install *</code>")
      html.scan(" checked>").size.should eq(4)
    end

    context "at the boundary with a save that failed" do
      it "keeps the person's switches and says why" do
        html = String.build { |io| page.render(PageAnswer.new(:internal_server_error, "Disk <full>", Choices.from_names(["install"])), io) }
        html.should contain(%(<p class="problem" role="alert">Disk &lt;full&gt;</p>))
        html.scan(/value="([a-z]+)"[^>]* checked>/).map(&.[1]).should eq(["install"])
      end
    end

    context "just past the boundary for a stranger" do
      it "shows neither the switches nor the name in its raw form" do
        page = Page.new(Dir.current, "<b>x", Choices.at_first, "secret")
        [HTTP::Status::FORBIDDEN, HTTP::Status::NOT_FOUND, HTTP::Status::METHOD_NOT_ALLOWED].each do |status|
          html = String.build { |io| page.render(PageAnswer.new(status, "Why"), io) }
          html.should contain("<p>Why</p>")
          html.should_not contain("<form")
          html.should_not contain("<b>x")
          html.should_not contain("secret")
        end
      end
    end
  end

  describe "#save" do
    it "saves the choices of an answer" do
      within_project do |root|
        answer = PageAnswer.new(:ok, choices: Choices.from_names(["tests"]))
        page(root).save(answer).should eq(answer)
        saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
      end
    end

    context "at the boundary with an answer without choices" do
      it "writes nothing and passes it on" do
        within_project do |root|
          page(root).save(PageAnswer.new(:ok)).should eq(PageAnswer.new(:ok))
          Dir.children(root).should eq(["shard.yml"])
        end
      end
    end

    context "just past the boundary with a second save" do
      it "answers 409 and keeps the first" do
        within_project do |root|
          page = page(root)
          page.save(PageAnswer.new(:ok, choices: Choices.from_names(["tests"])))
          answer = page.save(PageAnswer.new(:ok, choices: Choices.from_names(["install"])))
          answer.should eq(PageAnswer.new(:conflict, "An earlier save went through and counts. Run amber setup:permissions again to change the choices."))
          String.build { |io| page.render(answer, io) }.should_not contain("<form")
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end
  end

  describe "#close" do
    it "returns what was saved" do
      within_project do |root|
        page = page(root)
        page.save(PageAnswer.new(:ok, choices: Choices.from_names(["tests"])))
        page.close.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
      end
    end

    context "at the boundary with no save" do
      it "returns nil" do
        page.close.should be_nil
      end
    end

    context "just past the boundary with a save after the end" do
      it "answers 409 and writes nothing" do
        within_project do |root|
          page = page(root)
          page.close
          answer = page.save(PageAnswer.new(:ok, choices: Choices.at_first))
          answer.should eq(PageAnswer.new(:conflict, "The time to choose is over. Run amber setup:permissions again to change the choices."))
          answer.choices.should be_nil
          Dir.children(root).should eq(["shard.yml"])
        end
      end
    end
  end

  describe "#run" do
    it "serves on this computer, saves once and ends" do
      within_project do |root|
        page_address = ""
        choices = page(root).run(10.seconds) do |address|
          page_address = address
          address.should match(/\Ahttp:\/\/127\.0\.0\.1:\d+\/secret\z/)
          opened = HTTP::Client.get(address)
          opened.status_code.should eq(200)
          opened.headers["Cache-Control"].should eq("no-store")
          opened.headers["Referrer-Policy"].should eq("same-origin")
          opened.headers["X-Content-Type-Options"].should eq("nosniff")
          opened.headers["Content-Security-Policy"].should contain("default-src 'none'")
          opened.headers["Content-Security-Policy"].should contain("frame-ancestors 'none'")
          HTTP::Client.put(address).headers["Allow"].should eq("GET, POST")
          HTTP::Client.post(address, body: "allow=install").status_code.should eq(403)
          File.exists?(Choices::FILE_PATH).should be_false
          saved = HTTP::Client.post(address, HTTP::Headers{"Origin" => address.rchop("/secret")}, "allow=tests")
          saved.status_code.should eq(200)
          saved.body.should contain("Saved. You can close this page.")
        end
        choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
        saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        expect_raises(Socket::ConnectError, "Error connecting to '127.0.0.1:") { HTTP::Client.get(page_address) }
      end
    end

    it "stays open after it was opened and after a save that failed" do
      within_project do |root|
        choices = page(root).run(10.seconds) do |address|
          HTTP::Client.get(address).status_code.should eq(200)
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", "{")
          send_save(address, "allow=tests").status_code.should eq(500)
          File.delete(".claude/settings.json")
          spawn { sleep 50.milliseconds; send_save(address, "allow=tests") }
        end
        choices.try(&.to_option).should eq("tests")
      end
    end

    context "at the boundary with two saves at once" do
      it "saves one, and the other one learns it with 409" do
        within_project do |root|
          page = PageWithSlowSave.new(root, "home_garage", Choices.at_first, "secret")
          answers = Channel({Int32, String}).new(2)
          choices = page.run(10.seconds) do |address|
            {"tests", "install"}.each { |name| spawn { answers.send({send_save(address, "allow=#{name}").status_code, name}) } }
            2.times { receive_soon(page.arrivals) }
            page.may_finish.send(nil)
          end
          list_of_answers = [receive_soon(answers), receive_soon(answers)].sort!
          list_of_answers.map(&.first).should eq([200, 409])
          list_of_answers.map(&.last).sort!.should eq(["install", "tests"])
          choices.should eq(page.close)
          saved_allow_list.should eq(Choices.from_names([list_of_answers.first.last]).list_of_allowed_rules)
          choices.try(&.list_of_allowed_rules).should eq(saved_allow_list)
          Choices.load(root).list_of_allowed_rules.should eq(saved_allow_list)
          receive_soon(page.started)
          select
          when page.started.receive then fail "Two saves wrote files"
          else
          end
        end
      end
    end

    context "at the boundary with a save under way when the time is over" do
      it "waits for it and returns the choices" do
        within_project do |root|
          page = PageWithSlowSave.new(root, "home_garage", Choices.at_first, "secret")
          choices = page.run(1.millisecond) do |address|
            spawn { send_save(address, "allow=tests") rescue IO::Error }
            receive_soon(page.started)
            spawn { sleep 50.milliseconds; page.may_finish.send(nil) }
          end
          choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    context "at the boundary with a browser that is gone after the save" do
      it "ends at once with the saved choices" do
        within_project do |root|
          started_at = Time.instant
          choices = PageWithLostAnswer.new(root, "home_garage", Choices.at_first, "secret").run(10.seconds) do |address|
            spawn { send_save(address, "allow=tests") rescue IO::Error }
          end
          choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
          (Time.instant - started_at).should be < 5.seconds
        end
      end
    end

    context "at the boundary with a save after one that failed" do
      it "stays open until the settings are repaired" do
        within_project do |root|
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", "{")
          choices = page(root).run(10.seconds) do |address|
            HTTP::Client.get(address).status_code.should eq(200)
            failed = send_save(address, "allow=install")
            failed.status_code.should eq(500)
            failed.body.scan(/value="([a-z]+)"[^>]* checked>/).map(&.[1]).should eq(["install"])
            failed.body.should contain(".claude/settings.json cannot be read")
            File.write(".claude/settings.json", "{}")
            retried = send_save(address, "allow=tests")
            retried.status_code.should eq(200)
            retried.body.should contain("Saved. You can close this page.")
          end
          choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    context "at the boundary with settings that cannot be written after the choices" do
      it "says what is left to do, and a second press of Save finishes it" do
        within_project do |root|
          page = PageWithoutRoom.new(root, "home_garage", Choices.at_first, "secret")
          page.unfinished_save_message.should be_nil
          choices = page.run(10.seconds) do |address|
            unfinished = send_save(address, "allow=tests")
            unfinished.status_code.should eq(500)
            unfinished.body.should contain(UNFINISHED_SAVE)
            page.unfinished_save_message.should eq(UNFINISHED_SAVE)
            Choices.load(root).to_option.should eq("tests")
            File.exists?(".claude/settings.json").should be_false
            page.has_room = true
            send_save(address, "allow=tests").status_code.should eq(200)
          end
          choices.try(&.to_option).should eq("tests")
          page.unfinished_save_message.should be_nil
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    context "just past the boundary when nobody saves in time" do
      it "returns nil at once and leaves the project as it was" do
        within_project do |root|
          started_at = Time.instant
          page(root).run(20.milliseconds) { |address| HTTP::Client.get(address) }.should be_nil
          (Time.instant - started_at).should be < 2.seconds
          Dir.children(root).should eq(["shard.yml"])
        end
      end
    end
  end
end

describe AmberCLI::Commands::SetupPermissionsCommand do
  it "is found by both names" do
    AmberCLI::Core::CommandRegistry.find_command("setup:permissions").should eq(AmberCLI::Commands::SetupPermissionsCommand)
    AmberCLI::Core::CommandRegistry.find_command("permissions").should eq(AmberCLI::Commands::SetupPermissionsCommand)
  end

  it "lists the seven names" do
    help = AmberCLI::Commands::SetupPermissionsCommand.new("setup:permissions").help_description
    AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.each { |permission| help.should contain("\n  #{permission.choice_name} ") }
  end

  describe "#setup_command_options" do
    it "takes names for --allow" do
      within_project { run_command(["--allow", "tests"]) && saved_allow_list.should eq(["Bash(crystal-alpha spec *)"]) }
    end

    context "at the boundary with a single name" do
      it "allows only that one" do
        within_project { run_command(["--allow", "lookup"]) && saved_allow_list.should eq(["Bash(amber-lsp lookup *)"]) }
      end
    end

    context "just past the boundary with --allow and no names" do
      it "shows how to write them" do
        within_project do
          command = RecordPermissionsMessages.new("setup:permissions")
          expect_raises(StoppedWithFailure, "status 1") { command.parse_and_execute(["--allow"]) }
          command.list_of_messages.should eq(["Error: --allow needs names, such as --allow lookup,tests"])
        end
      end
    end
  end

  describe "#perform" do
    it "opens the page, saves what the person chose and reports it" do
      within_project do
        command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 10.seconds)
        command.act_as_browser = ->(address : String) do
          HTTP::Client.get(address).body.should contain("home_garage")
          HTTP::Client.post(address, HTTP::Headers{"Origin" => address.rpartition('/').first}, "allow=tests")
          nil
        end
        command.perform.should be_true
        command.list_of_messages.should eq([
          "Choose on this page, then press Save:\n  #{command.list_of_opened_addresses.first}",
          "Saved in .amber/agent_permissions.json and .claude/settings.json.",
          "  asks     lookup    amber-lsp lookup *",
          "  asks     watch     crystal-alpha watch *",
          "  asks     format    crystal-alpha tool format *",
          "  allowed  tests     crystal-alpha spec *",
          "  asks     generate  amber generate *",
          "  asks     migrate   amber database migrate *",
          "  asks     install   minecart install *",
        ])
      end
    end

    it "shows what the page starts with, and what was chosen" do
      within_project do
        first_list = run_command(["--list"]).list_of_messages
        first_list.first.should eq("Nothing is chosen yet. The page starts with:")
        first_list.count(&.starts_with?("  allowed")).should eq(4)
        Dir.children(".").should eq(["shard.yml"])
        run_command(["--allow", "none"])
        second_list = run_command(["--list"]).list_of_messages
        second_list.first.should eq("Chosen for this project:")
        second_list.count(&.starts_with?("  allowed")).should eq(0)
      end
    end

    context "at the boundary with a project that has no name" do
      it "shows the name of its folder" do
        SpecHelper.within_temp_directory do |root|
          File.write("shard.yml", "version: 0.1.0\n")
          command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 20.milliseconds)
          command.act_as_browser = ->(address : String) { HTTP::Client.get(address).body.should contain(%(<div class="project">#{File.basename(root)}</div>)); nil }
          command.perform.should be_false
        end
      end
    end

    context "just past the boundary with a save that is unfinished when the time is over" do
      it "says that the choices are saved and what is left to do" do
        within_project do
          command = CommandWithoutRoom.new("setup:permissions", Dir.current, 20.milliseconds)
          command.act_as_browser = ->(address : String) { HTTP::Client.post(address, HTTP::Headers{"Origin" => address.rpartition('/').first}, "allow=tests"); nil }
          command.perform.should be_false
          command.list_of_messages.last.should eq("Error: #{UNFINISHED_SAVE}")
          run_command(["--allow", "tests"]).list_of_messages.first.should eq("Saved in .amber/agent_permissions.json and .claude/settings.json.")
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    context "just past the boundary with a saved file that cannot be read" do
      it "opens no page and names the file" do
        within_project do
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, "[]")
          command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 10.seconds)
          command.perform.should be_false
          command.list_of_opened_addresses.should be_empty
          command.list_of_messages.first.should start_with("Error: .amber/agent_permissions.json cannot be read: ")
        end
      end
    end
  end

  it "refuses the same broken file on the page and with --allow, and keeps every byte" do
    within_project do
      Dir.mkdir(".amber")
      Dir.mkdir(".claude")
      broken_choices, settings = %({"allow":["Bash(unknown *)"]}), %({ "model" : "opus" })
      File.write(Choices::FILE_PATH, broken_choices)
      File.write(".claude/settings.json", settings)
      [[] of String, ["--allow", "tests"]].each do |arguments|
        failed_messages(arguments).should eq(["Error: .amber/agent_permissions.json holds an entry this page does not know: Bash(unknown *). Remove it and try again."])
        [File.read(Choices::FILE_PATH), File.read(".claude/settings.json")].should eq([broken_choices, settings])
      end
    end
  end

  describe "#execute" do
    it "leaves the browser closed with --no-open" do
      within_project do
        command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 20.milliseconds)
        expect_raises(StoppedWithFailure, "status 1") { command.parse_and_execute(["--no-open"]) }
        command.list_of_opened_addresses.should be_empty
        command.list_of_messages.first.should start_with("Choose on this page, then press Save:\n  http://127.0.0.1:")
      end
    end

    context "at the boundary with the time a person has" do
      it "waits 30 minutes" do
        AmberCLI::Commands::SetupPermissionsCommand.new("setup:permissions").wait_limit.should eq(30.minutes)
      end
    end

    context "just past the boundary" do
      it "ends with status 1 and the reason" do
        within_project do
          expect_raises(StoppedWithFailure, "status 1") { run_command(["--list", "--allow", "deploy"]) }
          failed_messages([] of String, 20.milliseconds).last.should eq("Error: Nobody pressed Save within 0 minutes. Nothing was saved.")
          failed_messages(["tests"]).should eq(["Error: Unknown argument tests. Write names after --allow, such as --allow lookup,tests."])
          failed_messages(["--allow", "deploy"]).should eq(["Error: 'deploy' #{NAMES_HELP}"])
          File.write("shard.yml", "name: [")
          failed_messages(["--list"]).first.should start_with("Error: shard.yml cannot be read: ")
          File.delete("shard.yml")
          failed_messages(["--list"]).should eq(["Error: Run amber setup:permissions in the folder of your project, the one with shard.yml."])
          Dir.children(".").should be_empty
        end
      end
    end
  end
end

describe "amber setup:agent after a choice" do
  it "adds no entry, while a project without a choice gets its five" do
    within_project do
      Dir.mkdir("src")
      File.write("src/home_garage.cr", "")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should eq([
        "Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha watch src/home_garage.cr)",
        "Bash(crystal-alpha spec)", "Bash(amber setup:agent)",
      ])

      run_command(["--allow", "none"])
      saved_allow_list.should be_empty
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should be_empty
      File.read(".claude/settings.json").should contain("amber-agent-hook")
    end
  end

  it "finishes a choice that was copied from another app" do
    within_project do
      Dir.mkdir("src")
      File.write("src/home_garage.cr", "")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      File.write(Choices::FILE_PATH, %({"allow":["Bash(crystal-alpha spec *)"],"watch_entries_of_setup":["Bash(crystal-alpha watch src/other_app.cr)"]}))
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
    end
  end

  it "keeps a choice through every later setup, and the owner's watch entry too" do
    within_project do
      Dir.mkdir("src")
      Dir.mkdir(".claude")
      File.write("src/home_garage.cr", "")
      File.write(".claude/settings.json", %({"permissions":{"allow":["Bash(crystal-alpha watch src/worker.cr)"]}}))
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should contain("Bash(crystal-alpha watch src/home_garage.cr)")
      run_command(["--allow", "tests,lookup"])
      expected_list = ["Bash(crystal-alpha watch src/worker.cr)", "Bash(amber-lsp lookup *)", "Bash(crystal-alpha spec *)"]
      saved_allow_list.should eq(expected_list)

      AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").execute
      saved_allow_list.should eq(expected_list)
      File.read(".claude/settings.json").should contain("amber-lsp@amber")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should eq(expected_list)
    end
  end

  it "tells the agent how to fill in the choices" do
    AmberCLI::Agent::AgentSetupGuidance.instructions("src/app.cr", "Lookup").should contain("`amber setup:permissions --allow NAMES`")
  end
end
