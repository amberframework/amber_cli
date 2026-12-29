require "../amber_cli_spec"
require "../../src/amber_cli/commands/setup_agent_command"

# The end-of-turn hook sends an agent back to work when the app does not compile.
# The promise, in plain words: an agent goes back at most once in a turn, and only
# when the agent program says that this is the first stop of the turn. In every
# other case the turn ends, and the person reads the first error. The hook keeps
# nothing between two stops.
module AgentHookStopLimitSpec
  REPEAT_THE_CHECK = "\nRepair this now: the next stop ends the turn. If you cannot repair it, end your answer with " \
                     "the place and the text of the error that is left. After each repair, repeat this check from the app root until it names no error:\nsh .amber/amber-agent-hook stop < /dev/null\n"
  ONE_ERROR = "In src/app.cr:1:1\n\n 1 | broken\n     ^\nError: undefined constant Missing\n"

  record HookRun, status : Int32, output : String, errors : String do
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

  # What Crystal's JSON parser finds in a payload: the reference for the hook's own
  # reader. True for one whole object that has the flag once, as `false`.
  def self.says_false_once?(payload : String) : Bool
    # The pull parser takes some words after a whole object; this one takes none.
    JSON.parse(payload)
    list_of_flags = [] of String
    parser = JSON::PullParser.new(payload)
    parser.read_object do |key|
      value = parser.read_raw
      list_of_flags << value if key == "stop_hook_active"
    end
    list_of_flags == ["false"]
  rescue JSON::ParseException
    false
  end

  # One application with its hook and a compiler that prints a line of a macro, writes
  # what `answer` holds to stderr as Crystal does, and ends with the status in `status`.
  class Application
    getter root_path : String

    def initialize(@root_path : String)
      {".amber", "src", "tools"}.each { |folder| Dir.mkdir_p(File.join(@root_path, folder)) }
      File.write(hook_path, AmberCLI::Commands::SetupAgentCommand::AGENT_HOOK_SCRIPT.gsub("__AMBER_MAIN__", "src/app.cr"), perm: 0o755)
      File.write(compiler_path, "#!/bin/sh\necho 'Error: printed by a macro'\ncat answer >&2\nexit \"$(cat status)\"\n", perm: 0o755)
      compile_with(ONE_ERROR)
    end

    def hook_path : String
      File.join(@root_path, ".amber/amber-agent-hook")
    end

    def compiler_path : String
      File.join(@root_path, "tools/crystal-alpha")
    end

    def compile_with(output : String, status : UInt8 = 1_u8) : Nil
      File.write(File.join(@root_path, "answer"), output)
      File.write(File.join(@root_path, "status"), status.to_s)
    end

    # Ends the agent's turn with the exact text that the agent program sends.
    def stop(payload : String, compiler : String = compiler_path) : HookRun
      run([hook_path, "stop"], payload, compiler)
    end

    def run(command : Array(String), input : String, compiler : String = compiler_path) : HookRun
      output = IO::Memory.new
      errors = IO::Memory.new
      status = Process.run(command.first, command[1..], input: IO::Memory.new(input), output: output, error: errors,
        chdir: @root_path, env: {"CRYSTAL" => compiler, "TMPDIR" => @root_path})
      HookRun.new(status.exit_code, output.to_s, errors.to_s)
    end

    def list_of_files : Array(String)
      Dir.glob(File.join(@root_path, "**/*"), match: File::MatchOptions::All).sort
    end
  end

  def self.with_an_application(& : Application ->) : Nil
    SpecHelper.within_temp_directory { |folder| yield Application.new(File.realpath(folder)) }
  end

  def self.sent_back_with(output : String) : HookRun
    HookRun.new(2, "", output + REPEAT_THE_CHECK)
  end

  def self.message_for(error : String) : String
    "The app does not compile. The first error:\n#{error}"
  end

  FIRST_STOP = %({"stop_hook_active":false})
  LATER_STOP = %({"stop_hook_active":true})

  # What each program sent at the end of a turn (Claude Code 2.1.358, Codex 0.180.0),
  # with other folders and ids. IS_CONTINUED stands for the value of the flag.
  LIST_OF_AGENT_PROGRAMS = {
    "Claude Code" => %({"session_id":"096caa2c-6261-4f8b-b471-f5abbf9a0b0b","transcript_path":"/home/me/.claude/projects/shop/096caa2c.jsonl","cwd":"/home/me/shop","prompt_id":"7149c5f6-8f19-4377-a5fa-3fe7f36d8afd","permission_mode":"auto","effort":{"level":"medium"},"model":"claude-opus-5-6","context_window":{"context_window_size":1000000},"hook_event_name":"Stop","stop_hook_active":IS_CONTINUED,"last_assistant_message":"hello","background_tasks":[],"session_crons":[]}\n),
    "Codex"       => %({"session_id":"01a2c001-7a9c-74e1-b037-4a6f0a75ed09","turn_id":"01a2c001-7e60-76e0-b6b3-d3e686e8f20b","transcript_path":"/home/me/.codex/sessions/2026/12/28/rollout.jsonl","cwd":"/home/me/shop","hook_event_name":"Stop","model":"gpt-6.3-astra","permission_mode":"bypassPermissions","stop_hook_active":IS_CONTINUED,"last_assistant_message":"hello"}),
  }

  # Members of a payload: the flag in each way JSON can write it, and texts, lists
  # and objects that only look like it.
  LIST_OF_MEMBERS = [
    %("stop_hook_active":false),
    %("stop_hook_active" :\n false ),
    %("stop_hook_active":true),
    %("stop_hook_active":"false"),
    %("stop_hook_active":null),
    %("stop_hook_activ\\u0065":false),
    %("stop_hook_activ\\u0065":true),
    %("stop_hook_\\nactive":false),
    %("is_stop_hook_active":false),
    %("a \\"stop_hook_active":false),
    %("task":{"stop_hook_active":false}),
    %("task":{"stop_hook_active":true}),
    %("tasks":[{"id":"b"},"stop_hook_active",false]),
    %("last":"\\"stop_hook_active\\":false,{["),
    %("last":"a \\\\\\"}{[ \\"stop_hook_active\\":true"),
    %("last":"\\\\"),
    %("last":""),
  ]

  # No, one, two and three members, in every order: also two of the same name.
  def self.payloads : Array(String)
    list_of_payloads = ["{}"]
    LIST_OF_MEMBERS.each do |first|
      list_of_payloads << "{#{first}}"
      LIST_OF_MEMBERS.each do |second|
        list_of_payloads << "{#{first},\n #{second}}"
        LIST_OF_MEMBERS.each { |third| list_of_payloads << "{#{first},#{second},#{third}}\n" }
      end
    end
    list_of_payloads
  end

  LIST_OF_TOKENS = [
    "{", "}", "[", "]", ",", ":", "\"", "\\", " ", "\f", "0", "01", "-", "2.5e+3", "true", "false", "falsehood",
    "null", "v", "k", %("stop_hook_active"), %("a"), %("b\\\\"), "{}", "[]", "",
  ]

  # A payload of 25 tokens, and each payload that differs from it in one place: a token
  # put in, or put in the place of another one ("" takes it out).
  def self.payloads_with_one_change : Array(String)
    list_of_tokens = [
      "{", %("last"), ":", %("a \\"b\\" {"), ",", %("stop_hook_active"), ":", "false", ",", %("tasks"), ":", "[", "{",
      %("id"), ":", "-1.5E3", "}", ",", "null", "]", ",", %("n"), ":", "0", "}",
    ]
    list_of_payloads = [list_of_tokens.join]
    LIST_OF_TOKENS.each do |token|
      list_of_tokens.each_index do |index|
        list_of_payloads << (list_of_tokens[...index] + [token] + list_of_tokens[index + 1..]).join
        list_of_payloads << (list_of_tokens[...index] + [token] + list_of_tokens[index..]).join
      end
      list_of_payloads << list_of_tokens.join + token
    end
    list_of_payloads.uniq!
  end

  # Runs the hook's own reader, taken from the generated script, over every
  # payload. Each answer says whether the payload is the first stop of a turn.
  def self.first_stops_among(list_of_payloads : Array(String)) : Array(Bool)
    reader = AmberCLI::Commands::SetupAgentCommand::AGENT_HOOK_SCRIPT[/^is_first_stop_of_the_turn\(\) \{\n.*?^\}\n/m]
    SpecHelper.within_temp_directory do |folder|
      list_of_payloads.each_with_index { |payload, index| File.write(File.join(folder, index.to_s), payload) }
      program = "set -u\n#{reader}\nfor name in $(seq 0 #{list_of_payloads.size - 1}); do\n" \
                "is_first_stop_of_the_turn < \"$name\"; echo $?\ndone"
      output = IO::Memory.new
      Process.run("/bin/sh", ["-c", program], chdir: folder, output: output, error: STDERR).success?.should be_true
      output.to_s.lines.map { |status| {"0" => true, "1" => false}[status] }
    end
  end
end

describe "amber-agent-hook stop" do
  it "sends back only when a JSON parser reads false once, for every order of three members" do
    list_of_payloads = AgentHookStopLimitSpec.payloads
    list_of_answers = AgentHookStopLimitSpec.first_stops_among(list_of_payloads)

    list_of_payloads.zip(list_of_answers) do |payload, is_first_stop|
      has_a_key_with_a_backslash = payload.includes?("activ\\u0065\":") || payload.includes?("_\\nactive\":") || payload.includes?("a \\\"stop")
      is_first_stop.should eq(AgentHookStopLimitSpec.says_false_once?(payload) && !has_a_key_with_a_backslash), payload
    end
    # Seventeen members: none, one, two and three in every order: 1 + 17 + 289 + 4913.
    list_of_payloads.uniq.size.should eq(5220)
    list_of_answers.size.should eq(5220)
    list_of_answers.uniq.size.should eq(2)
  end

  it "agrees with a JSON parser on each payload that has one token more, less or other" do
    list_of_payloads = AgentHookStopLimitSpec.payloads_with_one_change
    list_of_answers = AgentHookStopLimitSpec.first_stops_among(list_of_payloads)

    list_of_payloads.zip(list_of_answers) do |payload, is_first_stop|
      # Only a key of the payload itself counts; one inside the task does not.
      has_a_key_with_a_backslash = payload.includes?(%("b\\\\":)) && !payload.includes?(%([{"b\\\\":))
      is_first_stop.should eq(AgentHookStopLimitSpec.says_false_once?(payload) && !has_a_key_with_a_backslash), payload.inspect
    end
    list_of_answers.size.should eq(1257)
    list_of_answers.uniq.size.should eq(2)
  end

  it "reads 100 levels of lists and objects, and lets the turn end one level deeper" do
    list_of_payloads = {99_u8, 100_u8}.map { |size| %({"stop_hook_active":false,"a":#{"[" * size}#{"]" * size}}) }.to_a

    AgentHookStopLimitSpec.first_stops_among(list_of_payloads).should eq([true, false])
  end

  # RFC 8259 section 7: a text holds no byte below 0x20 as it is; 0x20 and 0x7f may stand there.
  it "lets the turn end for a control byte at any place, and reads the bytes beside that limit and an escaped zero" do
    payload = %({"last":"ab","stop_hook_active":false})
    list_of_broken_payloads = {'\0', '\u0001', '\u001f'}.to_a.flat_map do |byte|
      (0..payload.size).map { |index| payload.insert(index, byte) }
    end
    list_of_whole_payloads = {" ", "\u007f", "\\u0000"}.to_a.map { |text| payload.sub("ab", "a#{text}b") }

    AgentHookStopLimitSpec.first_stops_among(list_of_broken_payloads).uniq.should eq([false])
    AgentHookStopLimitSpec.first_stops_among(list_of_whole_payloads).should eq([true, true, true])
  end

  it "lets the turn end for a payload that is cut off at any place, empty, or a list" do
    payload = %({"last":"a \\"b\\" {","stop_hook_active":false,"tasks":[{"id":"x"}],"end":"y"})
    list_of_cut_payloads = (0...payload.size).map { |size| payload[0, size] }

    AgentHookStopLimitSpec.first_stops_among([payload]).should eq([true])
    AgentHookStopLimitSpec.first_stops_among(list_of_cut_payloads + [%([{"stop_hook_active":false}])]).uniq.should eq([false])
  end

  {"300,000 escaped quotes" => %(say "hi" ) * 150_000, "800,000 backslashes in a row" => "\\" * 800_000}.each do |kind, message|
    it "reads a message of 1.6 MB with #{kind} in well under ten seconds" do
      payload = {last_assistant_message: message, stop_hook_active: false}.to_json
      list_of_answers = [] of Bool
      Time.measure { list_of_answers = AgentHookStopLimitSpec.first_stops_among([payload]) }.should be < 10.seconds
      list_of_answers.should eq([true])
    end
  end

  AgentHookStopLimitSpec::LIST_OF_AGENT_PROGRAMS.each do |program, payload|
    it "sends the agent back once in each turn with what #{program} sends" do
      AgentHookStopLimitSpec.with_an_application do |app|
        2.times do
          app.stop(payload.sub("IS_CONTINUED", "false")).should eq(AgentHookStopLimitSpec.sent_back_with(AgentHookStopLimitSpec::ONE_ERROR))
          # The same error again, then another one while another hook holds the turn open.
          app.stop(payload.sub("IS_CONTINUED", "true")).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
          app.compile_with("In src/app.cr:9:1\nError: another\n")
          app.stop(payload.sub("IS_CONTINUED", "true")).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:9:1: another"))
          app.compile_with(AgentHookStopLimitSpec::ONE_ERROR)
        end
      end
    end
  end

  {
    "the flag left out"              => "{}",
    "a flag that is null"            => %({"stop_hook_active":null}),
    "no payload at all"              => "",
    "words that are no JSON"         => "stop_hook_active false",
    "a word that starts with false"  => %({"stop_hook_active":falsehood}),
    "a zero byte and more words"     => %({"stop_hook_active":false}\0junk),
    "a zero byte in the flag's name" => %({"stop_hook_active\0more":false}),
    "two flags that disagree"        => %({"stop_hook_active":true,"stop_hook_active":false}),
  }.each do |kind, payload|
    it "lets the turn end and names the first error with #{kind}" do
      AgentHookStopLimitSpec.with_an_application do |app|
        app.stop(payload).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: undefined constant Missing"))
      end
    end
  end

  {
    "at the first stop" => AgentHookStopLimitSpec::FIRST_STOP,
    "at a later stop"   => AgentHookStopLimitSpec::LATER_STOP,
    "without the flag"  => "{}",
  }.each do |kind, payload|
    it "ends the turn of an app that compiles #{kind} without a word, also after a return and with warnings" do
      AgentHookStopLimitSpec.with_an_application do |app|
        app.compile_with("", status: 0_u8)
        app.stop(payload).should eq(AgentHookStopLimitSpec::HookRun.new(0, "", ""))

        app.compile_with(AgentHookStopLimitSpec::ONE_ERROR)
        app.stop(AgentHookStopLimitSpec::FIRST_STOP).status.should eq(2)
        app.compile_with("In src/app.cr:4:1\nWarning: Deprecated old.\n", status: 0_u8)
        app.stop(payload).should eq(AgentHookStopLimitSpec::HookRun.new(0, "", ""))
      end
    end
  end

  it "keeps nothing between two stops" do
    AgentHookStopLimitSpec.with_an_application do |app|
      list_of_files = app.list_of_files
      list_of_statuses = {AgentHookStopLimitSpec::FIRST_STOP, AgentHookStopLimitSpec::LATER_STOP, "{}"}.map { |payload| app.stop(payload).status }

      list_of_statuses.should eq({2, 0, 0})

      app.list_of_files.should eq(list_of_files)
    end
  end

  it "gives the agent a command that repeats the check and names the next error" do
    AgentHookStopLimitSpec.with_an_application do |app|
      command = app.stop(AgentHookStopLimitSpec::FIRST_STOP).errors.lines.last
      app.compile_with("In src/app.cr:2:1\nError: the next one\n")
      app.run(["/bin/sh", "-c", command], "").message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:2:1: the next one"))

      app.compile_with("", status: 0_u8)
      app.run(["/bin/sh", "-c", command], "").should eq(AgentHookStopLimitSpec::HookRun.new(0, "", ""))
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
        app.compile_with("In src/app.cr:1:1\nError: broken #{String.new(bytes)}\n")

        app.stop(AgentHookStopLimitSpec::LATER_STOP).message.should eq(AgentHookStopLimitSpec.message_for("src/app.cr:1:1: broken #{readable}"))
      end
    end
  end

  {
    "a macro"                                         => {"Showing last frame. Use --error-trace for full trace.\n\nThere was a problem expanding macro 'm'\n\nCode in src/app.cr:4:1\n\n 4 | m\n     ^\nCalled macro defined in src/app.cr:1:1\n\n 1 | macro m\n\nWhich expanded to:\n\n > 1 | foo_x\n       ^----\nError: undefined local variable or method 'foo_x' for top-level\n", "src/app.cr:4:1: undefined local variable or method 'foo_x' for top-level"},
    "a macro inside a macro"                          => {"There was a problem expanding macro 'm'\n\nCode in macro 'n'\n\n 1 | m\n     ^\nCalled macro defined in src/app.cr:1:1\n\n 1 | macro m\n\nError: undefined constant Missing\n", "src/app.cr:1:1: undefined constant Missing"},
    "a text that starts on the next line"             => {"In src/app.cr:4:1\n\n 4 | m\n     ^\nError: \n\nsecond line\nthird line\n", "src/app.cr:4:1: second line"},
    "an error without a text"                         => {"In src/app.cr:4:1\nError: \n", "In src/app.cr:4:1"},
    "an error trace"                                  => {"In src/app.cr:9:1\nError: while requiring \"./b\"\n\nIn src/b.cr:5:1\nError: instantiating 'b()'\n\nIn src/b.cr:2:3\nError: undefined constant Missing\n", "src/b.cr:2:3: undefined constant Missing"},
    "an error that reads like a step of a trace"      => {"In src/app.cr:1:4\nError: instantiating Widget requires a key\n", "src/app.cr:1:4: instantiating Widget requires a key"},
    "an error without a place that reads like a step" => {"Error: while requiring a key\n", "while requiring a key"},
    "a trace whose last error reads like a step"      => {"In src/app.cr:9:1\nError: instantiating 'b()'\n\nIn src/b.cr:2:3\nError: instantiating Widget requires a key\n", "src/b.cr:2:3: instantiating Widget requires a key"},
    "a trace into a macro inside a macro"             => {"In src/app.cr:9:1\nError: instantiating 'b()'\n\nCode in macro 'n'\nCalled macro defined in src/b.cr:1:1\n\nError: undefined constant Missing\n", "src/b.cr:1:1: undefined constant Missing"},
    "an error after a warning"                        => {"In src/app.cr:4:1\nWarning: Deprecated old.\n\nError: can't find file './db'\n", "can't find file './db'"},
    "a file with a space in its name"                 => {"In src/parts price.cr:2:1\nError: expecting identifier 'end', not 'EOF'\n", "src/parts price.cr:2:1: expecting identifier 'end', not 'EOF'"},
    "an error without a place"                        => {"Error: can't find file './db'\n", "can't find file './db'"},
    "lines that end with CR LF"                       => {"In src/app.cr:2:1\r\nError: missing\r\n", "src/app.cr:2:1: missing"},
    "two errors"                                      => {"In src/app.cr:1:1\nError: first\nIn src/app.cr:2:1\nError: second\n", "src/app.cr:1:1: first"},
    "words that no compiler wrote"                    => {"\n  \nBus error\ncore dumped\n", "Bus error"},
    "quotes and backslashes"                          => {"In src/app.cr:1:1\nError: expected \"a\\n\"\tnot 'é'\n", "src/app.cr:1:1: expected \"a\\n\"\tnot 'é'"},
  }.each do |kind, (output, error)|
    it "names the first error of #{kind}" do
      AgentHookStopLimitSpec.with_an_application do |app|
        app.compile_with(output)

        app.stop(AgentHookStopLimitSpec::FIRST_STOP).should eq(AgentHookStopLimitSpec.sent_back_with(output))
        app.stop(AgentHookStopLimitSpec::LATER_STOP).message.should eq(AgentHookStopLimitSpec.message_for(error))
      end
    end
  end

  {"" => "nothing", " \n\t\n" => "only blanks"}.each do |output, kind|
    it "says so when the compiler prints #{kind}" do
      AgentHookStopLimitSpec.with_an_application do |app|
        app.compile_with(output, status: 11_u8)
        message = "The compiler stopped with status 11 and no message."

        app.stop(AgentHookStopLimitSpec::FIRST_STOP).should eq(AgentHookStopLimitSpec.sent_back_with("#{message}\n"))
        app.stop(AgentHookStopLimitSpec::LATER_STOP).message.should eq(AgentHookStopLimitSpec.message_for(message))
      end
    end
  end

  it "names a compiler that cannot start" do
    AgentHookStopLimitSpec.with_an_application do |app|
      app.stop(AgentHookStopLimitSpec::FIRST_STOP, compiler: "/no/such/compiler").status.should eq(2)
      app.stop(AgentHookStopLimitSpec::LATER_STOP, compiler: "/no/such/compiler").message.should contain("/no/such/compiler")
    end
  end
end
