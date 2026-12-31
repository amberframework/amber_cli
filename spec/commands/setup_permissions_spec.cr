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
private alias FileError = AmberCLI::Agent::AgentSettingsFileError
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

# The choices are in place, and then there is no room for the settings.
private class FilesWithoutRoomForSettings < AmberCLI::Agent::AgentSettingsFiles
  protected def rename_file(staged_file : String, place : String) : Nil
    raise IO::Error.new("no space left") if place.ends_with?("settings.json")
    super
  end
end

# Someone changes the project while the save waits for the lock.
private class FilesChangedWhileWaiting < AmberCLI::Agent::AgentSettingsFiles
  property change : Proc(Nil) = -> { }

  protected def take_lock(lock_file : File) : Nil
    change.call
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

private UNFINISHED_SAVE = "Your choices are saved in .amber/agent_permissions.json, but .claude/settings.json cannot be written: no space left. Repair that, then run amber setup:permissions and press Save. The page loads your latest choices."

private def send_save(address : String, body : String) : HTTP::Client::Response
  HTTP::Client.post(address, HTTP::Headers{"Origin" => address.rchop("/secret")}, body)
end

private def send_save_allowing_disconnect(address : String) : Nil
  send_save(address, "allow=tests")
rescue IO::Error
  # The page can close before the browser receives the reply.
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
    it "reads names in any order" do
      Choices.from_names(["tests", "lookup"]).list_of_allowed_rules.should eq(["Bash(amber-lsp lookup *)", "Bash(crystal-alpha spec *)"])
    end

    context "at the boundary with no name, and with all seven" do
      it "allows nothing, and everything" do
        Choices.from_names([] of String).list_of_allowed_rules.should be_empty
        Choices.from_names(["lookup", "watch", "format", "tests", "generate", "migrate", "install"]).list_of_allowed_rules.size.should eq(7)
      end
    end

    context "just past the boundary with an eighth name, unknown or repeated" do
      it "names the seven, or the repeated one" do
        seven_names = ["lookup", "watch", "format", "tests", "generate", "migrate", "install"]
        expect_raises(PermissionsError, "'deploy' #{NAMES_HELP}") { Choices.from_names(seven_names + ["deploy"]) }
        expect_raises(PermissionsError, "'install' comes more than once. Write each name once.") { Choices.from_names(seven_names + ["install"]) }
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
        Choices.load(root).try(&.list_of_allowed_rules).should eq(["Bash(amber-lsp lookup *)", "Bash(minecart install *)"])
      end
    end

    context "at the boundary with an empty list, with seven entries, and without a file" do
      it "reads the list, and returns nil while nobody has chosen" do
        within_project do |root|
          Choices.load(root).should be_nil
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, %({"allow":[]}))
          Choices.load(root).try(&.list_of_allowed_rules).should eq([] of String)
          File.write(Choices::FILE_PATH, Choices.from_option("all").to_json)
          Choices.load(root).try(&.list_of_allowed_rules.size).should eq(7)
        end
      end
    end

    context "just past the boundary with content that is not a choice" do
      it "names the file and the problem" do
        within_project do |root|
          Dir.mkdir(".amber")
          eight_entries = {allow: Choices.from_option("all").list_of_allowed_rules + ["Bash(minecart install *)"]}.to_json
          {
            %({"allow":["Bash(rm *)"]})                     => "#{Choices::FILE_PATH} holds an entry that no switch has: Bash(rm *); remove it and try again.",
            %({"allow":["Bash(amber database migrate *)"]}) => "#{Choices::FILE_PATH} holds an entry that no switch has: Bash(amber database migrate *); remove it and try again.",
            eight_entries                                   => "#{Choices::FILE_PATH} holds Bash(minecart install *) more than once; keep one and try again.",
            %({"allow":[],"deny":[]})                       => "#{Choices::FILE_PATH} cannot be read: Unknown JSON attribute: deny; repair or delete it and try again.",
            %({})                                           => "#{Choices::FILE_PATH} cannot be read: Missing JSON attribute: allow; repair or delete it and try again.",
            %({"allow":null})                               => "#{Choices::FILE_PATH} cannot be read: Expected BeginArray but was Null at line 1, column 14; repair or delete it and try again.",
            %({"allow":["Bash)                              => "#{Choices::FILE_PATH} cannot be read: Unterminated string at line 1, column 16; repair or delete it and try again.",
            ""                                              => "#{Choices::FILE_PATH} cannot be read: Expected BeginObject but was EOF at line 1, column 1; repair or delete it and try again.",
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

  describe "#list_of_allowed_rules" do
    it "returns the chosen rules" do
      Choices.from_names(["tests"]).list_of_allowed_rules.should eq(["Bash(crystal-alpha spec *)"])
    end

    context "at the boundary with the database switch" do
      it "holds the exact command" do
        Choices.from_names(["migrate"]).list_of_allowed_rules.should eq(["Bash(amber database migrate)"])
      end
    end

    context "just past the boundary with every switch on" do
      it "has no entry for the other database commands" do
        rules = Choices.from_option("all").list_of_allowed_rules
        rules.count(&.includes?("database")).should eq(1)
        rules.should_not contain("Bash(amber database migrate status)")
        rules.should_not contain("Bash(amber database migrate *)")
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

describe AmberCLI::Agent::ClaudePermissions do
  describe "#list_of_allowed_rules" do
    it "returns the entries in their order" do
      AmberCLI::Agent::ClaudePermissions.from_json(%({"allow":["Write","Read"]})).list_of_allowed_rules.should eq(["Write", "Read"])
    end

    context "at the boundary with an empty list or without the key" do
      it "is empty" do
        AmberCLI::Agent::ClaudePermissions.from_json(%({"allow":[]})).list_of_allowed_rules.should be_empty
        AmberCLI::Agent::ClaudePermissions.from_json(%({"deny":["Read"]})).list_of_allowed_rules.should be_empty
      end
    end

    context "just past the boundary with null" do
      it "raises instead of taking it for an empty list" do
        expect_raises(JSON::SerializableError, "Expected BeginArray but was Null") { AmberCLI::Agent::ClaudePermissions.from_json(%({"allow":null})).list_of_allowed_rules }
      end
    end
  end

  describe "#list_of_allowed_rules=" do
    it "replaces the entries and keeps the other keys" do
      permissions = AmberCLI::Agent::ClaudePermissions.from_json(%({"allow":["Read"],"deny":["Write"]}))
      permissions.list_of_allowed_rules = ["Edit"]
      JSON.parse(permissions.to_json).should eq(JSON.parse(%({"allow":["Edit"],"deny":["Write"]})))
    end

    context "at the boundary with no entry" do
      it "writes an empty list" do
        permissions = AmberCLI::Agent::ClaudePermissions.new
        permissions.list_of_allowed_rules = [] of String
        permissions.to_json.should eq(%({"allow":[]}))
      end
    end

    context "just past the boundary with an entry that stands twice" do
      it "keeps both and does not judge them" do
        permissions = AmberCLI::Agent::ClaudePermissions.new
        permissions.list_of_allowed_rules = ["Read", "Read"]
        permissions.to_json.should_not eq(%({"allow":["Read"]}))
        permissions.list_of_allowed_rules.size.should eq(2)
      end
    end
  end
end

private def applied_allow_list(settings : String, choices : Choices?) : Array(String)
  JSON.parse(Apply.new(settings, choices).perform)["permissions"]["allow"].as_a.map(&.as_s)
end

describe AmberCLI::Agent::ApplyAgentPermissions do
  describe "#perform" do
    it "replaces the entries of the switches and of setup, and keeps every other one in its order" do
      settings = %({"permissions":{"allow":["Read","Bash(crystal-alpha spec)","Bash(amber setup:agent)","Bash(minecart install *)","Bash(crystal-alpha watch src/a.cr)"],"deny":["Write"]}})
      JSON.parse(Apply.new(settings, Choices.from_names(["tests"])).perform)
        .should eq(JSON.parse(%({"permissions":{"allow":["Read","Bash(amber setup:agent)","Bash(crystal-alpha watch src/a.cr)","Bash(crystal-alpha spec *)"],"deny":["Write"]}})))
    end

    context "at the boundary without settings" do
      it "starts a file" do
        Apply.new("", Choices.from_names(["tests"])).perform
          .should eq(%({\n  "permissions": {\n    "allow": [\n      "Bash(crystal-alpha spec *)"\n    ]\n  }\n}\n))
      end
    end

    context "at the boundary while nobody has chosen" do
      it "adds the three entries of setup that are missing, and removes nothing" do
        setup_rules = ["Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha spec)"]
        applied_allow_list("", nil).should eq(setup_rules)
        applied_allow_list(%({"permissions":{"allow":["Bash(crystal-alpha spec)","Bash(crystal-alpha spec *)","Read"]}}), nil)
          .should eq(["Bash(crystal-alpha spec)", "Bash(crystal-alpha spec *)", "Read", "Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)"])
      end
    end

    context "at the boundary with an entry that a person typed" do
      it "manages it when the text is exactly the one of a switch" do
        typed = %({"permissions":{"allow":["Bash(amber database migrate)","Bash(amber database migrate status)","Bash(amber database migrate *)"]}})
        applied_allow_list(typed, Choices.from_option("none")).should eq(["Bash(amber database migrate status)", "Bash(amber database migrate *)"])
      end
    end

    context "at the boundary with the largest and the smallest numbers" do
      it "writes them back" do
        ["9223372036854775807", "-9223372036854775808", "1.7976931348623157e308", "-1.7976931348623157e308"].each do |number|
          JSON.parse(Apply.new(%({"x":#{number}}), nil).perform)["x"].should eq(JSON.parse(number))
        end
        Apply.new(%({"x":1e2}), nil).perform.should contain(%("x": 100.0))
      end
    end

    context "just past the boundary with a number one step larger or smaller" do
      it "raises instead of changing it" do
        {
          "9223372036854775808" => "Int64", "-9223372036854775809" => "Int64",
          "1.7976931348623159e308" => "Float64", "-1.7976931348623159e308" => "Float64",
        }.each do |number, type|
          expect_raises(JSON::ParseException, %(Invalid #{type}: "#{number}")) { Apply.new(%({"x":#{number}}), nil).perform }
        end
      end
    end

    context "just past the boundary with settings that are cut off" do
      it "raises instead of starting over" do
        expect_raises(JSON::ParseException, "Unterminated string at line 1, column 10") { Apply.new(%({"permiss), Choices.at_first).perform }
      end
    end
  end
end

describe AmberCLI::Agent::SaveAgentPermissions do
  describe "#perform" do
    it "writes the project's file and Claude Code's settings" do
      within_project do |root|
        Save.new(root, Choices.from_names(["tests"])).perform
        File.read(Choices::FILE_PATH).should eq(%({\n  "allow": [\n    "Bash(crystal-alpha spec *)"\n  ]\n}\n))
        saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        [Choices::FILE_PATH, ".claude/settings.json"].each { |path| File.info(path).permissions.value.should eq(0o644) }
        Dir.children(".amber").sort!.should eq(["agent_permissions.json", "agent_settings.lock"])
        Dir.children(".claude").should eq(["settings.json"])
      end
    end

    it "keeps the mode of each file, and a file that belongs to someone else" do
      within_project do |root|
        [".amber", ".claude"].each { |folder| Dir.mkdir(folder) }
        File.write(Choices::FILE_PATH, %({"allow":[]}), perm: 0o600)
        File.write(".claude/settings.json", "{}", perm: 0o640)
        File.write(".claude/settings.json.new", "a draft of the owner")
        Save.new(root, Choices.from_names(["tests"])).perform
        File.info(Choices::FILE_PATH).permissions.value.should eq(0o600)
        File.info(".claude/settings.json").permissions.value.should eq(0o640)
        File.read(".claude/settings.json.new").should eq("a draft of the owner")
      end
    end

    context "at the boundary with nothing switched on" do
      it "takes back what an earlier save allowed" do
        within_project do |root|
          Save.new(root, Choices.from_option("all")).perform
          saved_allow_list.size.should eq(7)
          Save.new(root, Choices.from_option("none")).perform
          saved_allow_list.should be_empty
        end
      end
    end

    context "at the boundary with a second save after one that stopped before its last step" do
      it "lets amber setup:agent finish with the newer choice" do
        within_project do |root|
          expect_raises(AmberCLI::Agent::UnfinishedSaveError, UNFINISHED_SAVE) do
            Save.new(root, Choices.from_names(["tests"]), FilesWithoutRoomForSettings.new(root)).perform
          end
          Save.new(root, Choices.from_option("none")).perform
          Dir.mkdir("src")
          File.write("src/home_garage.cr", "")
          AmberCLI::Commands::SetupAgentCommand.new("setup:agent").parse_and_execute([] of String)
          Choices.load(root).try(&.list_of_allowed_rules).should eq([] of String)
          saved_allow_list.should be_empty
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
            {Choices::FILE_PATH, %({"allow":["Bash(rm *)"]}), "#{Choices::FILE_PATH} holds an entry that no switch has: Bash(rm *); remove it and try again."},
            {".claude/settings.json", "{", ".claude/settings.json cannot be read: Unexpected token: <EOF> at line 1, column 2. Nothing was saved."},
            {".claude/settings.json", %({"permissions":{"allow":null}}), ".claude/settings.json cannot be read: permissions.allow: Expected BeginArray but was Null. Nothing was saved."},
            {".claude/settings.json", %({"permissions":{"allow":false}}), ".claude/settings.json cannot be read: permissions.allow: Expected BeginArray but was Bool at line 1, column 30. Nothing was saved."},
            {".claude/settings.json", %({"permissions":{"allow":"Read"}}), ".claude/settings.json cannot be read: permissions.allow: Expected BeginArray but was String at line 1, column 31. Nothing was saved."},
            {".claude/settings.json", %({"permissions":{"allow":["Read",1]}}), ".claude/settings.json cannot be read: permissions.allow: Expected String but was Int at line 1, column 34. Nothing was saved."},
          ].each do |path, broken_content, message|
            File.write(Choices::FILE_PATH, choices)
            File.write(".claude/settings.json", settings)
            File.write(path, broken_content)
            contents = [Choices::FILE_PATH, ".claude/settings.json"].map { |file| File.read(file) }
            expect_raises(PermissionsError, message) { Save.new(root, Choices.at_first).perform }
            [Choices::FILE_PATH, ".claude/settings.json"].map { |file| File.read(file) }.should eq(contents)
          end
        end
      end
    end

    context "just past the boundary with a place that changes while the save waits" do
      it "refuses it and saves nothing" do
        {
          ".claude"               => ".claude must be an ordinary folder, not a link: put one there and try again. Nothing was saved.",
          ".claude/settings.json" => ".claude/settings.json must be an ordinary file, not a link and without a second hard link: put one there and try again. Nothing was saved.",
        }.each do |path, message|
          within_project do |root|
            Dir.mkdir("shared")
            files = FilesChangedWhileWaiting.new(root)
            files.change = -> do
              Dir.mkdir(".claude") if path.includes?('/')
              File.symlink(File.join(root, "shared"), path)
            end
            expect_raises(PermissionsError, message) { Save.new(root, Choices.at_first, files).perform }
            Dir.children("shared").should be_empty
            Dir.children(".amber").should eq(["agent_settings.lock"])
          end
        end
      end
    end
  end
end

describe AmberCLI::Agent::AgentSettingsFiles do
  describe "#check_output_paths" do
    it "accepts a separate file and leaves its content alone" do
      within_project do |root|
        Save.new(root, Choices.from_names(["tests"])).perform
        File.write("AGENTS.md", "Mine")
        Files.new(root).check_output_paths(["AGENTS.md"]).should be_nil
        File.read("AGENTS.md").should eq("Mine")
      end
    end

    context "at the boundary with a missing output and two names for one guide" do
      it "accepts the guides and leaves the missing output absent" do
        within_project do |root|
          File.write("AGENTS.md", "Mine")
          File.symlink("AGENTS.md", "CLAUDE.md")
          Files.new(root).check_output_paths([".codex/hooks.json", "AGENTS.md", "CLAUDE.md"]).should be_nil
          File.exists?(".codex").should be_false
        end
      end
    end

    context "just past the boundary with a guide that reaches settings through a linked folder" do
      it "names both paths even when an earlier output is absent" do
        within_project do |root|
          Save.new(root, Choices.from_names(["tests"])).perform
          File.symlink(".claude", "shared")
          File.symlink("shared/settings.json", "CLAUDE.md")
          problem = expect_raises(FileError) { Files.new(root).check_output_paths(["AGENTS.md", "CLAUDE.md"]) }
          problem.message.should eq("CLAUDE.md resolves to .claude/settings.json. Give each file its own path and try again.")
        end
      end
    end
  end

  describe "#check_places" do
    it "accepts ordinary folders and files" do
      within_project do |root|
        Save.new(root, Choices.from_names(["tests"])).perform
        Files.new(root).check_places.should be_nil
      end
    end

    context "at the boundary with nothing there, and with a project reached through a link" do
      it "accepts both" do
        within_project do |root|
          Files.new(root).check_places.should be_nil
          File.symlink(root, "project")
          linked_root = File.join(root, "project")
          Save.new(linked_root, Choices.from_names(["tests"])).perform
          Files.new(linked_root).check_places.should be_nil
          saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    it "refuses a named pipe in place of Claude settings" do
      within_project do |root|
        Dir.mkdir(".claude")
        Process.run("mkfifo", [Files::SETTINGS_PATH]).success?.should be_true

        # Check only the metadata. Opening either end of a FIFO can wait for a peer.
        finished = Channel(Exception?).new(1)
        spawn(name: "check settings pipe") do
          Files.new(root).check_places
          finished.send(nil)
        rescue error : Exception
          finished.send(error)
        end

        refusal = receive_soon(finished).should be_a(FileError)
        refusal.message.should eq(".claude/settings.json must be an ordinary file, not a link and without a second hard link: put one there and try again.")
      end
    end

    context "just past the boundary with a second hard link" do
      it "names the file, and accepts it again once the second one is gone" do
        within_project do |root|
          Save.new(root, Choices.from_names(["tests"])).perform
          File.link(".claude/settings.json", "second.json")
          expect_raises(FileError, ".claude/settings.json must be an ordinary file, not a link and without a second hard link: put one there and try again.") { Files.new(root).check_places }
          File.delete("second.json")
          Files.new(root).check_places.should be_nil
        end
      end
    end
  end

  describe "#check_writable" do
    it "accepts a file that this person may change" do
      within_project { |root| Files.new(root).check_writable(["shard.yml"]).should be_nil }
    end

    context "at the boundary with no path, and with two folders that are not there yet" do
      it "accepts both and makes nothing" do
        within_project do |root|
          Files.new(root).check_writable([] of String).should be_nil
          Files.new(root).check_writable(["new/deep/file.json"]).should be_nil
          Dir.children(root).should eq(["shard.yml"])
        end
      end
    end

    context "just past the boundary" do
      it "names the file and the reason" do
        within_project do |root|
          ["folder", "fixed"].each { |folder| Dir.mkdir(folder) }
          File.write("read_only.json", "{}", perm: 0o400)
          File.symlink("missing.json", "lost.json")
          File.symlink("missing", "lost")
          File.chmod("fixed", 0o555)
          {
            "read_only.json"   => "it is not a file that you may change.",
            "folder"           => "it is not a file that you may change.",
            "lost.json"        => "it is not a file that you may change.",
            "fixed/a.json"     => "#{File.join(root, "fixed")} is not a folder that you may change.",
            "fixed/new/a.json" => "#{File.join(root, "fixed")} is not a folder that you may change.",
            "shard.yml/a.json" => "#{File.join(root, "shard.yml")} is not a folder that you may change.",
            "lost/a.json"      => "#{File.join(root, "lost")} is not a folder that you may change.",
          }.each do |path, reason|
            expect_raises(FileError, "#{path} cannot be written: #{reason}") { Files.new(root).check_writable(["shard.yml", path]) }
          end
          File.chmod("fixed", 0o755)
        end
      end
    end
  end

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
      it "frees the lock, or names the reason and makes nothing" do
        within_project do |root|
          expect_raises(KeyError, "broken") { Files.new(root).lock { raise KeyError.new("broken") } }
          File.open(Files::LOCK_PATH, &.flock_exclusive(blocking: false))
          File.delete(Files::LOCK_PATH)
          File.chmod(".amber", 0o555)
          expect_raises(FileError, ".amber/agent_settings.lock cannot be written: Permission denied.") { Files.new(root).lock { } }
          File.chmod(".amber", 0o755)
          Dir.delete(".amber")
          Dir.mkdir("shared")
          File.symlink("shared", ".amber")
          expect_raises(FileError, ".amber must be an ordinary folder, not a link: put one there and try again.") { Files.new(root).lock { } }
          Dir.children("shared").should be_empty
        end
      end
    end
  end

  describe "#merge" do
    it "returns the text and the new one, and writes nothing" do
      within_project do |root|
        Files.new(root).merge("shard.yml") { |text| text + "version: 1.0.0\n" }.should eq({"name: home_garage\n", "name: home_garage\nversion: 1.0.0\n"})
        File.read("shard.yml").should eq("name: home_garage\n")
      end
    end

    context "at the boundary without the file" do
      it "yields an empty text" do
        within_project { |root| Files.new(root).merge(".claude/settings.json", &.upcase).should eq({"", ""}) }
      end
    end

    context "just past the boundary with a folder in its place, or JSON that is broken" do
      it "names the file and the reason" do
        within_project do |root|
          Dir.mkdir_p(".claude/settings.json")
          expect_raises(FileError, ".claude/settings.json cannot be read: it must resolve to a regular file.") { Files.new(root).merge(".claude/settings.json", &.itself) }
          expect_raises(FileError, "shard.yml cannot be read: Unexpected char 'a' at line 1, column 2.") { Files.new(root).merge("shard.yml") { |text| JSON.parse(text).to_json } }
        end
      end
    end
  end

  describe "#stage" do
    it "changes no file, and nothing is left when the work ends there" do
      within_project do |root|
        files = Files.new(root)
        files.lock do
          files.stage("shard.yml", "new text")
          Dir.children(root).size.should eq(3)
          File.read("shard.yml").should eq("name: home_garage\n")
        end
        Dir.children(root).sort!.should eq([".amber", "shard.yml"])
      end
    end

    context "at the boundary with an empty text for a file and a folder that are not there" do
      it "makes the folder and an empty file" do
        within_project do |root|
          files = Files.new(root)
          files.lock { files.stage("new/empty.txt", ""); files.put_in_place("new/empty.txt") }
          File.read("new/empty.txt").should be_empty
          Dir.children("new").should eq(["empty.txt"])
        end
      end
    end

    context "just past the boundary with a second path that is read-only" do
      it "names it and removes what it started" do
        within_project do |root|
          File.write("fixed.json", "{}", perm: 0o400)
          files = Files.new(root)
          expect_raises(FileError, "fixed.json cannot be written: it is not a file that you may change.") do
            files.lock { files.stage("shard.yml", ""); files.stage("fixed.json", "") }
          end
          Dir.children(root).sort!.should eq([".amber", "fixed.json", "shard.yml"])
        end
      end
    end
  end

  describe "#put_in_place" do
    it "puts the staged text in place" do
      within_project do |root|
        files = Files.new(root)
        files.lock { files.stage(".claude/settings.json", "{}"); files.put_in_place(".claude/settings.json") }
        File.read(".claude/settings.json").should eq("{}")
        Dir.children(".claude").should eq(["settings.json"])
      end
    end

    context "at the boundary with two staged files" do
      it "moves only the one that is named" do
        within_project do |root|
          files = Files.new(root)
          files.lock do
            files.stage("done.txt", "new")
            files.stage("left.txt", "new")
            files.put_in_place("done.txt")
          end
          File.read("done.txt").should eq("new")
          Dir.children(root).sort!.should eq([".amber", "done.txt", "shard.yml"])
        end
      end
    end

    context "just past the boundary with a file that is not staged" do
      it "raises and changes nothing, also for one of an earlier lock" do
        within_project do |root|
          files = Files.new(root)
          files.lock { files.stage("shard.yml", "") }
          expect_raises(KeyError, %(Missing hash key: "shard.yml")) { files.put_in_place("shard.yml") }
          File.read("shard.yml").should eq("name: home_garage\n")
        end
      end

      it "moves a staged file once" do
        within_project do |root|
          files = Files.new(root)
          files.lock do
            files.stage("done.txt", "new")
            files.put_in_place("done.txt")
            expect_raises(KeyError, %(Missing hash key: "done.txt")) { files.put_in_place("done.txt") }
          end
        end
      end
    end
  end

  describe "#list_of_changed_paths" do
    it "names the files whose text differs" do
      within_project do |root|
        Files.new(root).list_of_changed_paths({"shard.yml" => "name: other\n", "absent.txt" => "new"}).should eq(["shard.yml", "absent.txt"])
      end
    end

    context "at the boundary with the same text" do
      it "leaves the file out" do
        within_project { |root| Files.new(root).list_of_changed_paths({"shard.yml" => "name: home_garage\n"}).should be_empty }
      end
    end

    context "just past the boundary with a file that nobody may read" do
      it "names it and the reason" do
        within_project do |root|
          File.chmod("shard.yml", 0o000)
          expect_raises(FileError, "shard.yml cannot be read: Permission denied.") { Files.new(root).list_of_changed_paths({"shard.yml" => ""}) }
        end
      end
    end
  end

  describe "#write_changed_texts" do
    it "writes the files that differ and names them" do
      within_project do |root|
        Files.new(root).write_changed_texts({"shard.yml" => "name: home_garage\n", "new/deep.txt" => "new"}).should eq(["new/deep.txt"])
        File.read("new/deep.txt").should eq("new")
      end
    end

    context "at the boundary with nothing to write" do
      it "leaves a read-only file alone" do
        within_project do |root|
          File.chmod("shard.yml", 0o400)
          Files.new(root).write_changed_texts({"shard.yml" => "name: home_garage\n"}).should be_empty
        end
      end
    end

    context "just past the boundary with a file that nobody may write" do
      it "names it and the reason" do
        within_project do |root|
          File.chmod("shard.yml", 0o400)
          expect_raises(FileError, "shard.yml cannot be written: Permission denied.") { Files.new(root).write_changed_texts({"shard.yml" => ""}) }
          File.read("shard.yml").should eq("name: home_garage\n")
        end
      end
    end
  end
end

describe AmberCLI::Agent::InstallAgentSettings do
  describe "#check" do
    it "accepts a new project and writes nothing" do
      within_project do |root|
        AmberCLI::Agent::InstallAgentSettings.new(root).check.should be_nil
        Dir.children(root).should eq(["shard.yml"])
      end
    end

    context "at the boundary with read-only settings that need no change" do
      it "accepts them" do
        within_project do |root|
          AmberCLI::Agent::InstallAgentSettings.new(root).perform
          File.chmod(".claude/settings.json", 0o400)
          AmberCLI::Agent::InstallAgentSettings.new(root).check.should be_nil
        end
      end
    end

    context "just past the boundary with read-only settings that need one" do
      it "names the file" do
        within_project do |root|
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", "{}", perm: 0o400)
          expect_raises(FileError, ".claude/settings.json cannot be written: it is not a file that you may change.") { AmberCLI::Agent::InstallAgentSettings.new(root).check }
        end
      end
    end

    context "just past the boundary with a read-only lock file while the settings need no change" do
      it "names the lock file" do
        within_project do |root|
          AmberCLI::Agent::InstallAgentSettings.new(root).perform
          File.chmod(Files::LOCK_PATH, 0o400)
          expect_raises(FileError, ".amber/agent_settings.lock cannot be written: it is not a file that you may change.") { AmberCLI::Agent::InstallAgentSettings.new(root).check }
        end
      end
    end
  end

  describe "#perform" do
    it "adds the hooks and three entries while nobody has chosen, and makes no choices file" do
      within_project do |root|
        AmberCLI::Agent::InstallAgentSettings.new(root).perform.should be_true
        saved_allow_list.should eq(["Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha spec)"])
        File.read(".claude/settings.json").should contain("amber-agent-hook")
        File.exists?(Choices::FILE_PATH).should be_false
      end
    end

    context "at the boundary with nothing left to change" do
      it "returns false and leaves the very same file in place" do
        within_project do |root|
          AmberCLI::Agent::InstallAgentSettings.new(root).perform
          file_before = File.info(".claude/settings.json")
          AmberCLI::Agent::InstallAgentSettings.new(root).perform.should be_false
          File.info(".claude/settings.json").same_file?(file_before).should be_true
        end
      end
    end

    context "at the boundary with a saved choice" do
      it "brings the settings in line with it and leaves its file alone" do
        within_project do |root|
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, %({"allow":["Bash(minecart install *)"]}))
          AmberCLI::Agent::InstallAgentSettings.new(root).perform.should be_true
          File.read(Choices::FILE_PATH).should eq(%({"allow":["Bash(minecart install *)"]}))
          saved_allow_list.should eq(["Bash(minecart install *)"])
        end
      end
    end

    context "just past the boundary with a choices file that cannot be read" do
      it "names it and changes nothing" do
        within_project do |root|
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, "[")
          expect_raises(PermissionsError, "#{Choices::FILE_PATH} cannot be read: ") { AmberCLI::Agent::InstallAgentSettings.new(root).perform }
          File.exists?(".claude/settings.json").should be_false
        end
      end
    end
  end
end

describe AmberCLI::Agent::InstallClaudeAmberLSPPlugin do
  describe "#check" do
    it "accepts a new project and writes nothing" do
      within_project do |root|
        AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.check.should be_nil
        Dir.children(root).should eq(["shard.yml"])
      end
    end

    context "at the boundary with read-only files that need no change" do
      it "accepts them" do
        within_project do
          AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform.each { |path| File.chmod(path, 0o400) }
          AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.check.should be_nil
        end
      end
    end

    context "just past the boundary with a read-only file that needs one" do
      it "names the file" do
        within_project do
          AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform.each do |path|
            text = File.read(path)
            File.write(path, "{}")
            File.chmod(path, 0o400)
            expect_raises(FileError, "#{path} cannot be written: it is not a file that you may change.") { AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.check }
            File.chmod(path, 0o644)
            File.write(path, text)
          end
        end
      end
    end

    context "just past the boundary with a read-only lock file while the settings need no change" do
      it "names the lock file" do
        within_project do
          AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform
          File.chmod(Files::LOCK_PATH, 0o400)
          expect_raises(FileError, ".amber/agent_settings.lock cannot be written: it is not a file that you may change.") { AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.check }
        end
      end
    end
  end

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
          expect_raises(PermissionsError, ".claude/settings.json cannot be written: it is not a file that you may change.") { AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform }
          File.read(".claude/settings.json").should eq("{}")
        end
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
      it "reports a posted choice with invalid UTF-8 using the replacement character" do
        answer = page.answer(post("allow=%FF"), HOST)
        answer.message.valid_encoding?.should be_true
        answer.should eq(PageAnswer.new(:bad_request, "'\uFFFD' #{NAMES_HELP}"))
      end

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
          HTTP::Request.new("HEAD", "/secret", HTTP::Headers{"Host" => HOST}) => PageAnswer.new(:method_not_allowed, "This page only opens and saves."),
          post("allow=tests&".ljust(1025, '&')) => PageAnswer.new(:payload_too_large, "The page sent more than 1024 bytes."),
          cut_off => PageAnswer.new(:bad_request, "The choices did not arrive in full."),
          without_a_size => PageAnswer.new(:bad_request, "The choices did not arrive in full."),
          post("deny=tests") => PageAnswer.new(:bad_request, "The page sent an unknown field."),
          post("allow=tests&allow=tests") => PageAnswer.new(:bad_request, "'tests' comes more than once. Write each name once."),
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
      html.should contain(%(data-rule="Bash(crystal-alpha spec *)"))
      html.should contain(%(data-all="on">Turn all seven on</button>))
      html.should contain(%(data-all="off">Turn all seven off</button>))
      html.should contain("Save manages these exact entries in <code>.claude/settings.json</code>, and the three that <code>amber setup:agent</code> adds there, even when a person typed them.")
    end

    it "names the command that brings a copied file into the next app" do
      html = String.build { |io| page.render(PageAnswer.new(:ok, choices: Choices.at_first), io) }
      html.should contain("copy this file into it and run <code>amber setup:agent</code> there.")
      AmberCLI::Commands::SetupPermissionsCommand.new("setup:permissions").help_description.should contain("app and run amber setup:agent there.")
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
          # This client keeps its connection unless the page ends it.
          opened = HTTP::Client.new(URI.parse(address), &.get("/secret"))
          opened.status_code.should eq(200)
          opened.headers["Connection"].should eq("close")
          opened.headers["Content-Type"].should eq("text/html; charset=utf-8")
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
        choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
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
          Choices.load(root).try(&.list_of_allowed_rules).should eq(saved_allow_list)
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
            spawn(name: "save during timeout") { send_save_allowing_disconnect(address) }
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
            spawn(name: "save before disconnect") { send_save_allowing_disconnect(address) }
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
            Choices.load(root).try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
            File.exists?(".claude/settings.json").should be_false
            page.has_room = true
            send_save(address, "allow=tests").status_code.should eq(200)
          end
          choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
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
          "Saved in .amber/agent_permissions.json and .claude/settings.json. The switches are now:",
          "  off  lookup    amber-lsp lookup *",
          "  off  watch     crystal-alpha watch *",
          "  off  format    crystal-alpha tool format *",
          "  on   tests     crystal-alpha spec *",
          "  off  generate  amber generate *",
          "  off  migrate   amber database migrate",
          "  off  install   minecart install *",
        ])
      end
    end

    it "shows what the page starts with, and what was chosen" do
      within_project do
        first_list = run_command(["--list"]).list_of_messages
        first_list.first.should eq("Nothing is chosen yet. The page starts with:")
        first_list.count(&.starts_with?("  on ")).should eq(4)
        Dir.children(".").should eq(["shard.yml"])
        run_command(["--allow", "none"])
        second_list = run_command(["--list"]).list_of_messages
        second_list.first.should eq("Chosen for this project:")
        second_list.count(&.starts_with?("  on ")).should eq(0)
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
          run_command(["--allow", "tests"]).list_of_messages.first.should eq("Saved in .amber/agent_permissions.json and .claude/settings.json. The switches are now:")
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
        failed_messages(arguments).should eq(["Error: .amber/agent_permissions.json holds an entry that no switch has: Bash(unknown *); remove it and try again."])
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

    it "ends with status 1 and the read error when shard.yml is unreadable" do
      within_project do
        path = File.join(Dir.current, "shard.yml")
        File.chmod(path, 0o000)
        read_error = expect_raises(File::AccessDeniedError) { File.read(path) }
        failed_messages(["--list"]).should eq(["Error: shard.yml cannot be read: #{read_error.message}"])
        File.chmod(path, 0o644)
        File.read(path).should eq("name: home_garage\n")
        Dir.children(".").should eq(["shard.yml"])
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
          failed_messages([] of String, 20.milliseconds).last.should eq("Error: Nobody pressed Save within 0 minutes. Nothing was saved.")
          failed_messages(["tests"]).should eq(["Error: Unknown argument tests. Write names after --allow, such as --allow lookup,tests."])
          failed_messages(["--allow", "deploy"]).should eq(["Error: 'deploy' #{NAMES_HELP}"])
          File.write("shard.yml", "name: [")
          failed_messages(["--list"]).first.should start_with("Error: shard.yml cannot be read: ")
          File.delete("shard.yml")
          failed_messages(["--list"]).should eq(["Error: Run amber setup:permissions in the folder of your project, the one with shard.yml."])
          failed_messages(["--list", "--allow", "tests"]).should eq(["Error: Use --allow to save or --list to look, not both."])
          Dir.children(".").should be_empty
        end
      end
    end
  end
end

describe "amber setup:agent after a choice" do
  it "adds no entry, while a project without a choice gets its three" do
    within_project do
      Dir.mkdir("src")
      File.write("src/home_garage.cr", "")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should eq(["Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha spec)"])

      run_command(["--allow", "none"])
      saved_allow_list.should be_empty
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should be_empty
      File.read(".claude/settings.json").should contain("amber-agent-hook")
    end
  end

  it "finishes a choice that was copied from another app, and keeps the owner's entries" do
    within_project do
      ["src", ".amber", ".claude"].each { |folder| Dir.mkdir(folder) }
      File.write("src/home_garage.cr", "")
      File.write(".claude/settings.json", %({"permissions":{"allow":["Bash(crystal-alpha watch src/other_app.cr)","Bash(crystal-alpha spec)"]}}))
      File.write(Choices::FILE_PATH, %({"allow":["Bash(crystal-alpha spec *)"]}))
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should eq(["Bash(crystal-alpha watch src/other_app.cr)", "Bash(crystal-alpha spec *)"])
    end
  end

  it "keeps a choice through every later setup" do
    within_project do
      Dir.mkdir("src")
      File.write("src/home_garage.cr", "")
      run_command(["--allow", "tests,lookup"])
      expected_list = ["Bash(amber-lsp lookup *)", "Bash(crystal-alpha spec *)"]
      2.times do
        AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").execute
        AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
        saved_allow_list.should eq(expected_list)
      end
      File.read(".claude/settings.json").should contain("amber-lsp@amber")
    end
  end

  it "tells the agent how to fill in the choices" do
    AmberCLI::Agent::AgentSetupGuidance.instructions("src/app.cr", "Lookup").should contain("`amber setup:permissions --allow NAMES`")
  end
end
