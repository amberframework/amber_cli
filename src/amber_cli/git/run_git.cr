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
    private PIPE_GRACE   = 250.milliseconds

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
      events = Channel(Answer?).new(3)
      pipes_ended = Channel(IO::Error?).new(1)
      spawn(name: "wait for Git and its output") { events.send(collect_answer(process, events, pipes_ended)) }

      select
      when answer = events.receive
        return answer if answer
        exceeded_limit = true
      when timeout(@time_limit)
        exceeded_limit = false
      end

      stop(process)
      select
      when error = pipes_ended.receive
        ended = true
      when timeout(PIPE_GRACE)
        process.close
        ended = false
      end
      unless reaped?(events)
        return Answer.new(Ending::Failed, words: "Git did not stop within 2 s after its limit")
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

    # Only the final answer confirms that process.wait returned. Either reader
    # may report overflow while Git is stopping, so keep the same deadline.
    private def reaped?(events : Channel(Answer?)) : Bool
      started = Time.instant
      loop do
        remaining = 2.seconds - (Time.instant - started)
        return false unless remaining.positive?
        select
        when answer = events.receive
          return true if answer
        when timeout(remaining)
          return false
        end
      end
    end

    # Owns both pipes so closing them also wakes readers when a Windows
    # descendant inherits a write handle. Wait closes pipes, so read first.
    private def collect_answer(process : Process, events : Channel(Answer?), pipes_ended : Channel(IO::Error?)) : Answer
      output = IO::Memory.new
      errors = IO::Memory.new
      drained = Channel(IO::Error?).new(2)
      spawn(name: "read Git output") { drained.send(read_pipe(process.output, output, events)) }
      spawn(name: "read Git errors") { drained.send(read_pipe(process.error, errors, events)) }
      first_error = drained.receive
      second_error = drained.receive
      pipes_ended.send(first_error || second_error)
      status = process.wait
      if error = first_error || second_error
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
        # The leader may already be gone, or still be starting its session.
        if LibC.kill(-process.pid.to_i32, Signal::KILL.value) < 0
          if Errno.value == Errno::ESRCH
            process.terminate(graceful: false) if process.exists?
          else
            raise RuntimeError.from_errno("kill Git process group")
          end
        end
      {% end %}
    end
  end
end
