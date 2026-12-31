require "../amber_cli_spec"
require "../../src/amber_cli/commands/setup_agent_command"
require "../../src/amber_cli/commands/setup_permissions_command"

private class StoppedWithStatusOne < Exception
end

# Keeps what a command says, and raises where the program would end.
private module RecordRefusal
  getter list_of_problems : Array(String) = [] of String

  def info(message : String)
  end

  def success(message : String)
  end

  def warning(message : String)
  end

  def error(message : String)
    list_of_problems << message
  end

  def exit!(message : String = "", error : Bool = false)
    raise StoppedWithStatusOne.new(error ? "status 1" : "status 0")
  end
end

private class RefusingSetupAgent < AmberCLI::Commands::SetupAgentCommand
  include RecordRefusal
end

private class RefusingSetupLSP < AmberCLI::Commands::SetupLSPCommand
  include RecordRefusal
end

private class RefusingSetupPermissions < AmberCLI::Commands::SetupPermissionsCommand
  include RecordRefusal

  protected def stop_with_failure : Nil
    exit!(error: true)
  end

  protected def open_in_browser(address : String) : Nil
    raise "the page opened"
  end
end

# The commands as a person types them.
private COMMANDS = ["setup:agent", "setup:lsp", "setup:permissions", "setup:permissions --list", "setup:permissions --allow tests"]

# Runs *command_line* and returns the one sentence it ends with.
private def refusal_of(command_line : String) : String
  arguments = command_line.split
  command_name = arguments.shift
  list_of_problems = case command_name
                     when "setup:agent" then problems_of(RefusingSetupAgent.new(command_name), arguments)
                     when "setup:lsp"   then problems_of(RefusingSetupLSP.new(command_name), arguments)
                     else                    problems_of(RefusingSetupPermissions.new(command_name), arguments)
                     end
  list_of_problems.size.should eq(1)
  list_of_problems.first
end

private def problems_of(command, arguments : Array(String)) : Array(String)
  expect_raises(StoppedWithStatusOne, "status 1") { command.parse_and_execute(arguments) }
  command.list_of_problems
end

# Describes everything below *folder*: each path with its mode, and its text or target.
private def everything_in(folder : String) : Array(String)
  Dir.children(folder).sort!.flat_map do |child|
    path = File.join(folder, child)
    entry_info = File.info(path, follow_symlinks: false)
    if entry_info.symlink?
      ["#{path} -> #{File.readlink(path)}"]
    elsif entry_info.directory?
      ["#{path} #{entry_info.permissions.value}"] + everything_in(path)
    elsif entry_info.type.pipe?
      ["#{path} #{entry_info.permissions.value} pipe"]
    else
      ["#{path} #{entry_info.permissions.value} #{File.read(path)}"]
    end
  end
end

# Yields inside a project that every command accepts: an Amber app or a plain one.
private def within_ready_project(is_amber_app : Bool = false, &)
  SpecHelper.within_temp_directory do
    ["src", ".amber", ".claude", "elsewhere"].each { |folder| Dir.mkdir(folder) }
    File.write("shard.yml", "name: home_garage\n#{"dependencies:\n  amber: {}\n" if is_amber_app}")
    File.write("src/home_garage.cr", "")
    File.write(".amber/agent_permissions.json", %({"allow":[]}))
    File.write(".amber/agent_settings.lock", "")
    File.write(".claude/settings.json", %({"model":"opus"}))
    yield Dir.current
  end
end

private def move_away(path : String) : Nil
  File.rename(path, "elsewhere/moved")
end

# What can stand in a place instead of an ordinary folder or file.
private WRONG_FOLDERS = {
  "a link to a folder"         => ->(path : String) { move_away(path); File.symlink("elsewhere/moved", path) },
  "a link that leads nowhere"  => ->(path : String) { move_away(path); File.symlink("elsewhere/missing", path) },
  "a file instead of a folder" => ->(path : String) { move_away(path); File.write(path, "") },
}
private WRONG_FILES = {
  "a link to a file"           => ->(path : String) { move_away(path); File.symlink("../elsewhere/moved", path) },
  "a link to a missing file"   => ->(path : String) { move_away(path); File.symlink("../elsewhere/missing", path) },
  "a link to itself"           => ->(path : String) { move_away(path); File.symlink(File.basename(path), path) },
  "a second hard link"         => ->(path : String) { File.link(path, "elsewhere/second") },
  "a folder instead of a file" => ->(path : String) { move_away(path); Dir.mkdir(path) },
}

