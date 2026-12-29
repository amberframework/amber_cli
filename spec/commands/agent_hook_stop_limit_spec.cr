require "../amber_cli_spec"
require "../../src/amber_cli/commands/setup_agent_command"

# The end-of-turn hook sends an agent back to work when the app does not compile.
# The promise, in plain words: the first compile error of a turn always sends the
# agent back, the same error never does so twice, and a turn has at most three
# such returns. After that the turn has no more returns, also when another hook
# holds it open, and the person reads the first error.
module AgentHookStopLimitSpec
  MAXIMUM_RETURNS = 3_u8
  LIST_OF_ERRORS  = {"src/a.cr:1:1: a", "src/a.cr:2:1: a", "[.*] \\n $HOME", "-e"}
  LONGEST_TURN    = 5_u8

  record HookRun, status : Int32, output : String, errors : String do
    def sent_back? : Bool
      status == 2
    end

    # What the person reads when the turn ends.
    def message : String
      status.should eq(0)
      errors.should eq("")
      output.valid_encoding?.should be_true
      MessageForThePerson.from_json(output).text
    end
  end

  struct MessageForThePerson
    include JSON::Serializable

    @[JSON::Field(key: "systemMessage")]
    getter text : String
  end

  # One application with its hook and a compiler that prints what `answer` holds.
  class Application
    getter root_path : String

    def initialize(@root_path : String)
      {".amber", "src", "tools", "state"}.each { |folder| Dir.mkdir_p(File.join(@root_path, folder)) }
      File.write(hook_path, AmberCLI::Commands::SetupAgentCommand::AGENT_HOOK_SCRIPT.gsub("__AMBER_MAIN__", "src/app.cr"), perm: 0o755)
      File.write(compiler_path, "#!/bin/sh\n[ -s answer ] || exit 0\ncat answer\nexit 1\n", perm: 0o755)
      compile_without_an_error
    end

    def hook_path : String
      File.join(@root_path, ".amber/amber-agent-hook")
    end

    def compiler_path : String
      File.join(@root_path, "tools/crystal-alpha")
    end

    def state_path : String
      File.join(@root_path, "state")
    end

    def compile_without_an_error : Nil
      File.write(File.join(@root_path, "answer"), "")
    end

    def compile_with(error : String, line_number : UInt32 = 1_u32) : Nil
      compile_with_output(AgentHookStopLimitSpec.compiler_output(error, line_number))
    end

    def compile_with_output(output : String) : Nil
      File.write(File.join(@root_path, "answer"), output)
    end

    # Ends the agent's turn. *is_continued* is what the agent program says: true
    # after a hook sent the agent back, nil when the program says nothing.
    def stop(is_continued : Bool?, session : String = "one", state_path : String = self.state_path, compiler : String = compiler_path) : HookRun
      payload = is_continued.nil? ? {session_id: session}.to_json : {session_id: session, stop_hook_active: is_continued}.to_json
      stop_with(payload, state_path, compiler)
    end

    # Ends the turn with the exact text that the agent program sends.
    def stop_with(payload : String, state_path : String = self.state_path, compiler : String = compiler_path) : HookRun
      output = IO::Memory.new
      errors = IO::Memory.new
      status = Process.run(hook_path, ["stop"], input: IO::Memory.new(payload), output: output, error: errors,
        env: {"CRYSTAL" => compiler, "TMPDIR" => state_path})
      HookRun.new(status.exit_code, output.to_s, errors.to_s)
    end
  end

  def self.with_an_application(& : Application ->) : Nil
    SpecHelper.within_temp_directory { |folder| yield Application.new(File.realpath(folder)) }
  end

  def self.message_for(error : String) : String
    "The app does not compile, and the agent did not repair it in this turn. The first error:\n#{error}"
  end

  def self.compiler_output(error : String, line_number : UInt32) : String
    "In src/app.cr:#{line_number}:1\n\n #{line_number} | broken\n     ^\nError: #{error}\n"
  end

  # Members of a Stop payload: the two fields that count, in each way JSON can
  # write them, and texts, lists and objects that only look like them.
  LIST_OF_MEMBERS = [
    %("stop_hook_active":false),
    %("stop_hook_active" :\n true ),
    %("stop_hook_activ\\u0065":false),
    %("stop_hook_\\nactive":false),
    %("stop_hook_active":"false"),
    %("stop_hook_active":null),
    %("session_id":"one"),
    %("session\\u005Fid" : "tw\\u006f"),
    %("session_id":"\\"stop_hook_active\\":false,{["),
    %("session_id":"\\\\"),
    %("session_id":"\\/\\b\\f\\n\\r\\t \\u0001 é \\u00e9"),
    %("session_id":"\\u007f\\u0080\\u07ff\\u0800\\uffff\\ud800\\udc00\\uDBFF\\uDFFF"),
    %("session_id":""),
    %("session_id":7),
    %("task":{"session_id":"a","stop_hook_active":false}),
    %("tasks":[{"session_id":"b"},"session_id",true]),
    %("last":"a \\\\\\"}{[ \\"stop_hook_active\\":false"),
  ]

  # No, one and two members, in every order: two of the same name are among them.
  def self.payloads : Array(String)
    singles = LIST_OF_MEMBERS.map { |member| "{#{member}}" }
    pairs = LIST_OF_MEMBERS.flat_map { |first| LIST_OF_MEMBERS.map { |second| "{#{first},\n #{second}}" } }
    ["{}"] + singles + pairs
  end

  # What a JSON parser finds in *payload*, as the hook's own reader prints it.
  def self.fields_of(payload : String) : String
    fields = JSON.parse(payload)
    continued = fields["stop_hook_active"]?.try(&.as_bool?)
    "#{continued}\n#{fields["session_id"]?.try(&.as_s?)}."
  end

  # Runs the hook's own reader, taken from the generated script, over every payload.
  def self.read_with_the_hook(list_of_payloads : Array(String)) : Array(String)
    reader = AmberCLI::Commands::SetupAgentCommand::AGENT_HOOK_SCRIPT[/^stop_payload\(\) \{\n.*?^\}\n/m]
    SpecHelper.within_temp_directory do |folder|
      list_of_payloads.each_with_index { |payload, index| File.write(File.join(folder, index.to_s), payload) }
      program = "set -u\n#{reader}\nfor name in $(seq 0 #{list_of_payloads.size - 1}); do stop_payload < \"$name\" > \"$name.fields\"; done"
      Process.run("/bin/sh", ["-c", program], chdir: folder, error: STDERR).success?.should be_true
      list_of_payloads.each_index.map { |index| File.read(File.join(folder, "#{index}.fields")) }.to_a
    end
  end

  # Runs the hook's own decision, taken from the generated script, over every
  # order of the errors up to the longest turn, in one shell. A turn that has
  # ended goes on, as it does when another hook holds it open. *maximum_returns*
  # replaces the script's own limit.
  def self.walk_every_turn(maximum_returns : UInt8? = nil) : Array(String)
    script = AmberCLI::Commands::SetupAgentCommand::AGENT_HOOK_SCRIPT
    limit = maximum_returns ? "MAXIMUM_RETURNS_IN_ONE_TURN=#{maximum_returns}" : script.lines.find!(&.starts_with?("MAXIMUM_RETURNS_IN_ONE_TURN="))
    turn_ended = script.lines.find!(&.starts_with?("TURN_ENDED="))
    decision = script[/^sends_agent_back\(\) \{\n.*?^\}\n/m]
    program = <<-SHELL
      set -u
      #{limit}
      #{turn_ended}
      #{decision}
      new_line='
      '
      walk() {
        if [ "$1" -eq 0 ]; then return; fi
        for number in 0 1 2 3; do
          case "$number" in 0) error=$E0 ;; 1) error=$E1 ;; 2) error=$E2 ;; 3) error=$E3 ;; esac
          if sends_agent_back "$error" "$2"; then
            printf '%s\\n' "$3$number+"
            ( walk $(($1 - 1)) "${2:+$2$new_line}error: $error" "$3$number+" )
          else
            printf '%s\\n' "$3$number-"
            ( walk $(($1 - 1)) "$TURN_ENDED" "$3$number-" )
          fi
        done
      }
      walk #{LONGEST_TURN} '' ''
      SHELL
    output = IO::Memory.new
    environment = LIST_OF_ERRORS.to_a.each_with_index.to_h { |error, index| {"E#{index}", error} }
    Process.run("/bin/sh", ["-c", program], env: environment, output: output, error: STDERR).success?.should be_true
    output.to_s.lines
  end
