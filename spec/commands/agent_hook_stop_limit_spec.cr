require "../amber_cli_spec"
require "../support/agent_hook_messages"
require "../../src/amber_cli/commands/setup_agent_command"

private DIAGNOSTIC = "In src/app.cr:1:4\nError:\n\nError: instantiating Widget requires a key\n"
private RETRY      = {2_u8, "", "#{DIAGNOSTIC}\n#{AgentHookMessages::REPAIR}"}
private FINISH     = {0_u8, %({"systemMessage":"The app does not compile. To read the errors, run this in the app: sh .amber/amber-agent-hook errors"}\n), ""}
private SILENT     = {0_u8, "", ""}

private def with_stop_hook(& : ->) : Nil
  SpecHelper.within_temp_directory do
    Dir.mkdir_p(".amber")
    script = AmberCLI::Commands::SetupAgentCommand::AGENT_HOOK_SCRIPT.gsub("__AMBER_MAIN__", "src/app.cr")
    File.write(".amber/amber-agent-hook", script)
    File.write("compiler", <<-SH, perm: 0o755)
      #!/bin/sh
      cat > build_input
      echo 'Error: printed by a macro'
      cat diagnostic >&2
      exit "$BUILD_EXIT"
      SH
    Dir.mkdir("programs")
    File.write("programs/mktemp", <<-SH, perm: 0o755)
      #!/bin/sh
      path=$(#{Process.find_executable("mktemp")} "$@") || exit
      printf '%s' "$path" > report_path
      printf '%s\\n' "$path"
      SH
    File.write("report_path", "")
    File.write("build_input", "")
    File.write("input", "")
    File.write("diagnostic", "")
    list_of_files = Dir.glob("**/*", match: File::MatchOptions::All).sort
    yield
    Dir.glob("**/*", match: File::MatchOptions::All).sort.should eq(list_of_files)
  end
end

private def run_check(mode : String, payload : String = "", diagnostic : String = DIAGNOSTIC, status : UInt8 = 1_u8, compiler : String = "./compiler", tmpdir : String? = File.expand_path("hook tmp")) : Tuple(UInt8, String, String)
  output = IO::Memory.new
  errors = IO::Memory.new
  Dir.mkdir("hook tmp")
  environment = {"CRYSTAL" => compiler, "TMPDIR" => tmpdir, "LC_ALL" => "en_US.UTF-8", "BUILD_EXIT" => status.to_s, "PATH" => "#{File.expand_path("programs")}:#{ENV["PATH"]}"}
  File.write("diagnostic", diagnostic)
  File.write("input", payload)
  File.open("input") do |input|
    result = Process.run("/bin/sh", [".amber/amber-agent-hook", mode], input: input, output: output, error: errors, env: environment)
    Dir.children("hook tmp").should be_empty
    Dir.delete("hook tmp")
    input.gets_to_end.should eq(payload) if mode == "errors"
    {result.exit_code.to_u8, output.to_s, errors.to_s}
  end
end

private def expect_report(diagnostic : String, separator : String) : Nil
  run_check("stop", AgentHookMessages::FIRST_STOP, diagnostic).should eq({2_u8, "", "#{diagnostic}#{separator}#{AgentHookMessages::REPAIR}"})
  run_check("errors", "", diagnostic).should eq({1_u8, "", diagnostic})
end

private def expect_no_build_while_unreadable(permission : UInt16) : Nil
  failure = {1_u8, "", "Cannot read #{File.expand_path(".amber.yml")}.\n"}
  File.write("report_path", "")
  File.write("build_input", "")
  {0_u8, 1_u8}.each do |status|
    { {"stop", AgentHookMessages::FIRST_STOP}, {"stop", "{}"}, {"errors", ""} }.each do |mode, payload|
      File.chmod(".amber.yml", permission)
      run_check(mode, payload, status: status).should eq(failure)
    end
  end
  {File.read("report_path"), File.read("build_input")}.should eq({"", ""})
end

# What each program sent at the end of a turn (Claude Code 2.1.358, Codex 0.180.0),
# with other folders and ids. IS_CONTINUED stands for the value of the flag.
private LIST_OF_AGENT_PROGRAMS = {
  "Claude Code" => %({"session_id":"096caa2c-6261-4f8b-b471-f5abbf9a0b0b","transcript_path":"/home/me/.claude/projects/shop/096caa2c.jsonl","cwd":"/home/me/shop","prompt_id":"7149c5f6-8f19-4377-a5fa-3fe7f36d8afd","permission_mode":"auto","effort":{"level":"medium"},"model":"claude-opus-5-6","context_window":{"context_window_size":1000000},"hook_event_name":"Stop","stop_hook_active":IS_CONTINUED,"last_assistant_message":"hello","background_tasks":[],"session_crons":[]}\n),
  "Codex"       => %({"session_id":"01a2c001-7a9c-74e1-b037-4a6f0a75ed09","turn_id":"01a2c001-7e60-76e0-b6b3-d3e686e8f20b","transcript_path":"/home/me/.codex/sessions/2026/12/28/rollout.jsonl","cwd":"/home/me/shop","hook_event_name":"Stop","model":"gpt-6.3-astra","permission_mode":"bypassPermissions","stop_hook_active":IS_CONTINUED,"last_assistant_message":"hello"}),
}

describe "amber-agent-hook stop" do
  LIST_OF_AGENT_PROGRAMS.each do |program, payload|
    it "sends #{program} back once per broken turn and stays silent on sound turns" do
      with_stop_hook do
        first = payload.sub("IS_CONTINUED", "false")
        later = payload.sub("IS_CONTINUED", "true")
        2_u8.times do
          run_check("stop", first).should eq(RETRY)
          run_check("stop", later).should eq(FINISH)
          run_check("stop", later, "Error: another\n").should eq(FINISH)
        end
        2_u8.times do
          {first, later, later}.each do |stop|
            run_check("stop", stop, "Warning: old\n", 0_u8).should eq(SILENT)
          end
        end
      end
    end

    it "checks the current build when the app breaks or is repaired between #{program} stops" do
      with_stop_hook do
        first = payload.sub("IS_CONTINUED", "false")
        later = payload.sub("IS_CONTINUED", "true")
        run_check("stop", first, "", 0_u8).should eq(SILENT)
        run_check("stop", later).should eq(FINISH)
        run_check("stop", first).should eq(RETRY)
        run_check("stop", later, "", 0_u8).should eq(SILENT)
      end
    end
  end

  {
    %({"stop_hook_active":false})                                                        => RETRY,
    %({"stop_hook_active":true})                                                         => FINISH,
    "{}"                                                                                 => FINISH,
    ""                                                                                   => FINISH,
    %({"last_assistant_message":"\\"stop_hook_active\\":false","stop_hook_active":true}) => FINISH,
    %({"last_assistant_message":"\\"stop_hook_active\\":true","stop_hook_active":false}) => RETRY,
    %({"last_assistant_message":"\\"stop_hook_active\\":false"})                         => FINISH,
    %({"stop_hook_active" \n\t: \r\n false })                                            => RETRY,
    %({"stop_hook_active":"false"})                                                      => FINISH,
    %({"stop_hook_active":false)                                                         => FINISH,
    %({"stop_hook_active":falsehood})                                                    => FINISH,
    %({"stop_hook_active":true,"stop_hook_active":false})                                => FINISH,
    %({"stop_hook_active":false,\n"stop_hook_active" : true})                            => FINISH,
  }.each do |payload, expected|
    it "reads the flag in #{payload.inspect}" do
      with_stop_hook { run_check("stop", payload).should eq(expected) }
    end
  end

  {"", " \n\t\n"}.each do |blank|
    it "reports the compiler status for #{blank.inspect}" do
      with_stop_hook do
        message = "The compiler stopped with status 11 and no message.\n"
        run_check("stop", AgentHookMessages::FIRST_STOP, blank, 11_u8).should eq({2_u8, "", "#{message}\n#{AgentHookMessages::REPAIR}"})
        run_check("stop", "{}", blank, 11_u8).should eq(FINISH)
        run_check("errors", "", blank, 11_u8).should eq({1_u8, "", message})
      end
    end
  end

  it "names the compiler that cannot start" do
    with_stop_hook do
      missing = "/no/such/compiler"
      message = "Compiler not found: /no/such/compiler\n"
      run_check("stop", AgentHookMessages::FIRST_STOP, compiler: missing).should eq({2_u8, "", "#{message}\n#{AgentHookMessages::REPAIR}"})
      run_check("stop", "{}", compiler: missing).should eq(FINISH)
      run_check("errors", compiler: missing).should eq({1_u8, "", message})
    end
  end
end

describe "amber-agent-hook errors" do
  it "keeps an embedded zero byte distinct from its absence" do
    with_stop_hook do
      expect_report("Error: a\0b\n", "\n")
      expect_report("Error: ab\n", "\n")
    end
  end

  it "treats a single zero byte as the entire diagnostic" do
    with_stop_hook { expect_report("\0", "\n\n") }
  end

  it "preserves all 1,500,000 bytes without a final newline" do
    with_stop_hook { expect_report("Error: " + "x" * 1_499_993, "\n\n") }
  end

  it "preserves all 1,500,000 bytes including the final newline" do
    with_stop_hook { expect_report("Error: " + "x" * 1_499_992 + "\n", "\n") }
  end

  it "adds a newline to a short unterminated error only before the repair instructions" do
    with_stop_hook { expect_report("Error: ab", "\n\n") }
  end

  it "reads only the last byte to see whether the error ends its line" do
    with_stop_hook do
      expect_report("Error: ab\n\n", "\n")
      expect_report("Error: a\nb", "\n\n")
    end
  end

  it "keeps an error that starts with a byte outside UTF-8" do
    with_stop_hook { expect_report("\xFFError\n", "\n") }
  end

  it "names the missing temporary directory and exits with status 1" do
    with_stop_hook do
      missing = File.expand_path("hook tmp/missing")
      failure = {1_u8, "", "Cannot create a temporary file in #{missing}.\n"}
      run_check("stop", AgentHookMessages::FIRST_STOP, tmpdir: missing).should eq(failure)
      run_check("errors", tmpdir: missing).should eq(failure)
    end
  end

  it "preserves an empty line after Error: and every following line" do
    with_stop_hook do
      diagnostic = "Error:\n\nError: instantiating Widget requires a key\ntrailer\n"
      run_check("stop", AgentHookMessages::FIRST_STOP, diagnostic).should eq({2_u8, "", "#{diagnostic}\n#{AgentHookMessages::REPAIR}"})
      run_check("errors", "", diagnostic).should eq({1_u8, "", diagnostic})
    end
  end

  it "prints the entire multiline error without a payload and leaves stdin unread" do
    with_stop_hook do
      run_check("errors").should eq({1_u8, "", DIAGNOSTIC})
      run_check("errors", "unread", "Error:\n\nError: while requiring a key\n\n").should eq({1_u8, "", "Error:\n\nError: while requiring a key\n\n"})
      run_check("errors", "", "Warning: old\n", 0_u8).should eq(SILENT)
    end
  end

  it "lists errors in the usage line" do
    with_stop_hook do
      run_check("unknown").should eq({2_u8, "", "Usage: amber-agent-hook check|session|pre|post|stop|errors\n"})
    end
  end

  {"HUP", "INT", "TERM"}.each do |signal|
    it "exits with status 1 and removes its file after #{signal}" do
      with_stop_hook do
        File.write("compiler", "#!/bin/sh\nkill -s #{signal} $PPID\n")
        run_check("errors").should eq({1_u8, "", ""})
      end
    end
  end

  it "keeps its file in TMPDIR, or in /tmp when TMPDIR is unset or empty, and removes it" do
    with_stop_hook do
      chosen = File.expand_path("hook tmp")
      { {nil, "/tmp"}, {"", "/tmp"}, {chosen, chosen} }.each do |tmpdir, folder|
        run_check("errors", tmpdir: tmpdir).should eq({1_u8, "", DIAGNOSTIC})
        report = File.read("report_path")
        File.dirname(report).should eq(folder)
        File.exists?(report).should be_false
      end
    end
  end

  {
    "web"  => "require \"./src/app.cr\"\nrequire \"./src/**\"\n",
    "game" => "require \"./src/app.cr\"\n",
  }.each do |type, build_input|
    it "names an unreadable .amber.yml of a #{type} app before it builds, also when only the read itself fails" do
      with_stop_hook do
        Dir.mkdir("src")
        File.write(".amber.yml", "type: #{type}\n", perm: 0o400)
        run_check("errors").should eq({1_u8, "", DIAGNOSTIC})
        File.read("build_input").should eq(build_input)
        expect_no_build_while_unreadable(0o000_u16)

        File.write("programs/grep", <<-SH, perm: 0o755)
          #!/bin/sh
          for file; do :; done
          [ "$file" != .amber.yml ] || chmod 000 .amber.yml
          exec #{Process.find_executable("grep")} "$@"
          SH
        expect_no_build_while_unreadable(0o400_u16)
        File.delete("programs/grep")
        File.delete(".amber.yml")
        Dir.delete("src")
      end
    end
  end

  it "loads only the main file of a web app without src, and of an app without .amber.yml" do
    with_stop_hook do
      File.write(".amber.yml", "type: web\n")
      run_check("errors").should eq({1_u8, "", DIAGNOSTIC})
      File.read("build_input").should eq("require \"./src/app.cr\"\n")
      File.delete(".amber.yml")
      Dir.mkdir("src")
      run_check("errors").should eq({1_u8, "", DIAGNOSTIC})
      File.read("build_input").should eq("require \"./src/app.cr\"\n")
      Dir.delete("src")
    end
  end
end
