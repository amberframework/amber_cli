require "../amber_cli_spec"
require "../../src/amber_cli/git/run_git"
require "../../src/amber_cli/agent/find_agent_hook_ignore_rules"
require "../../src/amber_cli/commands/setup_agent_command"
require "../../src/amber_cli/commands/check_amber_agent_setup_command"

module RunGitSpec
  # A stand-in for Git that writes its process id and then waits.
  def self.stalled_git(folder_path : String) : String
    script_path = File.join(folder_path, "stalled-git")
    File.write(script_path, "#!/bin/sh\necho $$ > #{File.join(folder_path, "process-id")}\nexec sleep 60\n", perm: 0o755)
    script_path
  end

  # Runs the block on one thread, as `amber` runs. With CRYSTAL_WORKERS the spec runner has more,
  # and another one could collect Git between two KILLs.
  def self.on_one_thread(&)
    context = Fiber::ExecutionContext.default
    number_of_threads = context.capacity
    context.resize(1)
    yield
  ensure
    context.resize(number_of_threads) if context && number_of_threads
  end

  # The operating system takes a moment to collect a program that was ended.
  def self.was_ended?(folder_path : String, id_file : String = "process-id") : Bool
    process_id = File.read(File.join(folder_path, id_file)).strip.to_i64
    100.times do
      return true unless Process.exists?(process_id)
      sleep 20.milliseconds
    end
    false
  end

  # Cleans up a surviving test helper even when an assertion fails.
  def self.end_child(folder_path : String) : Nil
    path = File.join(folder_path, "child-id")
    return unless File.file?(path)

    child = File.read(path).strip.to_i64
    Process.signal(:kill, child) if Process.exists?(child)
  end

  # Single steps of a run, for a process or a stream that the test hands in.
  class SingleSteps < AmberCLI::Git::RunGit
    def initialize
      super(Dir.current, [] of String)
    end

    def collect(process : Process) : AmberCLI::Git::RunGit::Answer
      collect_answer(process, Channel(AmberCLI::Git::RunGit::Answer?).new(3), Channel(IO::Error?).new(2))
    end

    def read(stream : IO::FileDescriptor, events : Channel(AmberCLI::Git::RunGit::Answer?)) : IO::Error?
      read_pipe(stream, IO::Memory.new, events)
    end

    def end_git(process : Process) : Nil
      stop(process)
    end
  end

  # A run that notes before each KILL whether the system still keeps Git's number. A
  # *surviving* helper is one that every KILL missed: only Git itself gets them.
  class WatchedKills < AmberCLI::Git::RunGit
    getter list_of_kept_numbers = [] of Bool

    def initialize(folder_path : String, git_command : String, @surviving : Bool = false)
      super(folder_path, ["status"], git_command, 2.seconds)
    end

    def perform : Answer
      RunGitSpec.on_one_thread { super }
    end

    private def kill_group(process : Process) : Errno
      @list_of_kept_numbers << Process.exists?(process.pid)
      return super unless @surviving
      process.terminate(graceful: false)
      Errno::NONE
    end
  end

  # A run whose Git is ended at the time limit. Both readers then end, with *reader_error*
  # when one is given. Without *is_collected* the system never says that Git is gone.
  class EndedAtTheLimit < AmberCLI::Git::RunGit
    def initialize(*, @reader_error : IO::Error? = nil, @is_collected : Bool = true)
      super(Dir.current, ["60"], "sleep", 100.milliseconds)
    end

    private def collect_answer(process : Process, events : Channel(Answer?), stream_ends : Channel(IO::Error?)) : Answer
      process.wait
      stream_ends.send(@reader_error)
      stream_ends.send(nil)
      Channel(Nil).new.receive unless @is_collected
      Answer.new(AmberCLI::Git::RunGit::Ending::Worked)
    end
  end
end

