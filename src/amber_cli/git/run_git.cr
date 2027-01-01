{% unless flag?(:win32) %}
  private lib GitProcessGroup
    fun setsid : LibC::PidT
  end

  # Process.new has no group option. The child runs this executable just
  # long enough to start a session, then exec keeps its PID as Git's group.
  if ENV["AMBER_GIT_PARENT"]? == Process.ppid.to_s
    ENV.delete("AMBER_GIT_PARENT")
    if invocation = ENV.delete("AMBER_GIT_INVOCATION")
      arguments = Process.parse_arguments(invocation)
      begin
        raise IO::Error.from_errno("setsid") if GitProcessGroup.setsid < 0
        Process.exec(arguments.shift, arguments)
      rescue error : IO::Error
        # Distinguish an exec failure from Git itself exiting with 127.
        STDERR << '\0'
        STDERR << (error.message || error.class.name) unless error.is_a?(File::NotFoundError)
        STDERR.flush
        Process.exit(127)
      end
    end
  end
{% end %}

module AmberCLI::Git
  # Runs one Git command in a folder and ends it after a time limit.
  #
  # The command sees the folder's own repository: the settings with which a Git hook
  # points every command at another one are cleared.
  # A helper that starts its own session and closes both output pipes is invisible to the runner.
  #
  # ```
  # AmberCLI::Git::RunGit.new("/work/my_app", ["init", "--quiet"]).perform.ending
  # # => Worked
  # ```
  class RunGit
    # How the command ended.
    enum Ending
      Worked
      Missing
      Failed
    end

    # The end of the command with what it wrote. *words* say what went wrong. A command
    # that did not run, or was ended by a signal, has no *exit_code*.
    record Answer, ending : Ending, output : String = "", words : String = "", exit_code : Int32? = nil

    # Clears each name that `git rev-parse --local-env-vars` prints, and one that Git
    # before 2.40 printed as well.
    ENVIRONMENT = {
      "GIT_ALTERNATE_OBJECT_DIRECTORIES" => nil,
      "GIT_CONFIG"                       => nil,
      "GIT_CONFIG_PARAMETERS"            => nil,
      "GIT_CONFIG_COUNT"                 => nil,
      "GIT_OBJECT_DIRECTORY"             => nil,
      "GIT_DIR"                          => nil,
      "GIT_WORK_TREE"                    => nil,
      "GIT_IMPLICIT_WORK_TREE"           => nil,
      "GIT_GRAFT_FILE"                   => nil,
      "GIT_INDEX_FILE"                   => nil,
      "GIT_NO_REPLACE_OBJECTS"           => nil,
      "GIT_REPLACE_REF_BASE"             => nil,
      "GIT_PREFIX"                       => nil,
      "GIT_SHALLOW_FILE"                 => nil,
      "GIT_COMMON_DIR"                   => nil,
      "GIT_INTERNAL_SUPER_PREFIX"        => nil,
    }

    # Limits each Git call to 30 seconds.
    TIME_LIMIT = 30.seconds

    # Allows up to 1 MiB each for stdout and stderr, including check-ignore patterns.
    STREAM_LIMIT = 1_048_576_u32

    # After Git is stopped, its two output streams get this long to end.
    STREAM_WAIT = 250.milliseconds

    # After that, the operating system gets this long to collect Git.
    COLLECTION_WAIT = 2.seconds

    # stdout and stderr.
    NUMBER_OF_STREAMS = 2_u8

    # What to do next while something that was stopped is still ending.
    enum NextStep
      Ended
      KeepWaiting
      GiveUp
    end

    # The next step for the output streams, *elapsed* after Git was stopped. Streams
    # that have all ended are never given up on, however late that is noticed.
    def self.next_step_for_streams(elapsed : Time::Span, open_streams : UInt8) : NextStep
      return NextStep::Ended if open_streams == 0
      elapsed > STREAM_WAIT ? NextStep::GiveUp : NextStep::KeepWaiting
    end

    # The next step for collecting Git, *elapsed* after its streams were settled.
    def self.next_step_for_collection(elapsed : Time::Span, is_collected : Bool) : NextStep
      return NextStep::Ended if is_collected
      elapsed > COLLECTION_WAIT ? NextStep::GiveUp : NextStep::KeepWaiting
    end

    # What is left to do after the system was told to kill Git and all that it started.
    enum AfterKill
      Wait
      EndGitAlone
      Report
    end

    # What is left to do when that call ended with *error*, or without one. The wait for
    # the streams and for Git has its own limits, so it is always safe.
    def self.step_after_kill(error : Errno) : AfterKill
      case error
      when Errno::NONE  then AfterKill::Wait
      when Errno::EPERM then AfterKill::Wait        # macOS: Git is dead and not yet collected.
      when Errno::ESRCH then AfterKill::EndGitAlone # Git is collected, or has no group of its own yet.
      else                   AfterKill::Report
      end
    end

    # *git_command* is the Git program, looked up on `PATH` when it is a bare name.
    # *input* is all that the command can read from its standard input.
    def initialize(@folder_path : String, @list_of_arguments : Array(String), @git_command : String = "git", @time_limit : Time::Span = TIME_LIMIT, *, @input : String = "")
    end

    # Runs the command and says how it ended. A missing or stalled Git is an answer too.
    def perform : Answer
      command = @git_command
      arguments = @list_of_arguments
      environment = ENVIRONMENT
      {% unless flag?(:win32) %}
        command = Process.executable_path
        return Answer.new(Ending::Failed, words: "Cannot locate the running executable") unless command
        arguments = [] of String
        environment = ENVIRONMENT.merge({
          "AMBER_GIT_PARENT"     => Process.pid.to_s,
          "AMBER_GIT_INVOCATION" => Process.quote([@git_command] + @list_of_arguments),
        })
      {% end %}
      process = Process.new(command, arguments, env: environment, chdir: @folder_path,
        input: IO::Memory.new(@input), output: :pipe, error: :pipe)
      # Each reader can report one overflow (nil), followed by one final answer.
      events = Channel(Answer?).new(NUMBER_OF_STREAMS.to_i32 + 1)
      stream_ends = Channel(IO::Error?).new(NUMBER_OF_STREAMS.to_i32)
      spawn(name: "wait for Git and its output") { events.send(collect_answer(process, events, stream_ends)) }

      select
      when answer = events.receive
        return answer if answer
        exceeded_limit = true
      when timeout(@time_limit)
        exceeded_limit = false
      end

      stop(process)
      ended, error = wait_for_streams(stream_ends)
      process.close unless ended
      unless collected?(events)
        return Answer.new(Ending::Failed, words: "Git did not stop within #{COLLECTION_WAIT.total_seconds.to_u32} s after its limit")
      end
      if error
        return Answer.new(Ending::Failed, words: error.message || error.class.name)
      end
      reason = if exceeded_limit
                 "Git exceeded the #{STREAM_LIMIT}-byte limit on a single output stream"
               else
                 "it did not finish within #{@time_limit.total_seconds.to_u32} s"
               end
      if !ended
        reason += " and a program it started still holds its output and may still be running"
      elsif !exceeded_limit
        reason += " and was ended"
      end
      Answer.new(Ending::Failed, words: reason)
    rescue File::NotFoundError
      Answer.new(Ending::Missing)
    rescue error : File::Error
      Answer.new(Ending::Failed, words: error.message || error.class.name)
    end

    # Waits for both output streams to end. Answers whether they did, with the first
    # error that a reader met.
    private def wait_for_streams(stream_ends : Channel(IO::Error?)) : Tuple(Bool, IO::Error?)
      started_at = Time.instant
      open_streams = NUMBER_OF_STREAMS
      first_error : IO::Error? = nil
      loop do
        elapsed = Time.instant - started_at
        # A stream that has ended counts before the time does.
        while open_streams > 0
          select
          when error = stream_ends.receive
            open_streams -= 1
            first_error ||= error
          else
            break
          end
        end

        case RunGit.next_step_for_streams(elapsed, open_streams)
        in .ended?   then return {true, first_error}
        in .give_up? then return {false, first_error}
        in .keep_waiting?
          select
          when error = stream_ends.receive
            open_streams -= 1
            first_error ||= error
          when timeout(STREAM_WAIT - elapsed + 1.nanosecond)
          end
        end
      end
    end

    # Waits until the operating system has collected Git. Only the final answer
    # confirms that process.wait returned. Either reader may report overflow while
    # Git is stopping, so keep the same deadline.
    private def collected?(events : Channel(Answer?)) : Bool
      started_at = Time.instant
      is_collected = false
      loop do
        elapsed = Time.instant - started_at
        case RunGit.next_step_for_collection(elapsed, is_collected)
        in .ended?   then return true
        in .give_up? then return false
        in .keep_waiting?
          select
          when answer = events.receive
            is_collected = true if answer
          when timeout(COLLECTION_WAIT - elapsed + 1.nanosecond)
          end
        end
      end
    end

    # Owns both pipes so closing them also wakes readers when a Windows
    # descendant inherits a write handle. Wait closes pipes, so read first.
    private def collect_answer(process : Process, events : Channel(Answer?), stream_ends : Channel(IO::Error?)) : Answer
      output = IO::Memory.new
      errors = IO::Memory.new
      drained = Channel(IO::Error?).new(NUMBER_OF_STREAMS.to_i32)
      spawn(name: "read Git output") { drained.send(read_pipe(process.output, output, events)) }
      spawn(name: "read Git errors") { drained.send(read_pipe(process.error, errors, events)) }
      first_error : IO::Error? = nil
      NUMBER_OF_STREAMS.times do
        error = drained.receive
        stream_ends.send(error)
        first_error ||= error
      end
      status = process.wait
      if error = first_error
        return Answer.new(Ending::Failed, words: error.message || error.class.name)
      end
      words = errors.to_s
      {% unless flag?(:win32) %}
        if status.exit_code? == 127 && words.starts_with?('\0')
          return Answer.new(Ending::Missing) if words == "\0"
          return Answer.new(Ending::Failed, words: words.lchop('\0'))
        end
      {% end %}
      ending = status.success? ? Ending::Worked : Ending::Failed
      Answer.new(ending, output.to_s, words.strip, status.exit_code?)
    rescue error : IO::Error
      Answer.new(Ending::Failed, words: error.message || error.class.name)
    end

    private def read_pipe(pipe : IO::FileDescriptor, buffer : IO::Memory, events : Channel(Answer?)) : IO::Error?
      if IO.copy(pipe, buffer, STREAM_LIMIT) == STREAM_LIMIT && pipe.read_byte
        events.send(nil)
        Fiber.yield # Let the supervisor stop a continuous writer before draining.
        pipe.skip_to_end
      end
      nil
    rescue error : IO::Error
      error
    end

    private def stop(process : Process) : Nil
      {% if flag?(:win32) %}
        process.terminate(graceful: false) if process.exists?
      {% else %}
        error = LibC.kill(-process.pid.to_i32, Signal::KILL.value) < 0 ? Errno.value : Errno::NONE
        case RunGit.step_after_kill(error)
        in .wait?          then return
        in .end_git_alone? then process.terminate(graceful: false) if process.exists?
        in .report?        then raise RuntimeError.from_os_error("kill Git process group", error)
        end
      {% end %}
    end
  end
end