describe "the commands that write what an agent may do" do
  it "refuse each wrong place before anything is written or a page opens" do
    cases = 0_u8
    list_of_places = [".amber", ".claude"].flat_map { |path| WRONG_FOLDERS.values.map { |spoil| {path, spoil, "#{path} must be an ordinary folder, not a link: put one there and try again."} } }
    list_of_places += [".amber/agent_permissions.json", ".claude/settings.json", ".amber/agent_settings.lock"].flat_map do |path|
      WRONG_FILES.values.map { |spoil| {path, spoil, "#{path} must be an ordinary file, not a link and without a second hard link: put one there and try again."} }
    end

    list_of_places.each do |path, spoil, message|
      COMMANDS.each do |command_line|
        within_ready_project(is_amber_app: true) do
          spoil.call(path)
          everything_before = everything_in(".")
          refusal_of(command_line).should eq(message)
          everything_in(".").should eq(everything_before)
        end
        cases += 1
      end
    end

    # Two folders with three wrong things each and three files with five, against five commands.
    cases.should eq(105_u8)
    puts "\n#{cases} wrong places refused with nothing changed"
  end

  it "work in a project that is reached through a link, and with ordinary places" do
    within_ready_project do |root|
      File.symlink(root, "elsewhere/project")
      Dir.cd("elsewhere/project") do
        AmberCLI::Commands::SetupPermissionsCommand.new("setup:permissions").parse_and_execute(["--allow", "tests"])
        AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
        AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").execute
      end
      JSON.parse(File.read(".claude/settings.json"))["permissions"]["allow"].should eq(JSON.parse(%(["Bash(crystal-alpha spec *)"])))
    end
  end
end

private FILES_OF_LSP   = [".claude/settings.json", ".amber/claude-marketplace/.claude-plugin/marketplace.json", ".amber/claude-marketplace/amber-lsp/.claude-plugin/plugin.json", ".amber/claude-marketplace/amber-lsp/.lsp.json", ".amber-lsp.yml"]
private FILES_OF_AGENT = [".codex/hooks.json", ".amber/amber-agent-hook", ".amber/agent_setup.json", "CLAUDE.md", "AGENTS.md"]

private def make_file(path : String, content : String, mode : UInt16 = 0o644_u16) : Nil
  Dir.mkdir_p(File.dirname(path))
  File.write(path, content)
  File.chmod(path, mode)
end

