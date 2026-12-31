# :nodoc:
module Sentry::StartWatchProcess
  {% unless flag?(:win32) %}
    lib LibWatch
      fun setpgid(pid : LibC::PidT, group : LibC::PidT) : LibC::Int
    end

    # Crystal has no process-group option on Process.new. Enter the group in
    # the child before exec so even a shell's first fork belongs to the group.
    if ARGV.empty? && ENV["AMBER_WATCH_PARENT"]? == Process.ppid.to_s
      ENV.delete("AMBER_WATCH_PARENT")
      command = ENV.delete("AMBER_WATCH_COMMAND") || raise "Missing watch command"
      shell = ENV.delete("AMBER_WATCH_SHELL") == "1"
      raise RuntimeError.from_errno("setpgid") if LibWatch.setpgid(0, 0) < 0
      Process.exec(command, shell: true) if shell
      list_of_arguments = Process.parse_arguments(command)
      Process.exec(list_of_arguments.shift, list_of_arguments)
    end
  {% end %}

  # Starts one command and keeps the shell and its descendants addressable
  # even if the shell exits first.
  def self.start_command(command : String, *, shell : Bool) : Process
    {% if flag?(:win32) %}
      result = Amber::CLI::Helpers.run(command, wait: false, shell: shell)
      raise result if result.is_a?(Exception)
      return result if result.is_a?(Process)
      raise ArgumentError.new("Run command is empty")
    {% else %}
      unless shell
        program = Process.parse_arguments(command).first? || raise ArgumentError.new("Run command is empty")
        raise IO::Error.new("Cannot execute #{program}") unless Process.find_executable(program)
      end
      executable = Process.executable_path || raise IO::Error.new("Cannot locate the watcher")
      process = Process.new(executable, env: {
        "AMBER_WATCH_PARENT"  => Process.pid.to_s,
        "AMBER_WATCH_COMMAND" => command,
        "AMBER_WATCH_SHELL"   => shell ? "1" : "0",
      }, output: :inherit, error: :inherit)
      # A stop arriving during launch must see either a group or an exited child.
      until Process.exists?(-process.pid) || process.terminated?
        sleep 1.milliseconds
      end
      process
    {% end %}
  end

  # Checks the whole group before releasing the wait handle for its leader.
  def self.group_alive?(process : Process) : Bool
    {% if flag?(:win32) %}
      !process.terminated?
    {% else %}
      Process.exists?(-process.pid)
    {% end %}
  end

  # Accepts a concurrent exit between checking a group and signaling it.
  def self.signal_group(process : Process, action : DecideWatchAction::Action) : Nil
    {% if flag?(:win32) %}
      process.terminate(graceful: action.terminate?) unless process.terminated?
    {% else %}
      signal = action.kill? ? Signal::KILL : Signal::TERM
      if LibC.kill(-process.pid.to_i32, signal.value) < 0 && Errno.value != Errno::ESRCH
        raise RuntimeError.from_errno("kill watch group")
      end
    {% end %}
  end
end