describe AmberCLI::Git::RunGit do
  it "limits each Git call to 30 seconds" do
    AmberCLI::Git::RunGit::TIME_LIMIT.should eq(30.seconds)
  end

  it "clears every name that the installed Git calls local to a repository" do
    list_of_names = SpecHelper.git(Dir.current, "rev-parse", "--local-env-vars").lines
    list_of_names.should contain("GIT_INDEX_FILE")

    (list_of_names - AmberCLI::Git::RunGit::ENVIRONMENT.keys).should be_empty
    AmberCLI::Git::RunGit::ENVIRONMENT.values.compact.should be_empty
    AmberCLI::Git::RunGit::ENVIRONMENT.has_key?("GIT_INTERNAL_SUPER_PREFIX").should be_true
  end

  it "leaves the person's own two choices about the upward search" do
    AmberCLI::Git::RunGit::ENVIRONMENT.has_key?("GIT_CEILING_DIRECTORIES").should be_false
    AmberCLI::Git::RunGit::ENVIRONMENT.has_key?("GIT_DISCOVERY_ACROSS_FILESYSTEM").should be_false
  end

  describe "#perform" do
    it "keeps what Git wrote, its words and its status, in the folder it is given" do
      SpecHelper.within_temp_directory do |temp_dir|
        speaking_git = File.join(temp_dir, "speaking-git")
        File.write(speaking_git, "#!/bin/sh\npwd -P\necho ' words ' >&2\nexit $1\n", perm: 0o755)
        folder_path = File.join(File.realpath(temp_dir), "folder")
        Dir.mkdir(folder_path)
        {"0" => AmberCLI::Git::RunGit::Ending::Worked, "1" => AmberCLI::Git::RunGit::Ending::Failed}.each do |status, ending|
          AmberCLI::Git::RunGit.new(folder_path, [status], speaking_git).perform
            .should eq(AmberCLI::Git::RunGit::Answer.new(ending, "#{folder_path}\n", "words", status.to_i32))
        end
      end
    end

    it "distinguishes a denied launch from a program that returns 127" do
      SpecHelper.within_temp_directory do |temp_dir|
        script = File.join(temp_dir, "person's git")
        File.write(script, "#!/bin/sh\n", perm: 0o644)
        AmberCLI::Git::RunGit.new(temp_dir, ["status"], script).perform.should eq(
          AmberCLI::Git::RunGit::Answer.new(:failed, words: "Error executing process: '#{script}': Permission denied"))
        script = File.join(temp_dir, "working git")
        File.write(script, "#!/bin/sh\necho \"$1\" >&2\nexit 127\n", perm: 0o755)
        AmberCLI::Git::RunGit.new(temp_dir, ["person's files"], script).perform.should eq(
          AmberCLI::Git::RunGit::Answer.new(:failed, words: "person's files", exit_code: 127))
      end
    end

    context "at the boundary: Git ends shortly before the time limit" do
      it "waits for its answer" do
        SpecHelper.within_temp_directory do |temp_dir|
          slow_git = File.join(temp_dir, "slow-git")
          File.write(slow_git, "#!/bin/sh\nsleep 1\necho late\n", perm: 0o755)

          AmberCLI::Git::RunGit.new(temp_dir, ["status"], slow_git, 20.seconds).perform.output.should eq("late\n")
        end
      end
    end

    it "gives Git none of the two values that start its own session" do
      SpecHelper.within_temp_directory do |temp_dir|
        script = File.join(temp_dir, "printing-git")
        File.write(script, "#!/bin/sh\nenv\n", perm: 0o755)

        output = AmberCLI::Git::RunGit.new(temp_dir, ["status"], script).perform.output
        output.should contain("PATH=")
        output.should_not contain("AMBER_GIT_")
      end
    end

    it "starts a Git command only for its own parent, not for values that another process left" do
      SpecHelper.within_temp_directory do |temp_dir|
        marker_path = File.join(temp_dir, "started")
        {Process.ppid => false, Process.pid => true}.each do |parent_id, is_started|
          environment = {"AMBER_GIT_PARENT" => parent_id.to_s, "AMBER_GIT_INVOCATION" => Process.quote(["touch", marker_path])}
          Process.run(Process.executable_path.to_s, ["-e", "no example has this name"], env: environment).success?.should be_true
          File.exists?(marker_path).should eq(is_started)
        end
      end
    end

    it "leaves a helper running when Git finishes and the helper closed its output" do
      SpecHelper.within_temp_directory do |temp_dir|
        script = File.join(temp_dir, "starting-git")
        File.write(script, "#!/bin/sh\nsleep 60 >/dev/null 2>&1 &\necho $! > child-id\n", perm: 0o755)
        AmberCLI::Git::RunGit.new(temp_dir, ["status"], script, 2.seconds).perform.ending.worked?.should be_true
        Process.exists?(File.read(File.join(temp_dir, "child-id")).strip.to_i64).should be_true
      ensure
        RunGitSpec.end_child(temp_dir) if temp_dir
      end
    end

    {"stdout" => 1, "stderr" => 2}.each do |stream, descriptor|
      it "keeps 1 MiB of #{stream} and stops Git on the next byte" do
        SpecHelper.within_temp_directory do |temp_dir|
          script = File.join(temp_dir, "verbose-git")
          File.write(script, "#!/bin/sh\necho $$ > process-id\nruby --disable-gems -e 'print \"x\" * ARGV.first.to_i' \"$1\" >&#{descriptor}\n$2\n", perm: 0o755)
          full = "x" * 1_048_576
          answer = AmberCLI::Git::RunGit.new(temp_dir, ["1048576", "true"], script).perform
          answer.ending.worked?.should be_true
          (descriptor == 1 ? answer.output : answer.words).should eq(full)

          answer = AmberCLI::Git::RunGit.new(temp_dir, ["1048577", "sleep 60"], script, 4.seconds).perform
          answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "Git exceeded the 1048576-byte limit on a single output stream"))
          RunGitSpec.was_ended?(temp_dir).should be_true
        end
      end
    end

    # Git is then dead and for a moment not collected, which macOS reports as an error.
    it "answers when Git passes the output limit and ends by itself" do
      SpecHelper.within_temp_directory do |temp_dir|
        ending_git = File.join(temp_dir, "ending-git")
        File.write(ending_git, "#!/bin/sh\nexec head -c 1048577 /dev/zero\n", perm: 0o755)
        20.times do
          AmberCLI::Git::RunGit.new(temp_dir, ["check-ignore"], ending_git).perform.words.should eq(
            "Git exceeded the 1048576-byte limit on a single output stream")
        end
      end
    end

    it "reports a stream that cannot be read, also when Git itself worked, and collects Git first" do
      process = Process.new("git", ["--version"], output: :pipe, error: :pipe)
      process.output.close
      RunGitSpec::SingleSteps.new.collect(process)
        .should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "Closed stream"))
      process.error.closed?.should be_true # Collecting Git closes its streams.
    end

    # On one scheduler, as `amber` has. The file is always readable, like the output of a Git
    # that never stops writing. Closing it stands for the end of Git.
    it "lets Git be stopped before it reads on past the output limit" do
      SpecHelper.within_temp_directory do |temp_dir|
        path = File.join(temp_dir, "output")
        File.write(path, "x" * 1_048_577)
        stream = File.open(path)
        events = Channel(AmberCLI::Git::RunGit::Answer?).new(3)
        results = Channel(IO::Error?).new(1)
        Fiber::ExecutionContext::Concurrent.new("one scheduler").spawn do
          spawn do
            events.receive
            stream.close
          end
          results.send(RunGitSpec::SingleSteps.new.read(stream, events))
        end
        results.receive.try(&.message).should eq("Closed stream")
      ensure
        stream.try(&.close)
      end
    end

    it "reports the first error of a reader when Git is ended at the time limit" do
      RunGitSpec::EndedAtTheLimit.new(reader_error: IO::Error.new("the stream broke")).perform
        .should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "the stream broke"))
    end

    it "says first that Git did not stop when the system does not collect it within 2 seconds" do
      RunGitSpec::EndedAtTheLimit.new(reader_error: IO::Error.new("the stream broke"), is_collected: false).perform
        .should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "Git did not stop within 2 s after its limit"))
    end

    # The first KILL ends this Git. The system would collect it at the next turn of another
    # fiber and could then give its number away.
    it "keeps Git's number taken until the third KILL has gone out" do
      SpecHelper.within_temp_directory do |temp_dir|
        run = RunGitSpec::WatchedKills.new(temp_dir, RunGitSpec.stalled_git(temp_dir))
        run.perform.words.should eq("it did not finish within 2 s and was ended")
        run.list_of_kept_numbers.should eq([true, true, true])
        RunGitSpec.was_ended?(temp_dir).should be_true
      end
    end

    it "says that a program may still be running when one outlives every KILL and holds the output" do
      SpecHelper.within_temp_directory do |temp_dir|
        script = File.join(temp_dir, "starting-git")
        File.write(script, "#!/bin/sh\nsleep 60 &\necho $! > child-id\nexec sleep 60\n", perm: 0o755)
        RunGitSpec::WatchedKills.new(temp_dir, script, surviving: true).perform.should eq(AmberCLI::Git::RunGit::Answer.new(:failed,
          words: "it did not finish within 2 s and its output is still open; Git or a program it started may still be running"))
        Process.exists?(File.read(File.join(temp_dir, "child-id")).to_i64).should be_true
      ensure
        RunGitSpec.end_child(temp_dir) if temp_dir
      end
    end

    it "ends Git alone when it has no group of its own yet" do
      process = Process.new("sleep", ["60"])
      RunGitSpec::SingleSteps.new.end_git(process)
      process.wait.exit_signal?.should eq(Signal::KILL)
    ensure
      process.terminate(graceful: false) if process && process.exists?
    end

    it "reports both the byte limit and a detached helper holding only the stream that passed it" do
      SpecHelper.within_temp_directory do |temp_dir|
        script = File.join(temp_dir, "verbose-git")
        File.write(script, <<-SH, perm: 0o755)
          #!/bin/sh
          ruby --disable-gems -e 'Process.setsid; File.write("child-id", $$); STDERR.reopen(File::NULL); print "x" * 1048577; STDOUT.flush; sleep 60' &
          wait
          SH
        answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], script, 4.seconds).perform
        answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed,
          words: "Git exceeded the 1048576-byte limit on a single output stream and its output is still open; Git or a program it started may still be running"))
        Process.exists?(File.read("child-id").to_i64).should be_true
      ensure
        RunGitSpec.end_child(temp_dir) if temp_dir
      end
    end

    it "reports both the byte limit and a detached helper holding only stderr" do
      SpecHelper.within_temp_directory do |temp_dir|
        script = File.join(temp_dir, "verbose-git")
        File.write(script, <<-SH, perm: 0o755)
          #!/bin/sh
          ruby --disable-gems -e 'Process.setsid; File.write("child-id", $$); print "x" * 1048577; STDOUT.reopen(File::NULL); sleep 60' &
          wait
          SH
        answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], script, 4.seconds).perform
        answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed,
          words: "Git exceeded the 1048576-byte limit on a single output stream and its output is still open; Git or a program it started may still be running"))
        Process.exists?(File.read("child-id").to_i64).should be_true
      ensure
        RunGitSpec.end_child(temp_dir) if temp_dir
      end
    end

    context "just past the boundary: Git stalls, is ended by a signal, or is not there" do
      it "ends a stalled Git at the time limit" do
        SpecHelper.within_temp_directory do |temp_dir|
          answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], RunGitSpec.stalled_git(temp_dir), 2.seconds).perform

          answer.ending.worked?.should be_false
          answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "it did not finish within 2 s and was ended"))
          RunGitSpec.was_ended?(temp_dir).should be_true
        end
      end

      it "answers at the time limit when Git has gone and a program it started still holds its output" do
        SpecHelper.within_temp_directory do |temp_dir|
          leaving_git = File.join(temp_dir, "leaving-git")
          File.write(leaving_git, "#!/bin/sh\necho $$ > #{File.join(temp_dir, "process-id")}\nsleep 60 &\necho $! > #{File.join(temp_dir, "child-id")}\n", perm: 0o755)
          started_at = Time.instant

          answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], leaving_git, 2.seconds).perform

          (2.seconds..7.seconds).should contain(Time.instant - started_at)
          answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "it did not finish within 2 s and was ended"))
          RunGitSpec.was_ended?(temp_dir).should be_true
          RunGitSpec.was_ended?(temp_dir, "child-id").should be_true
          AmberCLI::Git::RunGit.new(temp_dir, ["--version"]).perform.output.should start_with("git version ")
        ensure
          RunGitSpec.end_child(temp_dir) if temp_dir
        end
      end

      it "says that Git was ended when a program in a session of its own lets go of the output within the wait" do
        SpecHelper.within_temp_directory do |temp_dir|
          # The helper holds both streams until Git is gone, and closes them then. Its
          # parent changes at that moment, which is how it notices.
          leaving_git = File.join(temp_dir, "leaving-git")
          File.write(leaving_git, <<-SH, perm: 0o755)
            #!/bin/sh
            echo $$ > process-id
            ruby --disable-gems -e '
              Process.setsid
              File.write("child-id", $$)
              sleep 0.001 while Process.ppid == ARGV.first.to_i
              File.write("held-until-git-was-gone", "yes")
              STDOUT.reopen(File::NULL)
              STDERR.reopen(File::NULL)
              sleep 60' $$ &
            exec sleep 60
            SH

          answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], leaving_git, 3.seconds).perform

          File.read(File.join(temp_dir, "held-until-git-was-gone")).should eq("yes")
          Process.exists?(File.read(File.join(temp_dir, "child-id")).to_i64).should be_true
          answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "it did not finish within 3 s and was ended"))
          RunGitSpec.was_ended?(temp_dir).should be_true
        ensure
          RunGitSpec.end_child(temp_dir) if temp_dir
        end
      end

      # A helper in a session of its own holds the output until after Git is gone. Git
      # passes its output limit only once that helper is ready, however slow it starts.
      it "gives the ordinary answer when the output ends late" do
        SpecHelper.within_temp_directory do |temp_dir|
          leaving_git = File.join(temp_dir, "leaving-git")
          File.write(leaving_git, <<-SH, perm: 0o755)
            #!/bin/sh
            ruby --disable-gems -e '
              Process.setsid
              File.write("child-id", $$)
              sleep 60' &
            echo $$ > process-id
            until [ -s child-id ]; do sleep 0.01; done
            head -c 1048577 /dev/zero
            exec sleep 60
            SH
          is_helper_ended = false
          spawn do
            while !File.exists?("process-id") || File.empty?("process-id")
              sleep 1.millisecond
            end
            process_id = File.read("process-id").to_i64
            while Process.exists?(process_id)
              sleep 1.millisecond
            end
            helper_id = File.read("child-id").to_i64
            sleep 500.milliseconds
            is_helper_ended = true
            Process.signal(:kill, helper_id)
          end

          answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], leaving_git).perform

          is_helper_ended.should be_true
          answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "Git exceeded the 1048576-byte limit on a single output stream"))
        ensure
          RunGitSpec.end_child(temp_dir) if temp_dir
        end
      end

      it "answers at the time limit when a program in a session of its own still holds Git's output" do
        SpecHelper.within_temp_directory do |temp_dir|
          leaving_git = File.join(temp_dir, "leaving-git")
          File.write(leaving_git, "#!/bin/sh\nruby --disable-gems -e 'Process.setsid; File.write(\"child-id\", $$); sleep 60' &\n", perm: 0o755)

          answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], leaving_git, 3.seconds).perform

          Process.exists?(File.read(File.join(temp_dir, "child-id")).to_i64).should be_true
          answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "it did not finish within 3 s and its output is still open; Git or a program it started may still be running"))
        ensure
          RunGitSpec.end_child(temp_dir) if temp_dir
        end
      end

      it "answers without a status" do
        SpecHelper.within_temp_directory do |temp_dir|
          ended_git = File.join(temp_dir, "ended-git")
          File.write(ended_git, "#!/bin/sh\nkill -9 $$\n", perm: 0o755)

          AmberCLI::Git::RunGit.new(temp_dir, ["status"], ended_git).perform.should eq(AmberCLI::Git::RunGit::Answer.new(:failed))
          AmberCLI::Git::RunGit.new(temp_dir, ["status"], File.join(temp_dir, "no-git")).perform.should eq(AmberCLI::Git::RunGit::Answer.new(:missing))
        end
      end
    end
  end
