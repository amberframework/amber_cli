module AmberCLI::Git
  # Runs one Git command in a folder and ends it after a time limit.
  #
  # The command sees the folder's own repository: the settings with which a Git hook
  # points every command at another one are cleared.
  # A helper that closes both output pipes can keep running unnoticed.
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

    # *git_command* is the Git program, looked up on `PATH` when it is a bare name.
    # *input* is all that the command can read from its standard input.
    def initialize(@folder_path : String, @list_of_arguments : Array(String), @git_command : String = "git", @time_limit : Time::Span = TIME_LIMIT, *, @input : String = "")
    end

    # Runs the command and says how it ended. A missing or stalled Git is an answer too.
    def perform : Answer
      process = Process.new(@git_command, @list_of_arguments, env: ENVIRONMENT, chdir: @folder_path,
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
      Answer.new(Ending::Failed, words: limit_message(exceeded_limit, is_output_ended))
    rescue File::NotFoundError
      Answer.new(Ending::Missing)
    rescue error : IO::Error
      Answer.new(Ending::Failed, words: error.message || error.class.name)
    end

    private def limit_message(exceeded_limit : Bool, is_output_ended : Bool) : String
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
      reason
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
      ending = status.success? ? Ending::Worked : Ending::Failed
      Answer.new(ending, output.to_s, errors.to_s.strip, status.exit_code?)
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
      # Crystal collects an ended Git and closes its channel in one go. `amber` runs one
      # fiber at a time, so Git's number stays its own between the check and the signal.
      # A program that runs fibers in parallel could collect Git in between.
      process.terminate(graceful: false) if process.exists?
    end
  end
end