describe "setup output paths" do
  it "refuses Codex hooks linked to Claude settings before restoring a switched-off permission" do
    within_ready_project do
      File.write(".claude/settings.json", %({"permissions":{"allow":["Bash(minecart install *)","Read"]}}))
      Dir.mkdir(".codex")
      File.symlink("../.claude/settings.json", ".codex/hooks.json")
      everything_before = everything_in(".")
      refusal_of("setup:agent").should eq(".codex/hooks.json resolves to .claude/settings.json. Give each file its own path and try again.")
      everything_in(".").should eq(everything_before)
    end
  end

  it "tells linked from separate Codex hooks while another command keeps replacing Claude settings" do
    within_ready_project do
      Dir.mkdir(".codex")
      File.write("elsewhere/separate.json", "{}")
      {"../.claude/settings.json" => true, "../elsewhere/separate.json" => false}.each do |target, is_refused|
        File.delete?(".codex/hooks.json")
        File.symlink(target, ".codex/hooks.json")
        # A rename puts each new file in place, as `setup:lsp` does it.
        replacing = Process.new("sh", ["-c", "while cp .claude/settings.json .claude/next && mv -f .claude/next .claude/settings.json; do echo; done"], output: Process::Redirect::Pipe)
        list_of_answers = Set(String?).new
        begin
          # The first line says that a replacement has happened.
          replacing.output.gets
          spawn { replacing.output.skip_to_end }
          started_at = Time.instant
          while Time.instant - started_at < 2.seconds
            problem = begin
              AmberCLI::Agent::AgentSettingsFiles.new(Dir.current).check_output_paths([".codex/hooks.json"])
            rescue ex : AmberCLI::Agent::AgentSettingsFileError
              ex.message
            end
            list_of_answers << problem
            Fiber.yield
          end
          replacing.terminated?.should be_false
          list_of_answers.should eq(Set{is_refused ? ".codex/hooks.json resolves to .claude/settings.json. Give each file its own path and try again." : nil})
        ensure
          replacing.terminate unless replacing.terminated?
          replacing.wait
        end
      end
    end
  end

  it "keeps only Read in Claude settings and merges the separate hooks and guides" do
    within_ready_project do
      File.write(".claude/settings.json", %({"permissions":{"allow":["Bash(minecart install *)","Read"]}}))
      make_file(".codex/hooks.json", %({"permissions":{"allow":["Write"]}}))
      File.write("CLAUDE.md", "Claude notes")
      File.write("AGENTS.md", "Codex notes")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").parse_and_execute([] of String)
      claude = AmberCLI::Agent::HookSettings.from_json(File.read(".claude/settings.json"))
      codex = AmberCLI::Agent::HookSettings.from_json(File.read(".codex/hooks.json"))
      claude.permissions.try(&.list_of_allowed_rules).should eq(["Read"])
      codex.permissions.try(&.list_of_allowed_rules).should eq(["Write"])
      File.read(".claude/settings.json").should_not contain("apply_patch|Bash")
      File.read(".codex/hooks.json").should contain("apply_patch|Bash")
      File.read(".amber/agent_permissions.json").should eq(%({"allow":[]}))
      {"CLAUDE.md" => "Claude notes", "AGENTS.md" => "Codex notes"}.each do |path, notes|
        File.read(path).should start_with(notes)
        File.read(path).should contain("amber-agent-loop:start")
      end
    end
  end

  it "checks every auxiliary destination against all three managed files before parsing settings" do
    list_of_plugin_files = FILES_OF_LSP - [".claude/settings.json"]
    [{"setup:lsp", true, list_of_plugin_files}, {"setup:agent", true, list_of_plugin_files + FILES_OF_AGENT}, {"setup:agent", false, list_of_plugin_files - [".amber-lsp.yml"] + FILES_OF_AGENT}].each do |command, is_amber_app, list_of_paths|
      list_of_paths.each do |path|
        [".amber/agent_permissions.json", ".claude/settings.json", ".amber/agent_settings.lock"].each do |managed|
          within_ready_project(is_amber_app) do |root|
            File.write(".claude/settings.json", "{")
            Dir.mkdir_p(File.dirname(path))
            File.symlink(File.join(root, managed), "elsewhere/target")
            File.symlink(File.join(root, "elsewhere/target"), path)
            everything_before = everything_in(".")
            refusal_of(command).should eq("#{path} resolves to #{managed}. Give each file its own path and try again.")
            everything_in(".").should eq(everything_before)
          end
        end
      end
    end
  end

  it "refuses a link before its missing settings target can be created" do
    within_ready_project do
      File.delete(".claude/settings.json")
      File.symlink(".claude/settings.json", "AGENTS.md")
      everything_before = everything_in(".")
      refusal_of("setup:agent").should eq("AGENTS.md cannot be written: it is not a file that you may change.")
      everything_in(".").should eq(everything_before)
    end
  end

  it "checks the direct plugin writer before writing any manifest" do
    within_ready_project do |root|
      path = ".amber/claude-marketplace/amber-lsp/.lsp.json"
      Dir.mkdir_p(File.dirname(path))
      File.symlink(File.join(root, ".amber/agent_permissions.json"), path)
      everything_before = everything_in(".")
      expect_raises(AmberCLI::Agent::AgentSettingsFileError, "#{path} resolves to .amber/agent_permissions.json. Give each file its own path and try again.") do
        AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform
      end
      everything_in(".").should eq(everything_before)
    end
  end
end

