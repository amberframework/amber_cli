# :nodoc:
require "process"

{% if flag?(:unix) %}
  lib LibC
    fun setpgid(pid : PidT, pgid : PidT) : Int
  end
{% end %}

module AmberCLI::MCP
  # Runs the `amber` CLI as a child process on behalf of the mutating tools.
  #
  # The scaffolding commands cannot be called in-process. `NewCommand` and
  # `GenerateCommand` report every validation failure with `exit(1)` — fine for a
  # one-shot CLI, fatal for a long-running server, where a single bad tool call
  # would terminate the process and drop every other client. Re-invoking the same
  # binary as a child also gives each call its own working directory, so
  # concurrent requests scaffolding different applications cannot interfere.
  class CliRunner
    # `amber new` shells out to `minecart install` unless told otherwise, so the
    # ceiling has to accommodate a cold dependency fetch.
    DEFAULT_TIMEOUT = 10.minutes

    # Reported when the child is killed for exceeding its deadline or never started.
    TIMEOUT_EXIT_CODE = -1

    # Asks the child `amber` to lead its own process group.
    LEAD_GROUP_VARIABLE = "AMBER_MCP_LEAD_GROUP"

    # How long a killed child's group and pipes may take to go away.
    STREAM_GRACE = 2.seconds

    # The outcome of one child invocation.
    struct Outcome
      getter exit_code : Int32
      getter stdout : String
      getter stderr : String
      getter? timed_out : Bool

      # Captures the exit status and both streams.
      def initialize(@exit_code : Int32, @stdout : String, @stderr : String, @timed_out : Bool = false) : Nil
      end

      # Reports whether the command exited successfully.
      def success? : Bool
        @exit_code == 0
      end

      # Joins nonblank output streams for display.
      def combined_output : String
        [@stdout, @stderr].reject(&.blank?).join("\n").strip
      end
    end

    getter executable : String
    @running = [] of Process

    # Uses the running CLI unless a caller supplies an executable.
    def initialize(@executable : String = Process.executable_path || "amber", @timeout : Time::Span = DEFAULT_TIMEOUT) : Nil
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

    # Runs `amber <args>` with *chdir* as the working directory.
    def run(args : Array(String), chdir : String) : Outcome
      # `Process#wait` closes the pipes `Process` makes itself, which can drop
      # output that is still unread, so the runner owns these two.
      IO.pipe do |stdout_reader, stdout_writer|
        IO.pipe do |stderr_reader, stderr_writer|
          process = Process.new(
            @executable,
            args,
            env: {LEAD_GROUP_VARIABLE => "1"},
            chdir: chdir,
            input: Process::Redirect::Close,
            output: stdout_writer,
            error: stderr_writer,
          )
          stdout_writer.close
          stderr_writer.close
          @running << process
          begin
            collect(process, stdout_reader, stderr_reader)
          ensure
            @running.delete(process)
          end
        end
      end
    rescue ex : IO::Error | RuntimeError
      Outcome.new(TIMEOUT_EXIT_CODE, "", "Could not run #{@executable}: #{ex.message}")
    end

    # Ends every child that is still running. The server calls this as it shuts down.
    def close : Nil
      @running.dup.each { |process| kill(process) }
    end

    private def collect(process : Process, stdout_reader : IO, stderr_reader : IO) : Outcome
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      # stdout and stderr are drained in their own fibers: a child that fills a
      # pipe buffer blocks forever if nobody is reading the other end, which no
      # timeout on `wait` alone would catch.
      stream_channel = Channel(Nil).new(2)
      status_channel = Channel(Process::Status).new(1)
      spawn(name: "MCP stdout") { stream_channel.send(drain(stdout_reader, stdout)) }
      spawn(name: "MCP stderr") { stream_channel.send(drain(stderr_reader, stderr)) }
      spawn(name: "MCP child status") { status_channel.send(process.wait) }

      timed_out = false
      status = select
      when finished = status_channel.receive
        finished
      when timeout(@timeout)
        timed_out = true
        kill(process)
        status_channel.receive
      end

      2.times do
        select
        when stream_channel.receive
        when timeout(STREAM_GRACE)
          # A program the child left behind still holds the pipes. Closing this
          # end finishes both readers with the text read so far.
          stdout_reader.close
          stderr_reader.close
          stream_channel.receive
        end
      end

      exit_code = timed_out ? TIMEOUT_EXIT_CODE : exit_code_of(status)
      Outcome.new(exit_code, stdout.to_s, stderr.to_s, timed_out)
    end

    # Reports a child ended by a signal the way a shell does, as 128 plus the signal.
    private def exit_code_of(status : Process::Status) : Int32
      if exit_code = status.exit_code?
        exit_code
      elsif signal = status.exit_signal?
        128 + signal.value
      else
        TIMEOUT_EXIT_CODE
      end
    end

    private def drain(io : IO, buffer : IO::Memory) : Nil
      IO.copy(io, buffer)
    rescue IO::Error
      # The pipe was closed above; the text read so far is kept.
    end

    private def kill(process : Process) : Nil
      kill_group(process)
      process.terminate(graceful: false)
    rescue RuntimeError
      # Already gone; `wait` still reaps it.
    end

    # One KILL can miss a program that is being started at that moment, so it is
    # repeated until the group is gone: ESRCH, or EPERM on macOS when only
    # zombies are left. A child that leads no group is covered by `terminate`.
    private def kill_group(process : Process) : Nil
      {% if flag?(:unix) %}
        deadline = Time.instant + STREAM_GRACE
        while Time.instant < deadline
          break unless LibC.kill(LibC::PidT.new(-process.pid), Signal::KILL.value) == 0
          sleep 10.milliseconds
        end
      {% end %}
    end
  end
end