end

describe AmberCLI::Agent::FindAgentHookIgnoreRules do
  describe "#perform" do
    it "takes Git's answer about the given folder, from a rule in Git's own exclude file" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        Dir.mkdir(project_path)
        SpecHelper.git(project_path, "init", "--quiet")
        File.write(File.join(project_path, ".git", "info", "exclude"), "*.json\n")

        AmberCLI::Agent::FindAgentHookIgnoreRules.new(project_path).perform.map(&.matching_line)
          .should eq([".git/info/exclude:1:*.json", ".git/info/exclude:1:*.json"])
      end
    end

    context "at the boundary: Git says that no rule matches" do
      it "takes that answer too, and reads the files alone only without one" do
        SpecHelper.within_temp_directory do |temp_dir|
          File.write(File.join(temp_dir, ".gitignore"), ".codex/\n")
          {"1" => [] of String, "128" => [".gitignore:1:.codex/"]}.each do |status, list_of_rules|
            git_command = File.join(temp_dir, "git-#{status}")
            File.write(git_command, "#!/bin/sh\ncat > paths\nexit #{status}\n", perm: 0o755)

            AmberCLI::Agent::FindAgentHookIgnoreRules.new(temp_dir, git_command).perform.map(&.matching_line).should eq(list_of_rules)
            File.read(File.join(temp_dir, "paths")).should eq(".claude/settings.json\0.codex/hooks.json\0")
          end
        end
      end
    end

    context "at the boundary: the last rule that matches a settings file" do
      # Each situation: the ignore rules, and the settings files that they keep out.
      {
        "a rule with `!` keeps one of the two files" => {"*.json\n!.codex/hooks.json\n", {".claude/settings.json" => ".gitignore:1:*.json"}},
        "a rule with `!` keeps both files"           => {"*.json\n!*.json\n", {} of String => String},
        "a later rule takes the `!` back"            => {"!*.json\n*.json\n", {".claude/settings.json" => ".gitignore:2:*.json", ".codex/hooks.json" => ".gitignore:2:*.json"}},
        "a tab stands in the pattern"                => {".codex/h[\to]*\n", {".codex/hooks.json" => ".gitignore:1:.codex/h[\to]*"}},
        "a `!` stands later in the pattern"          => {".codex/*[!:1:!]json\n.codex/h*\n.claude/s[!:1:!]*\n", {".claude/settings.json" => ".gitignore:3:.claude/s[!:1:!]*", ".codex/hooks.json" => ".gitignore:2:.codex/h*"}},
      }.each do |situation, (ignore_rules, expected)|
        it "agrees with Git when #{situation}" do
          SpecHelper.within_temp_directory do |temp_dir|
            SpecHelper.git(temp_dir, "init", "--quiet")
            File.write(File.join(temp_dir, ".gitignore"), ignore_rules)
            AmberCLI::Agent::FindAgentHookIgnoreRules::LIST_OF_SETTINGS_PATHS.each do |path|
              Dir.mkdir_p(File.dirname(File.join(temp_dir, path)))
              File.write(File.join(temp_dir, path), "{}\n")
            end
            list_of_files_git_offers = SpecHelper.git(temp_dir, "ls-files", "--others", "--exclude-standard").lines

            found = AmberCLI::Agent::FindAgentHookIgnoreRules.new(temp_dir).perform

            found.to_h { |setting| {setting.path, setting.matching_line} }.should eq(expected)
            (AmberCLI::Agent::FindAgentHookIgnoreRules::LIST_OF_SETTINGS_PATHS - expected.keys).should eq(list_of_files_git_offers - [".gitignore"])
          end
        end
      end

      {
        "reports an exclusion under a:1:!b" => {"a:1:!b", ".codex/\n", [".codex/hooks.json"], "a:1:!b/.gitignore:1:.codex/"},
        "honors a negation under a:1:!b"    => {"a:1:!b", "*.json\n!my_app/.codex/hooks.json\n", [".claude/settings.json"], "a:1:!b/.gitignore:1:*.json"},
        "keeps a line feed in the source"   => {"a\nb", "*.json\n", [".claude/settings.json", ".codex/hooks.json"], "a\nb/.gitignore:1:*.json"},
      }.each do |situation, (folder, ignore_rules, list_of_ignored_paths, matching_line)|
        it situation do
          SpecHelper.within_temp_directory do |temp_dir|
            SpecHelper.git(temp_dir, "init", "--quiet")
            parent_path = File.join(temp_dir, folder)
            project_path = File.join(parent_path, "my_app")
            list_of_paths = AmberCLI::Agent::FindAgentHookIgnoreRules::LIST_OF_SETTINGS_PATHS
            list_of_paths.each do |path|
              Dir.mkdir_p(File.dirname(File.join(project_path, path)))
              File.write(File.join(project_path, path), "{}\n")
            end
            File.write(File.join(parent_path, ".gitignore"), ignore_rules)

            found = AmberCLI::Agent::FindAgentHookIgnoreRules.new(project_path).perform

            found.should eq(list_of_ignored_paths.map { |path| AmberCLI::Agent::IgnoredAgentHookSetting.new(path, matching_line) })
            SpecHelper.git(project_path, "ls-files", "--others", "--exclude-standard").lines.should eq(list_of_paths - list_of_ignored_paths)
          end
        end
      end

      it "gives no warning for a file that Git tracks already" do
        SpecHelper.within_temp_directory do |temp_dir|
          SpecHelper.git(temp_dir, "init", "--quiet")
          Dir.mkdir(File.join(temp_dir, ".codex"))
          File.write(File.join(temp_dir, ".codex", "hooks.json"), "{}\n")
          SpecHelper.git(temp_dir, "add", ".codex/hooks.json")
          File.write(File.join(temp_dir, ".gitignore"), "*.json\n")

          AmberCLI::Agent::FindAgentHookIgnoreRules.new(temp_dir).perform
            .should eq([AmberCLI::Agent::IgnoredAgentHookSetting.new(".claude/settings.json", ".gitignore:1:*.json")])
        end
      end
    end

    it "shows the output limit in new, setup and doctor while keeping local ignore rules" do
      SpecHelper.within_temp_directory do |temp_dir|
        original_path = ENV["PATH"]?
        ENV["PATH"] = "#{temp_dir}:#{original_path}"
        File.write("git", "#!/bin/sh\nexec ruby --disable-gems -e 'print \"x\" * 1048577'\n", perm: 0o755)
        File.write(".gitignore", ".codex/\n")
        reason = "Git exceeded the 1048576-byte limit on a single output stream"
        AmberCLI::Git::StartGitRepository.new(temp_dir).perform.message.should eq(
          "Git could not start a repository: #{reason}. Run `git init` in #{File.realpath(temp_dir)}.")

        warning = "Git could not check ignore rules: #{reason}. Checked only the project's ignore files."
        AmberCLI::Commands::SetupAgentCommand.new("setup:agent").list_of_ignore_rule_warnings.should eq([
          warning,
          "Git ignore rule .gitignore:1:.codex/ matches .codex/hooks.json; agent worktrees will run without those hooks.",
        ])
        report = AmberCLI::Commands::CheckAmberAgentSetupCommand.new("doctor", temp_dir, nil, false).perform
        report.list_of_checks.should contain(AmberCLI::Commands::DoctorCheck.new("WARN", warning))
      ensure
        ENV["PATH"] = original_path
      end
    end

    context "just past the boundary: Git is still running at the time limit" do
      it "ends Git and reads the project's own ignore files" do
        SpecHelper.within_temp_directory do |temp_dir|
          File.write(File.join(temp_dir, ".gitignore"), ".codex/\n")
          started_at = Time.instant

          list_of_settings = AmberCLI::Agent::FindAgentHookIgnoreRules.new(temp_dir, RunGitSpec.stalled_git(temp_dir), 2.seconds).perform

          (Time.instant - started_at < 2.seconds).should be_false
          (Time.instant - started_at < 20.seconds).should be_true
          list_of_settings.should eq([AmberCLI::Agent::IgnoredAgentHookSetting.new(".codex/hooks.json", ".gitignore:1:.codex/")])
          RunGitSpec.was_ended?(temp_dir).should be_true
        end
      end
    end
  end
end
