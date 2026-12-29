require "../amber_cli_spec"
require "../../src/amber_cli/agent/agent_permissions_page"
require "../../src/amber_cli/commands/setup_agent_command"
require "../../src/amber_cli/commands/setup_permissions_command"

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

# `amber setup:agent` added this one before the main file changed.
EARLIER_WATCH_ENTRY = "Bash(crystal-alpha watch src/first_name.cr)"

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
      { {permissions: {allow: [EARLIER_WATCH_ENTRY] + ENTRIES_OF_SETUP_AGENT}}.to_json, [] of String },
    ]
    list_of_choices = (0_u8..127_u8).map { |state| choices_in_state(state).recording([EARLIER_WATCH_ENTRY]) }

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

# Files whose steps are counted. A step in *list_of_failing_steps* stops halfway,
# *before_step* runs ahead of each one, and *when_lock_is_busy* before it waits.
private class FilesWithCountedSteps < AmberCLI::Agent::AgentSettingsFiles
  getter list_of_steps : Array(String) = [] of String
  property before_step : Proc(UInt8, Nil) = ->(_position : UInt8) { }
  property when_lock_is_busy : Proc(Nil) = -> { }

  def initialize(project_root : String, @list_of_failing_steps : Array(UInt8) = [] of UInt8, @fails_to_remove : Bool = false, @is_locking : Bool = true)
    super(project_root)
  end

  protected def take_lock(lock_file : File) : Nil
    count("lock", LOCK_PATH) { }
    return unless @is_locking
    return if lock_is_free?(lock_file)
    when_lock_is_busy.call
    # The same lock as in the command, asked for again and again without a pause.
    until lock_is_free?(lock_file)
      Fiber.yield
    end
  end

  protected def write_file(place : String, content : String) : Nil
    # A full disk leaves the first half.
    count(content.empty? ? "start" : "write", place) { super(place, content[0, content.size // 2]) }
    super
  end

  protected def rename_file(from : String, to : String) : Nil
    count("rename to", to) { }
    super
  end

  protected def delete_file(place : String) : Nil
    raise IO::Error.new("still in use") if @fails_to_remove
    super
  end

  private def lock_is_free?(lock_file : File) : Bool
    lock_file.flock_exclusive(blocking: false)
    true
  rescue IO::Error
    false
  end

  private def count(action : String, place : String, & : ->) : Nil
    position = list_of_steps.size.to_u8
    list_of_steps << "#{action} #{File.basename(place).sub(".#{Process.pid}", "")}"
    before_step.call(position)
    return unless position.in?(@list_of_failing_steps)
    yield
    raise IO::Error.new("no space left (step #{position})")
  end
end

STEPS_OF_A_SAVE = [
  "lock agent_settings.lock", "start agent_permissions.json.new", "start settings.json.new",
  "write agent_permissions.json.new", "rename to agent_permissions.json",
  "write settings.json.new", "rename to settings.json",
]

private def content_of(path : String) : String?
  File.read(path) if File.exists?(path)
end

private def saved_files : {String?, String?}
  {content_of(".amber/agent_permissions.json"), content_of(".claude/settings.json")}
end

private def names_left_behind : Array(String)
  Dir.glob(".amber/*.new", ".claude/*.new", ".codex/*.new")
end

# Yields inside a project that holds these two files.
private def within_project_with(choices : String?, settings : String?, &)
  SpecHelper.within_temp_directory do |root|
    File.write("shard.yml", "name: home_garage\n")
    [".amber", ".claude", "src"].each { |folder| Dir.mkdir(folder) }
    File.write(MAIN_FILE, "")
    File.write(".amber/agent_permissions.json", choices) if choices
    File.write(".claude/settings.json", settings) if settings
    yield root
  end
end

private def problem_of(& : ->) : AmberCLI::Agent::AgentPermissionsError?
  yield
  nil
rescue ex : AmberCLI::Agent::AgentPermissionsError
  ex
end

# Runs the command that *problem* names, exactly as it is written there.
private def run_named_command(problem : AmberCLI::Agent::UnfinishedSaveError) : Nil
  names = problem.message.to_s.match!(/run amber setup:permissions --allow ([a-z,]+) to finish\.\z/)[1]
  AmberCLI::Commands::SetupPermissionsCommand.new("setup:permissions").parse_and_execute(["--allow", names])
end

describe "every step of a save that can fail" do
  settings_of_the_owner = %({"model":"opus","permissions":{"allow":["Read","Bash(minecart install *)","Bash(crystal-alpha watch src/first_name.cr)"]}})
  saved_all = AmberCLI::Agent::AgentPermissionChoices.from_option("all").recording([EARLIER_WATCH_ENTRY]).to_pretty_json
  list_of_earlier_choices = [nil, %({"allow":[]}), %({"allow":["Bash(minecart install *)"]}), saved_all]
  list_of_new_choices = ["none", "tests", "all"].map { |names| AmberCLI::Agent::AgentPermissionChoices.from_option(names) }

  it "leaves both files as they were, or saves the choices and names the command that finishes" do
    refused, unfinished, undisturbed = 0_u8, 0_u8, 0_u8

    list_of_earlier_choices.each do |choices_before|
      [nil, settings_of_the_owner].each do |settings_before|
        list_of_new_choices.each do |choices|
          files_at_the_end = within_project_with(choices_before, settings_before) do |root|
            AmberCLI::Agent::SaveAgentPermissions.new(root, choices).perform
            saved_files
          end

          # The first position after the last step fails nothing.
          (0_u8..STEPS_OF_A_SAVE.size.to_u8).each do |step|
            [false, true].each do |fails_to_remove|
              within_project_with(choices_before, settings_before) do |root|
                files = FilesWithCountedSteps.new(root, [step], fails_to_remove)
                problem = problem_of { AmberCLI::Agent::SaveAgentPermissions.new(root, choices, files).perform }
                files.list_of_steps.should eq(STEPS_OF_A_SAVE.first(step.to_i + 1))
                names_left_behind.should be_empty unless fails_to_remove

                case step
                when 0..4
                  path, action = {".amber/agent_settings.lock", "locked"} if step == 0
                  path ||= step == 2 ? ".claude/settings.json" : ".amber/agent_permissions.json"
                  problem.try(&.message).should eq("#{path} cannot be #{action || "written"}: no space left (step #{step}). Nothing was saved.")
                  saved_files.should eq({choices_before, settings_before})
                  AmberCLI::Agent::SaveAgentPermissions.new(root, choices).perform
                  refused += 1
                when 5, 6
                  problem.try(&.message).should eq("Your choices are saved in .amber/agent_permissions.json, but .claude/settings.json cannot be written: no space left (step #{step}). Repair that, then run amber setup:permissions --allow #{choices.to_option} to finish.")
                  saved_files.should eq({files_at_the_end[0], settings_before})
                  run_named_command(problem.as(AmberCLI::Agent::UnfinishedSaveError))
                  unfinished += 1
                else
                  problem.should be_nil
                  undisturbed += 1
                end
                saved_files.should eq(files_at_the_end)
                names_left_behind.should be_empty
              end
            end
          end
        end
      end
    end

    # 4 earlier choices x 2 settings x 3 new choices, each with and without a leftover: 48 for each step.
    {refused, unfinished, undisturbed}.should eq({240_u8, 96_u8, 48_u8})
    puts "\nSaves with a failing step: #{refused} refused with both files unchanged, #{unfinished} finished by the named command, #{undisturbed} undisturbed"
  end

  it "comes to the same end after any two failures in a row" do
    choices = AmberCLI::Agent::AgentPermissionChoices.from_names(["tests"])
    choices_before = %({"allow":[]})
    files_at_the_end = within_project_with(choices_before, settings_of_the_owner) do |root|
      AmberCLI::Agent::SaveAgentPermissions.new(root, choices).perform
      saved_files
    end
    list_of_steps = (0_u8...STEPS_OF_A_SAVE.size.to_u8).to_a
    cases = 0_u8

    list_of_steps.each_repeated_permutation(2) do |steps|
      within_project_with(choices_before, settings_of_the_owner) do |root|
        steps.each do |step|
          files = FilesWithCountedSteps.new(root, [step], fails_to_remove: true)
          problem_of { AmberCLI::Agent::SaveAgentPermissions.new(root, choices, files).perform }.should_not be_nil
        end
        # The choices are the old ones or the new ones, never a part or a mix.
        saved_files[0].should eq(steps.max > 4 ? files_at_the_end[0] : choices_before)
        saved_files[1].should eq(settings_of_the_owner)
        AmberCLI::Agent::SaveAgentPermissions.new(root, choices).perform
        saved_files.should eq(files_at_the_end)
      end
      cases += 1
    end

    cases.should eq(49_u8)
    puts "\n#{cases} pairs of failures in a row checked"
  end

  it "lets a second amber setup:agent finish one that stopped" do
    list_of_starts = [
      {nil, nil},
      { %({"watch_entries_of_setup":["#{EARLIER_WATCH_ENTRY}"]}), settings_of_the_owner },
      { %({"allow":["Bash(minecart install *)"]}), settings_of_the_owner },
    ]
    stopped, undisturbed = 0_u8, 0_u8

    list_of_starts.each do |choices_before, settings_before|
      files_at_the_end = within_project_with(choices_before, settings_before) do |root|
        AmberCLI::Agent::InstallAgentSettings.new(root, MAIN_FILE).perform
        {saved_files, content_of(".codex/hooks.json")}
      end
      step = 0_u8
      loop do
        is_stopped = within_project_with(choices_before, settings_before) do |root|
          problem = problem_of { AmberCLI::Agent::InstallAgentSettings.new(root, MAIN_FILE, FilesWithCountedSteps.new(root, [step])).perform }
          problem.message.to_s.should end_with("no space left (step #{step}). Repair that, then run amber setup:agent again.") if problem
          AmberCLI::Agent::InstallAgentSettings.new(root, MAIN_FILE).perform if problem
          {saved_files, content_of(".codex/hooks.json")}.should eq(files_at_the_end)
          names_left_behind.should be_empty
          !problem.nil?
        end
        is_stopped ? (stopped += 1) : (undisturbed += 1)
        break unless is_stopped
        step += 1
      end
    end

    # A lock and three steps for each file: three files without a choice, two after one.
    {stopped, undisturbed}.should eq({27_u8, 3_u8})
    puts "\nSetups with a failing step: #{stopped} finished by a second run, #{undisturbed} undisturbed"
  end
end

private alias Writer = Proc(String, FilesWithCountedSteps, Nil)

private WRITERS = {
  "saves all"  => Writer.new { |root, files| AmberCLI::Agent::SaveAgentPermissions.new(root, AmberCLI::Agent::AgentPermissionChoices.from_option("all"), files).perform },
  "saves none" => Writer.new { |root, files| AmberCLI::Agent::SaveAgentPermissions.new(root, AmberCLI::Agent::AgentPermissionChoices.from_option("none"), files).perform },
  "sets up"    => Writer.new { |root, files| AmberCLI::Agent::InstallAgentSettings.new(root, MAIN_FILE, files).perform },
  "adds lsp"   => Writer.new { |_root, files| AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new(files).perform },
}

private def in_one_go(*list_of_writers : Writer) : {String?, String?}
  within_project_with(nil, nil) do |root|
    list_of_writers.each(&.call(root, FilesWithCountedSteps.new(root)))
    saved_files
  end
end

private def steps_of(writer : Writer) : UInt8
  within_project_with(nil, nil) do |root|
    files = FilesWithCountedSteps.new(root)
    writer.call(root, files)
    files.list_of_steps.size.to_u8
  end
end

# Stops *first* ahead of *step*, lets *second* do all it can, then lets *first*
# go on. Returns the two files, the steps *second* took while *first* stood still,
# and what went wrong.
private def meet(first : Writer, second : Writer, step : UInt8, is_locking : Bool) : { {String?, String?}, UInt8, Array(Exception) }
  within_project_with(nil, nil) do |root|
    # Each command says when it stands still or is done. There is room for all of it.
    stands_still = Channel(Nil).new(4)
    may_go_on = Channel(Nil).new
    finished = Channel(Exception?).new(2)
    first_files = FilesWithCountedSteps.new(root, is_locking: is_locking)
    first_files.before_step = ->(position : UInt8) do
      if position == step
        stands_still.send(nil)
        may_go_on.receive
      end
    end
    second_files = FilesWithCountedSteps.new(root, is_locking: is_locking)
    second_files.when_lock_is_busy = -> { stands_still.send(nil) }
    [{first, first_files}, {second, second_files}].each do |writer, files|
      spawn do
        writer.call(root, files)
        finished.send(nil)
      rescue ex
        finished.send(ex)
      ensure
        stands_still.send(nil)
      end
      stands_still.receive
    end
    steps_meanwhile = second_files.list_of_steps.size.to_u8
    may_go_on.send(nil)
    list_of_problems = Array.new(2) { finished.receive }.compact
    {saved_files, steps_meanwhile, list_of_problems}
  end
end

describe "two commands at the same time" do
  it "come to the end of one after the other, wherever the first one is" do
    waited, went_first, gone_wrong = 0_u8, 0_u8, 0_u8

    WRITERS.each_value do |first|
      WRITERS.each_value do |second|
        first_then_second = in_one_go(first, second)
        second_then_first = in_one_go(second, first)
        (0_u8...steps_of(first)).each do |step|
          files, steps_meanwhile, list_of_problems = meet(first, second, step, is_locking: true)
          list_of_problems.should be_empty
          if step == 0
            # The first one has not taken the lock yet.
            steps_meanwhile.should eq(steps_of(second))
            files.should eq(second_then_first)
            went_first += 1
          else
            steps_meanwhile.should eq(1_u8)
            files.should eq(first_then_second)
            waited += 1
          end
        end
      end
    end
    # Without the lock the same walk finds the mix that the review described, or an error.
    all, none = WRITERS["saves all"], WRITERS["saves none"]
    list_of_good_ends = [in_one_go(all, none), in_one_go(none, all)]
    (1_u8...steps_of(all)).each do |step|
      files, _, list_of_problems = meet(all, none, step, is_locking: false)
      gone_wrong += 1 unless list_of_problems.empty? && list_of_good_ends.includes?(files)
    end

    # 7, 7, 10 and 4 steps, each against four commands.
    {waited, went_first}.should eq({96_u8, 16_u8})
    gone_wrong.should be > 0
    puts "\nTwo commands at once: #{waited} waited for the lock, #{went_first} went first, 0 went wrong; without the lock #{gone_wrong} of 6 went wrong"
  end
end

# A page that remembers what it saved instead of writing files.
private class PageInMemory < AmberCLI::Agent::AgentPermissionsPage
  property? is_disk_full : Bool = false
  property? are_settings_full : Bool = false
  getter written_choices : AmberCLI::Agent::AgentPermissionChoices? = nil

  protected def save_choices(choices : AmberCLI::Agent::AgentPermissionChoices) : Nil
    raise AmberCLI::Agent::AgentPermissionsError.new("The disk is full.") if is_disk_full?
    raise AmberCLI::Agent::UnfinishedSaveError.new("The settings are left.") if are_settings_full?
    @written_choices = choices
  end
end

describe "every order of four events on the page" do
  it "keeps the first save that worked, and answers each other save as the rules say" do
    list_of_events = {"save A", "save B", "failing save", "unfinished save", "time over"}
    first_choices = AmberCLI::Agent::AgentPermissionChoices.from_names(["tests"])
    second_choices = AmberCLI::Agent::AgentPermissionChoices.from_names(["install"])
    cases = 0_u16

    list_of_events.to_a.repeated_permutations(4).each do |events|
      page = PageInMemory.new(".", "home_garage", AmberCLI::Agent::AgentPermissionChoices.at_first, "secret")
      expected_state = "open"
      expected_choices = nil.as(AmberCLI::Agent::AgentPermissionChoices?)
      expected_message = nil.as(String?)
      events.each do |event|
        if event == "time over"
          page.close.should eq(expected_choices)
          expected_state = "closed" if expected_state == "open"
        else
          choices = event == "save B" ? second_choices : first_choices
          page.is_disk_full = event == "failing save"
          page.are_settings_full = event == "unfinished save"
          answer = page.save(AmberCLI::Agent::AgentPermissionsAnswer.new(:ok, choices: choices))
          case expected_state
          when "saved"
            answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:conflict, "An earlier save went through and counts. Run amber setup:permissions again to change the choices."))
          when "closed"
            answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:conflict, "The time to choose is over. Run amber setup:permissions again to change the choices."))
          else
            if event == "failing save"
              answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:internal_server_error, "The disk is full.", choices))
            elsif event == "unfinished save"
              expected_message = "The settings are left."
              answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:internal_server_error, "The settings are left.", choices))
            else
              answer.should eq(AmberCLI::Agent::AgentPermissionsAnswer.new(:ok, choices: choices))
              expected_state = "saved"
              expected_choices = choices
              expected_message = nil
            end
          end
        end
        page.written_choices.should eq(expected_choices)
        page.unfinished_save_message.should eq(expected_message)
      end
      page.close.should eq(expected_choices)
      cases += 1
    end

    cases.should eq(625_u16)
    puts "\n#{cases} orders of four events on the page checked"
  end
end

private def without_allow(settings_json : String) : JSON::Any
  settings = JSON.parse(settings_json)
  settings["permissions"].as_h.delete("allow")
  settings
end
