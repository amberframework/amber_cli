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

    # After Git is stopped, its two output streams get this long to end, and then the
    # operating system gets this long to collect Git. On a loaded hosted Mac the slowest
    # end of the output took 462 ms, in 8,675 stops:
    # https://github.com/amberframework/amber_cli/actions/runs/53225138944
    END_WAIT = 2.seconds

    # Git's group gets this many KILLs, `KILL_PAUSE` apart. On a Mac one KILL can miss a
    # program that is just being started. Measured on January 2, 2027, on GitHub's
    # macos-26 and ubuntu-24.04, with groups that kept starting programs: after one KILL a
    # program was left in 562 of 2,912 rounds on the Mac, after two in 7 of 3,568, after
    # three in 0 of 2,763. On Linux none was left, in 32,382 rounds. So three were enough
    # in every round we measured.
    NUMBER_OF_KILLS = 3_u8

    KILL_PAUSE = 10.milliseconds

    # How often other fibers may run before one look. With one scheduler, as `amber` has,
    # passing on an end takes up to 3 turns: the event loop wakes a reader, which yields
    # once itself if it just met its limit, and the fiber behind it passes the end on.
    # The rest is a reserve. Turns still count after a standstill; time would run out.
    TURNS_PER_LOOK = 10_u8

    # stdout and stderr.
    NUMBER_OF_STREAMS = 2_u8

    # How long a wait may still last, *elapsed* after it began. At `END_WAIT` itself it
    # goes on for a moment; after that there is no more.
    def self.remaining_wait(elapsed : Time::Span) : Time::Span?
      END_WAIT - elapsed + 1.nanosecond if elapsed <= END_WAIT
    end

    # Gives the other fibers their turns and takes what has arrived after each. What came
    # while this program stood still then counts before the time does. The block takes
    # one arrival and answers whether everything has ended.
    def self.take_arrivals(arrivals : Channel(T), & : T -> Bool) : Bool forall T
      TURNS_PER_LOOK.times do
        Fiber.yield
        loop do
          select
          when arrival = arrivals.receive
            return true if yield arrival
          else
            break
          end
        end
      end
      false
    end

    # Waits until the block, which takes one arrival, answers that everything has ended.
    # Answers false when that takes longer than `END_WAIT`. An arrival that has come counts
    # before the time does. A test hands in its own *clock*.
    def self.wait_for_end(arrivals : Channel(T), clock : -> Time::Instant = -> { Time.instant }, &take : T -> Bool) : Bool forall T
      started_at = clock.call
      loop do
        elapsed = clock.call - started_at
        return true if take_arrivals(arrivals) { |arrival| take.call(arrival) }
        remaining = remaining_wait(elapsed)
        return false unless remaining
        select
        when arrival = arrivals.receive
          return true if take.call(arrival)
        when timeout(remaining)
        end
      end
    end

    # Sends the KILLs, and ends early only when the system answers that the group is gone.
    # Answers whether it did. *pause* lets time pass between two KILLs.
    def self.send_kills(send_kill : -> Errno, pause : -> Nil) : Bool
      NUMBER_OF_KILLS.times do |kills_sent|
        pause.call if kills_sent > 0
        return true if send_kill.call == Errno::ESRCH
      end
      false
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
      is_output_ended, error = RunGit.wait_for_output(stream_ends)
      process.close unless is_output_ended
      unless RunGit.collected?(events)
        return Answer.new(Ending::Failed, words: "Git did not stop within #{END_WAIT.total_seconds.to_u32} s after its limit")
      end
      if error
        return Answer.new(Ending::Failed, words: error.message || error.class.name)
      end
      reason = if exceeded_limit
                 "Git exceeded the #{STREAM_LIMIT}-byte limit on a single output stream"
               else
                 "it did not finish within #{@time_limit.total_seconds.to_u32} s"
               end
      if !is_output_ended
        reason += " and its output is still open; Git or a program it started may still be running"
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
    def self.wait_for_output(stream_ends : Channel(IO::Error?), clock : -> Time::Instant = -> { Time.instant }) : Tuple(Bool, IO::Error?)
      open_streams = NUMBER_OF_STREAMS
      first_error : IO::Error? = nil
      is_output_ended = wait_for_end(stream_ends, clock) do |error|
        first_error ||= error
        open_streams -= 1
        open_streams == 0
      end
      {is_output_ended, first_error}
    end

    # Waits until the operating system has collected Git. Only the final answer says that
    # process.wait returned. Either reader may still report its limit (nil) while Git ends.
    def self.collected?(events : Channel(Answer?), clock : -> Time::Instant = -> { Time.instant }) : Bool
      wait_for_end(events, clock) { |answer| !answer.nil? }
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

    # Tells the system to end Git and all that it started.
    #
    # `amber` runs every fiber on one thread, and the pauses hold it. So a Git that ends here
    # is not collected before the last KILL, and its number stays taken. One case is open: Git had
    # ended and was collected before, only a program it started was left, and that program
    # ends between two KILLs. The system may then give the number to another group of this
    # user, which the next KILL would end.
    private def stop(process : Process) : Nil
      {% if flag?(:win32) %}
        process.terminate(graceful: false) if process.exists?
      {% else %}
        is_group_gone = RunGit.send_kills(-> { kill_group(process) }, -> { Thread.sleep(KILL_PAUSE) })
        # Git that is still starting has no group of its own yet.
        process.terminate(graceful: false) if is_group_gone && process.exists?
      {% end %}
    end

    {% unless flag?(:win32) %}
      private def kill_group(process : Process) : Errno
        LibC.kill(-process.pid.to_i32, Signal::KILL.value) < 0 ? Errno.value : Errno::NONE
      end
    {% end %}
  end
end
