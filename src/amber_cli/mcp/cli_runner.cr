# :nodoc:
require "process"
require "./stream_capture"

{% if flag?(:unix) %}
  lib LibC
    fun setpgid(pid : PidT, pgid : PidT) : Int
  end
{% end %}

module AmberCLI::MCP
  # Runs the `amber` CLI as a child process on behalf of the writing tools.
  #
  # The scaffolding commands cannot be called in-process. `NewCommand` and
  # `GenerateCommand` report every validation failure with `exit(1)`, which is
  # fine for a one-shot CLI and fatal for a server: a single bad tool call would
  # drop every other client. A child also gets a working directory of its own, so
  # requests for different applications do not interfere.
  class CliRunner
    # `amber new` runs `minecart install` when asked to, so the ceiling has to
    # accommodate a cold dependency fetch.
    DEFAULT_TIMEOUT = 10.minutes

    # Reported when the child was ended at its deadline, never started, or could
    # not be waited for.
    UNKNOWN_EXIT_CODE = -1

    # Asks the child `amber` to lead its own process group.
    LEAD_GROUP_VARIABLE = "AMBER_MCP_LEAD_GROUP"

    # How long the end of a child, its group and its pipes may take together.
    CLEANUP_LIMIT = 2.seconds

    # The outcome of one child invocation.
    struct Outcome
      getter exit_code : Int32
      getter stdout : String
      getter stderr : String
      getter? timed_out : Bool
      # What the caller has to know beside the command's own words: output that
      # was left out, or a step that failed after the command had started.
      getter list_of_notes : Array(String)

      # Captures the exit status, both streams and the runner's notes.
      def initialize(@exit_code : Int32, @stdout : String, @stderr : String, @timed_out : Bool = false,
                     @list_of_notes : Array(String) = [] of String) : Nil
      end

      # Reports whether the command exited successfully.
      def success? : Bool
        @exit_code == 0
      end

      # Whether both streams hold everything the command wrote.
      def output_complete? : Bool
        @list_of_notes.empty?
      end

      # Joins the nonblank output streams and the notes for display.
      def combined_output : String
        ([@stdout, @stderr] + @list_of_notes.map { |note| "[#{note}]" }).reject(&.blank?).join("\n").strip
      end
    end

    getter executable : String
    @running = [] of Process
    @stopping : Bool = false

    # Uses the running CLI unless a caller supplies an executable.
    def initialize(@executable : String = Process.executable_path || "amber", @timeout : Time::Span = DEFAULT_TIMEOUT,
                   @retention_limit : UInt32 = StreamCapture::DEFAULT_RETENTION_LIMIT) : Nil
    end

    # Makes *process_id*, by default this process, the leader of its own process
    # group. `amber` does this when `CliRunner` starts it, so the runner can end
    # it together with everything it starts.
    def self.lead_group(process_id : Int64 = Process.pid) : Nil
      {% if flag?(:unix) %}
        return if Process.pgid(process_id) == process_id
        raise RuntimeError.from_errno("setpgid") unless LibC.setpgid(LibC::PidT.new(process_id), 0) == 0
      {% end %}
    end

    # Runs `amber <args>` with *chdir* as the working directory. After `close` it
    # starts nothing.
    def run(args : Array(String), chdir : String) : Outcome
      return not_started("the server is shutting down") if @stopping

      # `Process#wait` closes the pipes `Process` makes itself, which can drop
      # output that is still unread, so the runner owns these two.
      IO.pipe do |stdout_reader, stdout_writer|
        IO.pipe do |stderr_reader, stderr_writer|
          process = start(args, chdir, stdout_writer, stderr_writer)
          @running << process
          begin
            stdout_writer.close
            stderr_writer.close
            collect(process, capture(stdout_reader), capture(stderr_reader))
          ensure
            @running.delete(process)
          end
        end
      end
    rescue ex : IO::Error | RuntimeError
      not_started(ex.message.to_s)
    end

    # Ends every child that is still running and refuses new ones. The server
    # calls this as it shuts down; calling it again is harmless.
    def close : Nil
      @stopping = true
      @running.dup.each { |process| end_process(process) }
    end

    # Starts the command. A separate method, so a spec can act at that moment.
    protected def start(args : Array(String), chdir : String, stdout : IO::FileDescriptor, stderr : IO::FileDescriptor) : Process
      Process.new(@executable, args, env: {LEAD_GROUP_VARIABLE => "1"}, chdir: chdir,
        input: Process::Redirect::Close, output: stdout, error: stderr)
    end

    # Reads *stream* with this runner's retention limit.
    protected def capture(stream : IO) : StreamCapture
      StreamCapture.new(stream, @retention_limit)
    end

    # Waits for *process*. A separate method, so a spec can make the wait fail.
    protected def wait_for(process : Process) : Process::Status
      process.wait
    end

    private def not_started(reason : String) : Outcome
      Outcome.new(UNKNOWN_EXIT_CODE, "", "Could not run #{@executable}: #{reason}")
    end

    private def collect(process : Process, stdout : StreamCapture, stderr : StreamCapture) : Outcome
      # Both streams are read in fibers of their own: a child that fills a pipe
      # blocks forever if nobody reads the other end.
      stdout.start
      stderr.start
      ending = ending_of(process)

      # `close` may have run while the child was being started.
      end_process(process) if @stopping

      result = receive(ending, @timeout)
      timed_out = result.nil?

      # Whatever ended the command, nothing it started in its group outlives it.
      cleanup_deadline = Time.instant + CLEANUP_LIMIT
      list_of_notes = [] of String
      if result.is_a?(Process::Status)
        end_group(process)
      elsif problem = end_process(process)
        list_of_notes << problem
      end

      result ||= receive(ending, remaining(cleanup_deadline))
      if problem = problem_with_ending(result)
        list_of_notes << problem
      end
      {"stdout" => stdout, "stderr" => stderr}.each do |stream_name, stream|
        stream.finish(remaining(cleanup_deadline))
        list_of_notes.concat(notes_about(stream_name, stream))
      end

      exit_code = result.is_a?(Process::Status) && !timed_out ? exit_code_of(result) : UNKNOWN_EXIT_CODE
      Outcome.new(exit_code, stdout.text, stderr.text, timed_out, list_of_notes)
    end

    # Waits for *process* in a fiber of its own. The fiber also answers when the
    # wait raised, which would otherwise leave the caller waiting for a status that
    # never comes.
    private def ending_of(process : Process) : Channel(Process::Status | Exception)
      ending = Channel(Process::Status | Exception).new(1)
      spawn(name: "MCP child status") do
        ending.send(begin
          wait_for(process)
        rescue ex : RuntimeError | IO::Error
          ex
        end)
      end
      ending
    end

    private def receive(ending : Channel(Process::Status | Exception), patience : Time::Span) : Process::Status | Exception | Nil
      select
      when result = ending.receive
        result
      when timeout(patience)
        nil
      end
    end

    private def problem_with_ending(result : Process::Status | Exception | Nil) : String?
      case result
      when Exception then "could not learn how the command ended: #{result.message}"
      when Nil       then "the command did not end within #{CLEANUP_LIMIT.total_seconds.to_i} seconds of being killed"
      end
    end

    private def notes_about(stream_name : String, stream : StreamCapture) : Array(String)
      list_of_notes = [] of String
      if (omitted = stream.omitted_from_text) > 0
        list_of_notes << "the first #{omitted} bytes of #{stream_name} are left out"
      end
      if read_error = stream.read_error
        list_of_notes << "#{stream_name} may be incomplete: #{read_error}"
      end
      list_of_notes
    end

    private def remaining(deadline : Time::Instant) : Time::Span
      left = deadline - Time.instant
      left > Time::Span.zero ? left : Time::Span.zero
    end

    # Reports a child ended by a signal the way a shell does, as 128 plus the signal.
    private def exit_code_of(status : Process::Status) : Int32
      if exit_code = status.exit_code?
        exit_code
      elsif signal = status.exit_signal?
        128 + signal.value
      else
        UNKNOWN_EXIT_CODE
      end
    end

    # Ends *process* and its group. Answers what went wrong, or nil. A process
    # that is already gone is not a problem.
    private def end_process(process : Process) : String?
      end_group(process)
      process.terminate(graceful: false) if process.exists?
      nil
    rescue ex : RuntimeError
      "could not end the command: #{ex.message}" if process.exists?
    end

    # One KILL can miss a program that is being started at that moment, so it is
    # repeated until the group is gone: ESRCH, or EPERM on macOS when only
    # zombies are left. A child that leads no group has no group to end, and
    # Windows has no process groups: there only the child itself ends.
    private def end_group(process : Process) : Nil
      {% if flag?(:unix) %}
        deadline = Time.instant + CLEANUP_LIMIT
        while Time.instant < deadline
          break unless LibC.kill(LibC::PidT.new(-process.pid), Signal::KILL.value) == 0
          sleep 10.milliseconds
        end
      {% end %}
    end
  end
end