describe "a setup that finds a file it cannot use" do
  it "names a pipe at each merge input before opening it" do
    [".codex/hooks.json", "CLAUDE.md", "AGENTS.md", ".claude/settings.json"].each do |path|
      within_ready_project do
        Dir.mkdir_p(File.dirname(path))
        File.delete(path) if path == ".claude/settings.json"
        Process.run("mkfifo", [path]).success?.should be_true
        message = if path == ".claude/settings.json"
                    "#{path} must be an ordinary file, not a link and without a second hard link: put one there and try again."
                  else
                    "#{path} cannot be read: it must resolve to a regular file."
                  end
        everything_before = everything_in(".")
        # A blocking open can stop the scheduler too. A separate writer releases
        # a regressed reader at the deadline so the example can report failure.
        writer = Process.new("sh", ["-c", %q(sleep 2; : > "$1"), "writer", path])
        begin
          started_at = Time.instant
          refusal_of("setup:agent").should eq(message)
          (Time.instant - started_at).should be < 2.seconds
          everything_in(".").should eq(everything_before)
        ensure
          writer.terminate unless writer.terminated?
          writer.wait
        end
      end
    end
  end

  it "names it in one sentence, ends with status 1 and leaves every byte" do
    cases = 0_u8
    [{"setup:lsp", true, FILES_OF_LSP}, {"setup:agent", true, FILES_OF_LSP + FILES_OF_AGENT}, {"setup:agent", false, FILES_OF_LSP - [".amber-lsp.yml"] + FILES_OF_AGENT}].each do |command_name, is_amber_app, list_of_files|
      list_of_files.each do |path|
        # An existing .amber-lsp.yml belongs to the person, so setup never changes it.
        list_of_modes = path == ".amber-lsp.yml" ? [] of UInt16 : [0o444_u16, 0o000_u16]
        list_of_modes.each do |mode|
          within_ready_project(is_amber_app) do
            make_file(path, "{}", mode)
            message = "#{path} cannot be #{mode == 0_u16 ? "read: Permission denied." : "written: it is not a file that you may change."}"
            names_before = Dir.glob("**/*", match: File::MatchOptions::DotFiles).sort!
            refusal_of(command_name).should eq(message)
            Dir.glob("**/*", match: File::MatchOptions::DotFiles).sort!.should eq(names_before)
            File.chmod(path, 0o644_u16)
            File.read(path).should eq("{}")
            cases += 1
          end
        end

        next if path == ".claude/settings.json"
        within_ready_project(is_amber_app) do
          Dir.mkdir_p(File.dirname(path))
          File.symlink("missing", path)
          everything_before = everything_in(".")
          refusal_of(command_name).should eq("#{path} cannot be written: it is not a file that you may change.")
          everything_in(".").should eq(everything_before)
          cases += 1
        end
      end
    end

    # Read-only and unreadable: 4, 9 and 9 files. A link that leads nowhere: the same without
    # the settings, which the walk above covers, and with a new .amber-lsp.yml in an Amber app.
    cases.should eq(65_u8)
    puts "\n#{cases} files that a setup cannot use refused with nothing changed"
  end

  it "names the folder that takes no new file" do
    [{".claude", ".claude/settings.json"}, {".amber", ".amber/claude-marketplace/.claude-plugin/marketplace.json"}, {".codex", ".codex/hooks.json"}].each do |folder, path|
      within_ready_project do |root|
        Dir.mkdir_p(folder)
        File.chmod(folder, 0o555)
        everything_before = everything_in(".")
        refusal_of("setup:agent").should eq("#{path} cannot be written: #{File.join(root, folder)} is not a folder that you may change.")
        everything_in(".").should eq(everything_before)
        File.chmod(folder, 0o755)
      end
    end
  end

  it "refuses to save the choices into a read-only .claude folder" do
    within_ready_project do |root|
      File.chmod(".claude", 0o555)
      everything_before = everything_in(".")
      refusal_of("setup:permissions --allow tests").should eq(".claude/settings.json cannot be written: #{File.join(root, ".claude")} is not a folder that you may change. Nothing was saved.")
      everything_in(".").should eq(everything_before)
      File.chmod(".claude", 0o755)
    end
  end

  it "names the file whose text it cannot understand, and the reason" do
    broken_list = ".claude/settings.json cannot be read: permissions.allow: Expected"
    [
      {".claude/settings.json", "{", ".claude/settings.json cannot be read: Unexpected token: <EOF> at line 1, column 2."},
      {".claude/settings.json", %({"x":18446744073709551615}), %(.claude/settings.json cannot be read: x: Invalid Int64: "18446744073709551615" at line 1, column 26.)},
      {".codex/hooks.json", "{", ".codex/hooks.json cannot be read: Unexpected token: <EOF> at line 1, column 2."},
      {".amber/agent_permissions.json", "{}", ".amber/agent_permissions.json cannot be read: Missing JSON attribute: allow; repair or delete it and try again."},
      {".claude/settings.json", %({"permissions":{"allow":null}}), "#{broken_list} BeginArray but was Null."},
      {".claude/settings.json", %({"permissions":{"allow":false}}), "#{broken_list} BeginArray but was Bool at line 1, column 30."},
      {"CLAUDE.md", "Mine\n<!-- amber-agent-loop:start -->", "Incomplete Amber agent loop marker in CLAUDE.md: restore or remove <!-- amber-agent-loop:start --> and <!-- amber-agent-loop:end -->."},
      {"AGENTS.md", "<!-- amber-agent-loop:end -->\n<!-- amber-agent-loop:start -->", "Incomplete Amber agent loop marker in AGENTS.md: restore or remove <!-- amber-agent-loop:start --> and <!-- amber-agent-loop:end -->."},
    ].each do |path, text, message|
      [true, false].each do |is_amber_app|
        within_ready_project(is_amber_app) do
          make_file(path, text)
          everything_before = everything_in(".")
          refusal_of("setup:agent").should eq(message)
          everything_in(".").should eq(everything_before)
        end
      end
    end
  end

  it "refuses a guide with only the end marker before writing anything" do
    within_ready_project do
      File.write("AGENTS.md", "<!-- amber-agent-loop:end -->\n")
      everything_before = everything_in(".")
      refusal_of("setup:agent").should eq("Incomplete Amber agent loop marker in AGENTS.md: restore or remove <!-- amber-agent-loop:start --> and <!-- amber-agent-loop:end -->.")
      everything_in(".").should eq(everything_before)
    end
  end

  it "accepts read-only files that need no change" do
    within_ready_project(is_amber_app: true) do
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      # The plugin and the hooks each write the settings with their own keys last.
      (FILES_OF_LSP + FILES_OF_AGENT - [".claude/settings.json", ".amber/amber-agent-hook"]).each { |path| File.chmod(path, 0o444) }
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      everything_before = everything_in(".")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      everything_in(".").should eq(everything_before)
    end
  end

  it "makes one file of two guides that are the same file" do
    within_ready_project do
      File.write("AGENTS.md", "Mine")
      File.symlink("AGENTS.md", "CLAUDE.md")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      File.read("AGENTS.md").scan("amber-agent-loop:start").size.should eq(1)
      File.symlink?("CLAUDE.md").should be_true
    end
  end