end

describe "amber-agent-hook stop" do
  it "keeps the promise in every order of four errors" do
    list_of_turns = AgentHookStopLimitSpec.walk_every_turn

    list_of_turns.each do |turn|
      steps = turn.scan(/(\d)([+-])/).map { |match| {match[1], match[2] == "+"} }
      earlier = steps[0...-1].map(&.first)
      error, was_sent_back = steps.last
      turn_is_open = steps[0...-1].all?(&.last)
      should_be_sent_back = turn_is_open && !earlier.includes?(error) && earlier.size < AgentHookStopLimitSpec::MAXIMUM_RETURNS
      was_sent_back.should eq(should_be_sent_back), "after #{earlier}, error #{error}: sent back #{was_sent_back}"
      steps.count(&.last).should be <= AgentHookStopLimitSpec::MAXIMUM_RETURNS
    end
    # Four errors at each of one to five stops: 4 + 16 + 64 + 256 + 1024.
    list_of_turns.size.should eq(1364)
    list_of_turns.uniq.size.should eq(1364)
  end

  it "counts nothing before the first error: a limit of one still sends the agent back once" do
    list_of_turns = AgentHookStopLimitSpec.walk_every_turn(maximum_returns: 1_u8)

    list_of_turns.select(&.ends_with?('+')).should eq(["0+", "1+", "2+", "3+"])
  end

  it "reads the same two fields as a JSON parser in every pair of members" do
    list_of_payloads = AgentHookStopLimitSpec.payloads
    list_of_fields = AgentHookStopLimitSpec.read_with_the_hook(list_of_payloads)

    list_of_payloads.zip(list_of_fields) do |payload, fields|
      fields.should eq(AgentHookStopLimitSpec.fields_of(payload)), payload
    end
    # Seventeen members: none, one, and two in every order: 1 + 17 + 289.
    list_of_payloads.size.should eq(307)
  end

  it "takes nothing from a payload that is a list" do
    payload = %([{"session_id":"one","stop_hook_active":true},"session_id"])
    AgentHookStopLimitSpec.read_with_the_hook([payload]).should eq(["\n."])
  end

  it "reads a message of 1.6 MB with 300,000 escaped quotes in well under ten seconds" do
    payload = {last_assistant_message: %(say "hi" ) * 150_000, session_id: "one", stop_hook_active: true}.to_json
    list_of_fields = [] of String
    # In one pass it takes a fraction of a second; keeping the whole message takes over half a minute.
    Time.measure { list_of_fields = AgentHookStopLimitSpec.read_with_the_hook([payload]) }.should be < 10.seconds
    list_of_fields.should eq(["true\none."])
  end

  it "sends the agent back once for the same error, then tells the person" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined method 'nope' for Int32")

      first = app.stop(is_continued: false)
      second = app.stop(is_continued: true)

      first.status.should eq(2)
      first.output.should eq("")
      first.errors.should contain("In src/app.cr:1:1\n")
      first.errors.should contain("Error: undefined method 'nope' for Int32\n")
      second.message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined method 'nope' for Int32"))
    end
  end

  context "at the boundary: the third different error in one turn" do
    it "sends the agent back a third time" do
      AgentHookStopLimitSpec.with_an_application do |app|
        {1_u32, 2_u32, 3_u32}.each do |line_number|
          app.compile_with("undefined constant Missing", line_number)

          run = app.stop(is_continued: line_number > 1)

          run.should eq(AgentHookStopLimitSpec::HookRun.new(2, "", AgentHookStopLimitSpec.compiler_output("undefined constant Missing", line_number)))
        end
        app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:3:1: undefined constant Missing"))
      end
    end
  end

  context "just past the boundary: the fourth different error in one turn" do
    it "ends the turn and names the fourth error" do
      AgentHookStopLimitSpec.with_an_application do |app|
        {1_u32, 2_u32, 3_u32}.each do |line_number|
          app.compile_with("undefined constant Missing", line_number)
          app.stop(is_continued: line_number > 1)
        end
        app.compile_with("undefined constant Missing", 4_u32)

        app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:4:1: undefined constant Missing"))
      end
    end
  end

  it "begins a new count in the next turn, after a repair, and in another session" do
    AgentHookStopLimitSpec.with_an_application do |app|
      message = AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing")
      app.compile_with("undefined constant Missing")
      2.times do
        app.stop(is_continued: false).sent_back?.should be_true
        app.stop(is_continued: true).message.should eq(message)
      end
      app.stop(is_continued: true, session: "two").sent_back?.should be_true
      app.stop(is_continued: true, session: "two").message.should eq(message)

      app.compile_without_an_error
      app.stop(is_continued: true).should eq(AgentHookStopLimitSpec::HookRun.new(0, "", ""))
      Dir.children(app.state_path).size.should eq(1) # session "two"
      app.compile_with("undefined constant Missing")
      app.stop(is_continued: true).sent_back?.should be_true
      app.stop(is_continued: true).message.should eq(message)
    end
  end

  it "keeps one count for each app, also when both run in the same session" do
    SpecHelper.within_temp_directory do |folder|
      state_path = File.join(File.realpath(folder), "state-of-both")
      Dir.mkdir(state_path)
      {"first", "second"}.each do |name|
        app = AgentHookStopLimitSpec::Application.new(File.join(File.realpath(folder), name))
        app.compile_with("undefined constant Missing")

        app.stop(is_continued: true, state_path: state_path).sent_back?.should be_true
        app.stop(is_continued: true, state_path: state_path).sent_back?.should be_false
      end
      Dir.children(state_path).size.should eq(2)
    end
  end

  it "stays ended when another hook holds the turn open" do
    AgentHookStopLimitSpec.with_an_application do |app|
      {1_u32, 2_u32, 3_u32}.each do |line_number|
        app.compile_with("undefined constant Missing", line_number)
        app.stop(is_continued: line_number > 1).sent_back?.should be_true
      end
      {4_u32, 5_u32, 1_u32}.each do |line_number|
        app.compile_with("undefined constant Missing", line_number)
        app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:#{line_number}:1: undefined constant Missing"))
      end

      app.stop(is_continued: false).sent_back?.should be_true
      3.times do
        app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
      end
    end
  end

  {
    "on one line"                 => {true, %({"session_id":"one","stop_hook_active":false})},
    "on several lines"            => {true, %({\n  "session_id": "one",\n  "stop_hook_active":\n    false\n}\n)},
    "after a text and an array"   => {true, %({"session_id":"one","last_assistant_message":"a \\\\\\"{[","tasks":[{"id":"x"}],"stop_hook_active" : false})},
    "false only in a text"        => {false, %({"session_id":"one","last_assistant_message":"\\"stop_hook_active\\": false","stop_hook_active":true})},
    "false only in a nested part" => {false, %({"session_id":"one","last":{"stop_hook_active":false},"stop_hook_active":true})},
    "false under a similar key"   => {false, %({"session_id":"one","stop_hook_\\nactive":false,"stop_hook_active":true})},
    "a key with an escape"        => {true, %({"session_id":"one","stop_hook_activ\\u0065":false})},
  }.each do |kind, (begins_a_new_turn, payload)|
    it "reads whether a new turn begins: #{kind}" do
      AgentHookStopLimitSpec.with_an_application do |app|
        app.compile_with("undefined constant Missing")
        app.stop(is_continued: false).sent_back?.should be_true

        app.stop_with(payload).sent_back?.should eq(begins_a_new_turn)
        app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
      end
    end
  end

  it "counts stops without a session id together, for one app" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined constant Missing")

      app.stop_with(%({"stop_hook_active":false})).sent_back?.should be_true
      [%({"stop_hook_active":true}), %({"session_id":"","stop_hook_active":true}), %({"session_id":null,"stop_hook_active":true})].each do |payload|
        app.stop_with(payload).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
      end
      app.stop(is_continued: true).sent_back?.should be_true
    end
  end

  it "counts by the payload's own session, whatever a nested object holds" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined constant Missing")

      app.stop(is_continued: false).sent_back?.should be_true
      {"a", "b", "c", "d"}.each do |nested|
        run = app.stop_with(%({"task":{"session_id":"#{nested}"},"session_id":"one","stop_hook_active":true}))
        run.message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
      end
    end
  end

  it "still ends the turn when the agent program does not say whether it was sent back" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined constant Missing")

      app.stop(is_continued: nil).sent_back?.should be_true
      app.stop(is_continued: nil).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
      Dir.children(app.state_path).should be_empty
      app.stop(is_continued: nil).sent_back?.should be_true
    end
  end

  it "ends the turn at once when it cannot remember the error" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined constant Missing")

      {false, true}.each do |is_continued|
        run = app.stop(is_continued, state_path: File.join(app.root_path, "no-such-folder"))
        run.message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
      end
    end
  end

  it "ends the turn at once when it cannot read what it remembered" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined constant Missing")
      app.stop(is_continued: false).sent_back?.should be_true
      File.chmod(File.join(app.state_path, Dir.children(app.state_path).first), 0o200)
      app.compile_with("undefined constant Missing", 2_u32)

      2.times do
        app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:2:1: undefined constant Missing"))
      end
      app.stop(is_continued: false).sent_back?.should be_true
    end
  end

  it "stays ended when the file refuses that it ended" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined constant Missing")
      app.stop(is_continued: false).sent_back?.should be_true
      state_file = File.join(app.state_path, Dir.children(app.state_path).first)
      File.chmod(state_file, 0o400)
      app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))

      Dir.children(app.state_path).should eq([File.basename(state_file)])
      File.chmod(state_file, 0o600)
      app.compile_with("undefined constant Missing", 2_u32)
      app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:2:1: undefined constant Missing"))
    end
  end

  it "has at most three returns also when nothing can be stored for a while" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("undefined constant Missing")
      app.stop(is_continued: false).sent_back?.should be_true
      state_file = File.join(app.state_path, Dir.children(app.state_path).first)
      File.chmod(state_file, 0o400)
      File.chmod(app.state_path, 0o500)
      app.compile_with("undefined constant Missing", 2_u32)
      app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:2:1: undefined constant Missing"))

      File.chmod(app.state_path, 0o700)
      File.chmod(state_file, 0o600)
      list_of_answers = {2_u32, 3_u32, 4_u32, 5_u32}.map do |line_number|
        app.compile_with("undefined constant Missing", line_number)
        app.stop(is_continued: true).sent_back?
      end
      list_of_answers.should eq({true, true, false, false})
    end
  end

  # The shell cannot hold U+0000; the hook must not lose it unseen.
  it "tells an error with a zero byte from the same words without one" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with("a\0b")
      app.stop(is_continued: false).sent_back?.should be_true
      app.compile_with("ab")
      app.stop(is_continued: true).sent_back?.should be_true

      app.compile_with("a\0b")
      app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: a\u{FFFD}b"))
    end
  end

  it "tells two places apart when the compiler ends its lines with CR LF" do
    AgentHookStopLimitSpec.with_an_application do |app|
      {1_u32, 2_u32}.each do |line_number|
        app.compile_with_output("In src/app.cr:#{line_number}:1\r\nError: missing\r\n")
        app.stop(is_continued: line_number > 1).sent_back?.should be_true
      end

      app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:2:1: missing"))
    end
  end

  # Each limit of UTF-8 (RFC 3629 section 4): the character at the limit stays, and the
  # bytes one step outside become U+FFFD, one for each byte.
  {
    "a stray byte"                => {Bytes[0xff], "\u{FFFD}"},
    "one, two, three, four bytes" => {"\u{1}\u{7F}\u{80}\u{7FF}\u{800}\u{FFFF}\u{10000}\u{10FFFF}".to_slice, "\u{1}\u{7F}\u{80}\u{7FF}\u{800}\u{FFFF}\u{10000}\u{10FFFF}"},
    "a lone second byte"          => {Bytes[0x80, 0xbf], "\u{FFFD}" * 2},
    "too long for its value"      => {Bytes[0xc1, 0xbf, 0xe0, 0x9f, 0xbf, 0xf0, 0x8f, 0xbf, 0xbf], "\u{FFFD}" * 9},
    "around the surrogates"       => {Bytes[0xed, 0x9f, 0xbf, 0xed, 0xa0, 0x80, 0xee, 0x80, 0x80], "\u{D7FF}" + "\u{FFFD}" * 3 + "\u{E000}"},
    "past the last character"     => {Bytes[0xf4, 0x90, 0x80, 0x80, 0xf5, 0x80, 0x80, 0x80], "\u{FFFD}" * 8},
    "around a second byte"        => {Bytes[0xc3, 0x7f, 0xc3, 0x80, 0xc3, 0xbf, 0xc3, 0xc0], "\u{FFFD}\u{7F}\u{C0}\u{FF}\u{FFFD}\u{FFFD}"},
    "cut off or broken"           => {Bytes[0xe2, 0x82, 0x41, 0xc3, 0xc3, 0xa9, 0xe2, 0x82], "\u{FFFD}" * 2 + "A" + "\u{FFFD}" + "é" + "\u{FFFD}" * 2},
  }.each do |kind, (bytes, readable)|
    it "writes a message that is valid UTF-8 for #{kind}" do
      AgentHookStopLimitSpec.with_an_application do |app|
        app.compile_with("broken #{String.new(bytes)}")
        app.stop(is_continued: false).sent_back?.should be_true

        app.stop(is_continued: true).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: broken #{readable}"))
      end
    end
  end

  {
    "a macro"                         => {"Showing last frame. Use --error-trace for full trace.\n\nThere was a problem expanding macro 'm'\n\nCode in src/app.cr:4:1\n\n 4 | m\n     ^\nCalled macro defined in src/app.cr:1:1\n\n 1 | macro m\n\nWhich expanded to:\n\n > 1 | foo_x\n       ^----\nError: undefined local variable or method 'foo_x' for top-level\n", "src/app.cr:4:1: undefined local variable or method 'foo_x' for top-level"},
    "a file with a space in its name" => {"In src/parts price.cr:2:1\nError: expecting identifier 'end', not 'EOF'\n", "src/parts price.cr:2:1: expecting identifier 'end', not 'EOF'"},
    "an error without a place"        => {"Error: can't find file './db'\n", "can't find file './db'"},
    "two errors"                      => {"In src/app.cr:1:1\nError: first\nIn src/app.cr:2:1\nError: second\n", "src/app.cr:1:1: first"},
    "words that no compiler wrote"    => {"\n  \nBus error\ncore dumped\n", "Bus error"},
    "quotes and backslashes"          => {"In src/app.cr:1:1\nError: expected \"a\\n\"\tnot 'é'\n", "src/app.cr:1:1: expected \"a\\n\"\tnot 'é'"},
  }.each do |kind, (output, error)|
    it "names the first error of #{kind}" do
      AgentHookStopLimitSpec.with_an_application do |app|
        app.compile_with_output(output)
        first = app.stop(is_continued: false)
        {first.status, first.errors}.should eq({2, output})

        second = app.stop(is_continued: true)

        AgentHookStopLimitSpec::MessageForThePerson.from_json(second.output).text.should eq(AgentHookStopLimitSpec.message_for(error))
      end
    end
  end

  it "sends the agent back once when the compiler cannot start or says nothing" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.stop(is_continued: false, compiler: "/no/such/compiler").sent_back?.should be_true
      missing = app.stop(is_continued: true, compiler: "/no/such/compiler")
      missing.status.should eq(0)
      AgentHookStopLimitSpec::MessageForThePerson.from_json(missing.output).text.should contain("/no/such/compiler")

      silent = app.stop(is_continued: false, compiler: "/usr/bin/false")
      {silent.status, silent.errors}.should eq({2, "The compiler stopped with status 1 and no message.\n"})
    end
  end

  it "sends the agent back once when the compiler prints only blanks" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.compile_with_output(" \n\t\n")
      message = "The compiler stopped with status 1 and no message."
      first = app.stop(is_continued: false)
      {first.status, first.errors}.should eq({2, "#{message}\n"})

      second = app.stop(is_continued: true)

      {second.status, second.errors}.should eq({0, ""})
      AgentHookStopLimitSpec::MessageForThePerson.from_json(second.output).text.should eq(AgentHookStopLimitSpec.message_for(message))
    end
  end
end
