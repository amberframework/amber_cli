require "../amber_cli_spec"
require "../../src/amber_cli/agent/agent_permissions_page"

# The seven switches as the page promises them, written out here on purpose:
# a changed name or command in the program has to change here too.
SWITCHES_AS_PROMISED = {
  "lookup"   => "Bash(amber-lsp lookup *)",
  "watch"    => "Bash(crystal-alpha watch *)",
  "format"   => "Bash(crystal-alpha tool format *)",
  "tests"    => "Bash(crystal-alpha spec *)",
  "generate" => "Bash(amber generate *)",
  "migrate"  => "Bash(amber database migrate *)",
  "install"  => "Bash(minecart install *)",
}

# The owner's entries stand close to those of the switches.
ENTRIES_OF_THE_OWNER = [
  "Read", "Bash(crystal-alpha *)", "Bash(crystal-alpha spec spec/a_spec.cr)", "Bash(crystal-alpha watch src/a.cr --run)",
  "Bash(amber setup:agent *)", "Bash(minecart install)", "Bash(crystal-alpha watch src/worker.cr)", "Bash(crystal-alpha watch src/worker+dev.cr)",
]

MAIN_FILE = "src/home_garage.cr"

# `amber setup:agent` writes these five today.
ENTRIES_OF_SETUP_AGENT = [
  "Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha watch src/home_garage.cr)",
  "Bash(crystal-alpha spec)", "Bash(amber setup:agent)",
]

private def names_in_state(state : UInt8) : Array(String)
  SWITCHES_AS_PROMISED.keys.each_with_index.select { |_, position| state.bit(position) == 1 }.map(&.first).to_a
end

private def choices_in_state(state : UInt8) : AmberCLI::Agent::AgentPermissionChoices
  AmberCLI::Agent::AgentPermissionChoices.from_names(names_in_state(state))
end

describe "every choice of the seven switches" do
  it "keeps an entry exactly when its switch is on, or when it was there and is the owner's" do
    started_at = Time.instant
    cases = 0_u16
    kinds_of_settings = [
      {"", [] of String},
      { {permissions: {allow: ENTRIES_OF_THE_OWNER, deny: ["Bash(git push *)"], ask: ["Bash(git pull *)"]}, model: "opus", hooks: {Stop: [{hooks: [] of String}]}}.to_json, ENTRIES_OF_THE_OWNER },
      { {permissions: {allow: ENTRIES_OF_SETUP_AGENT}}.to_json, [] of String },
    ]
    list_of_choices = (0_u8..127_u8).map { |state| choices_in_state(state) }

    kinds_of_settings.each do |settings_json, owner_entries|
      other_settings = settings_json.empty? ? nil : without_allow(settings_json)
      list_of_choices.each do |choices_before|
        settings_before = AmberCLI::Agent::ApplyAgentPermissions.new(settings_json, choices_before, MAIN_FILE).perform
        (0_u8..127_u8).each do |state|
          settings_after = AmberCLI::Agent::ApplyAgentPermissions.new(settings_before, list_of_choices[state], MAIN_FILE).perform
          entries_after = JSON.parse(settings_after)["permissions"]["allow"].as_a.map(&.as_s)
          entries_after.should eq(owner_entries + names_in_state(state).map { |name| SWITCHES_AS_PROMISED[name] })
          without_allow(settings_after).should eq(other_settings) if other_settings
          cases += 1
        end
      end
    end

    cases.should eq(49_152_u16)
    puts "\n#{cases} changes of the choices checked in #{(Time.instant - started_at).total_seconds.round(1)} s"
  end

  it "shows, sends, saves and opens each of the 128 states unchanged" do
    SpecHelper.within_temp_directory do |root|
      (0_u8..127_u8).each do |state|
        page = AmberCLI::Agent::AgentPermissionsPage.new(root, "home_garage", choices_in_state(state), "secret")
        html = String.build { |io| page.render(AmberCLI::Agent::AgentPermissionsAnswer.new(:ok), io) }
        names_switched_on = html.scan(/name="allow" value="([a-z]+)"[^>]* checked>/).map(&.[1])
        names_switched_on.should eq(names_in_state(state))

        form = names_switched_on.map { |name| "allow=#{name}" }.join('&')
        headers = HTTP::Headers{"Host" => "127.0.0.1:80", "Origin" => "http://127.0.0.1:80", "Content-Length" => form.bytesize.to_s}
        request = HTTP::Request.new("POST", "/secret", headers, form)
        choices = page.answer(request, "127.0.0.1:80").choices || fail "The page refused state #{state}"
        AmberCLI::Agent::SaveAgentPermissions.new(root, choices).perform

        expected_rules = names_in_state(state).map { |name| SWITCHES_AS_PROMISED[name] }
        File.read(".amber/agent_permissions.json").should eq({allow: expected_rules}.to_pretty_json + "\n")
        AmberCLI::Agent::AgentPermissionChoices.load(root).list_of_allowed_rules.should eq(expected_rules)
      end
    end
  end