end

describe "a marketplace of a person" do
  it "stays as it was read when it is a GitHub repository without a path" do
    shop = %({"source":{"source":"github","repo":"acme/tools"},"note":"keep"})
    ["setup:lsp", "setup:agent"].each do |command_name|
      within_ready_project do
        File.write(".claude/settings.json", %({"extraKnownMarketplaces":{"shop":#{shop}}}))
        AmberCLI::Core::CommandRegistry.execute_command(command_name, [] of String)
        JSON.parse(File.read(".claude/settings.json"))["extraKnownMarketplaces"]["shop"].should eq(JSON.parse(shop))
      end
    end
  end

  it "is refused by its key when its path is a number" do
    within_ready_project do
      File.write(".claude/settings.json", %({"extraKnownMarketplaces":{"shop":{"source":{"source":"directory","path":7}}}}))
      everything_before = everything_in(".")
      refusal_of("setup:lsp").should start_with(".claude/settings.json cannot be read: extraKnownMarketplaces.source.path: Couldn't parse (String | Nil) from 7 at line 1, column ")
      everything_in(".").should eq(everything_before)
    end
  end
end

describe AmberCLI::Commands::SetupLSPCommand do
  describe "#check" do
    it "accepts a project and writes nothing" do
      within_ready_project do
        everything_before = everything_in(".")
        AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").check
        everything_in(".").should eq(everything_before)
      end
    end

    context "at the boundary with a read-only configuration of the person" do
      it "accepts it, because setup leaves it alone" do
        within_ready_project do
          File.write(".amber-lsp.yml", "", perm: 0o400)
          AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").check.should be_nil
        end
      end
    end

    context "just past the boundary with no configuration in a folder that takes no new file" do
      it "names the folder and changes nothing" do
        within_ready_project do |root|
          File.chmod(root, 0o555)
          everything_before = everything_in(".")
          expect_raises(AmberCLI::Agent::AgentSettingsFileError, ".amber-lsp.yml cannot be written: #{root} is not a folder that you may change.") { AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").check }
          everything_in(".").should eq(everything_before)
        ensure
          File.chmod(root, 0o755) if root
        end
      end
    end

    context "just past the boundary with a configuration that leads nowhere" do
      it "names it" do
        within_ready_project do
          File.symlink("missing", ".amber-lsp.yml")
          expect_raises(AmberCLI::Agent::AgentSettingsFileError, ".amber-lsp.yml cannot be written: it is not a file that you may change.") { AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").check }
        end
      end
    end
  end
end
