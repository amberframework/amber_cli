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
  "Bash(amber setup:agent *)", "Bash(minecart install)",
]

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
    cases = 0_u32
    kinds_of_settings = [
      {"", [] of String},
      { {permissions: {allow: ENTRIES_OF_THE_OWNER, deny: ["Bash(git push *)"], ask: ["Bash(git pull *)"]}, model: "opus", hooks: {Stop: [{hooks: [] of String}]}}.to_json, ENTRIES_OF_THE_OWNER },
      { {permissions: {allow: ENTRIES_OF_SETUP_AGENT}}.to_json, [] of String },
    ]
    list_of_choices = (0_u8..127_u8).map { |state| choices_in_state(state) }

    kinds_of_settings.each do |settings_json, owner_entries|
      other_settings = settings_json.empty? ? nil : without_allow(settings_json)
      list_of_choices.each do |choices_before|
        settings_before = AmberCLI::Agent::ApplyAgentPermissions.new(settings_json, choices_before).perform
        (0_u8..127_u8).each do |state|
          settings_after = AmberCLI::Agent::ApplyAgentPermissions.new(settings_before, list_of_choices[state]).perform
          entries_after = JSON.parse(settings_after)["permissions"]["allow"].as_a.map(&.as_s)
          entries_after.sort.should eq((owner_entries + names_in_state(state).map { |name| SWITCHES_AS_PROMISED[name] }).sort)
          entries_after.first(owner_entries.size).should eq(owner_entries)
          without_allow(settings_after).should eq(other_settings) if other_settings
          cases += 1
        end
      end
    end

    cases.should eq(49_152)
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

private def without_allow(settings_json : String) : JSON::Any
  settings = JSON.parse(settings_json)
  settings["permissions"].as_h.delete("allow")
  settings
end