end

# A save whose steps on the disk are counted, and fail where the walk asks for it.
private class SaveWithFailingSteps < AmberCLI::Agent::SaveAgentPermissions
  getter list_of_steps : Array(String) = [] of String

  def initialize(project_root : String, choices : AmberCLI::Agent::AgentPermissionChoices, @failing_steps : Array(UInt8))
    super(project_root, choices)
  end

  protected def write_file(path : String, content : String) : Nil
    # A full disk leaves the first half.
    count("write", path) { super(path, content[0, content.size // 2]) }
    super
  end

  protected def rename_file(from : String, to : String) : Nil
    count("rename to", to) { }
    super
  end

  protected def delete_file(path : String) : Nil
    count("remove", path) { }
    super
  end

  private def count(action : String, path : String, & : ->) : Nil
    position = list_of_steps.size
    list_of_steps << "#{action} #{File.basename(path).sub(".#{Process.pid}", "")}"
    return unless @failing_steps.includes?(position)
    yield
    raise IO::Error.new("no space left (step #{position})")
  end
end

private def content_of(path : String) : String?
  File.read(path) if File.exists?(path)
end

private def names_beside : Array(String)
  Dir.glob(".amber/*", ".claude/*").reject(&.in?(".amber/agent_permissions.json", ".claude/settings.json"))
end

describe "every step of a save that can fail" do
  it "leaves both files as they were, byte for byte, or both new" do
    earlier_choices = %({"allow":["Bash(minecart install *)"]})
    earlier_settings = %({"model":"opus","permissions":{"allow":["Read","Bash(minecart install *)"]}})
    choices = AmberCLI::Agent::AgentPermissionChoices.from_names(["tests"])
    cases = 0_u8

    [nil, earlier_choices].each do |choices_before|
      [nil, earlier_settings].each do |settings_before|
        step = 0_u8
        loop do
          SpecHelper.within_temp_directory do |root|
            Dir.mkdir(".amber")
            Dir.mkdir(".claude")
            File.write(".amber/agent_permissions.json", choices_before) if choices_before
            File.write(".claude/settings.json", settings_before) if settings_before
            save = SaveWithFailingSteps.new(root, choices, [step])
            problem = begin
              save.perform
              nil
            rescue ex : AmberCLI::Agent::AgentPermissionsError
              ex.message
            end

            failed_step = save.list_of_steps[step]?
            if failed_step.nil? || failed_step.starts_with?("remove")
              problem.should be_nil
              content_of(".amber/agent_permissions.json").should eq(choices.to_pretty_json + "\n")
              JSON.parse(File.read(".claude/settings.json"))["permissions"]["allow"].as_a.last.should eq("Bash(crystal-alpha spec *)")
            else
              path = failed_step.includes?("settings.json") ? ".claude/settings.json" : ".amber/agent_permissions.json"
              problem.should eq("#{path} cannot be written: no space left (step #{step}). Nothing was saved.")
              content_of(".amber/agent_permissions.json").should eq(choices_before)
              content_of(".claude/settings.json").should eq(settings_before)
            end
            # Only a copy whose removal failed can stay behind.
            names_beside.size.should eq(0) unless failed_step.try(&.starts_with?("remove"))
            cases += 1
            step = failed_step ? step + 1 : UInt8::MAX
          end
          break if step == UInt8::MAX
        end
      end
    end

    # Four writes and renames, a fifth write with earlier choices, three removals, and none failing.
    cases.should eq(34_u8)
    puts "\n#{cases} saves with a failing step checked"
  end

  it "says so when the way back fails too, and keeps the earlier choices" do
    choices = AmberCLI::Agent::AgentPermissionChoices.from_names(["tests"])
    {nil => 3_u8, %({"allow":[]}) => 4_u8}.each do |choices_before, step|
      SpecHelper.within_temp_directory do |root|
        Dir.mkdir(".amber")
        File.write(".amber/agent_permissions.json", choices_before) if choices_before
        copy = "agent_permissions.json.#{Process.pid}.previous"
        place = choices_before ? " Your earlier choices are in #{copy} beside it." : ""
        save = SaveWithFailingSteps.new(root, choices, [step, step + 1])
        expect_raises(AmberCLI::Agent::AgentPermissionsError, ".claude/settings.json cannot be written: no space left (step #{step}). .amber/agent_permissions.json holds the new choices and could not be put back: no space left (step #{step + 1}).#{place} Repair the problem and save again.") { save.perform }
        content_of(".amber/#{copy}").should eq(choices_before)
        File.exists?(".claude/settings.json").should be_false

        AmberCLI::Agent::SaveAgentPermissions.new(root, choices).perform
        File.exists?(".claude/settings.json").should be_true
      end
    end
  end
end

# A page that remembers what it saved instead of writing files.
private class PageInMemory < AmberCLI::Agent::AgentPermissionsPage
  property? is_disk_full : Bool = false
  getter written_choices : AmberCLI::Agent::AgentPermissionChoices? = nil

  protected def save_choices(choices : AmberCLI::Agent::AgentPermissionChoices) : Nil
    raise AmberCLI::Agent::AgentPermissionsError.new("The disk is full.") if is_disk_full?
    @written_choices = choices
  end
end

describe "every order of four events on the page" do
  it "keeps the first save that worked, and answers each other save as the rules say" do
    list_of_events = {"save A", "save B", "failing save", "time over"}
    first_choices = AmberCLI::Agent::AgentPermissionChoices.from_names(["tests"])
    second_choices = AmberCLI::Agent::AgentPermissionChoices.from_names(["install"])
    cases = 0_u16

    list_of_events.to_a.repeated_permutations(4).each do |events|
      page = PageInMemory.new(".", "home_garage", AmberCLI::Agent::AgentPermissionChoices.at_first, "secret")
      expected_state = "open"
      expected_choices = nil.as(AmberCLI::Agent::AgentPermissionChoices?)
      events.each do |event|
        if event == "time over"
          page.close.should eq(expected_choices)
          expected_state = "closed" if expected_state == "open"
        else
          choices = event == "save B" ? second_choices : first_choices
          page.is_disk_full = event == "failing save"
          answer = page.save(AmberCLI::Agent::AgentPermissionsAnswer.new(:ok, choices: choices))
          case expected_state
          when "saved"
            answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:conflict, "An earlier save went through and counts. Run amber setup:permissions again to change the choices."))
          when "closed"
            answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:conflict, "The time to choose is over. Run amber setup:permissions again to change the choices."))
          else
            if event == "failing save"
              answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:internal_server_error, "The disk is full.", choices))
            else
              answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:ok, choices: choices))
              expected_state = "saved"
              expected_choices = choices
            end
          end
        end
        page.written_choices.should eq(expected_choices)
      end
      page.close.should eq(expected_choices)
      cases += 1
    end

    cases.should eq(256_u16)
  end
end

private def without_allow(settings_json : String) : JSON::Any
  settings = JSON.parse(settings_json)
  settings["permissions"].as_h.delete("allow")
  settings
end
