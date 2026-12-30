require "../../src/amber_cli/commands/new_command"

# Keeps the integration deadline separate from the installer used by amber new.
module Integration::InstallApplicationDependencies
  # In 40 installs across CI runs 52660956869 through 52736635633 on Dec 30,
  # the longest interval from install start to assistant setup was 19.53 s
  # (52669786523). Allow just over three times that per command.
  TIME_LIMIT = 60.seconds
  private TAIL_BYTES = 4096_u16
  private TAIL_LINES =    10_u8

  # Reports which installation step failed.
  class DependencyCommandFailed < Exception
  end

  # Lists the allowed moves while observing a dependency command.
  enum Action
    Wait
    Finish
    Stop
  end

  # Accepts completion through the deadline and stops the group past it.
  def self.next_action(elapsed : Time::Span, time_limit : Time::Span, has_finished : Bool) : Action
    return Action::Stop if elapsed > time_limit
    has_finished ? Action::Finish : Action::Wait
  end

  # Creates the same web application and verifies both Minecart results.
  def self.create_application(application_path : String) : Nil
    minecart = Process.find_executable("minecart")
    unless minecart
      raise DependencyCommandFailed.new("Minecart is required to install the pinned Amber for this spec")
    end
    generator = AmberCLI::Commands::NewCommand.new("new")
    generator.parse_and_execute([application_path, "--type=web", "--no-deps", "--skip-agent-setup"])

    run_minecart(application_path, "Dependency install", [minecart, "install", "--strict-pinning"], "shard.lock")
    lock = File.read(File.join(application_path, "shard.lock"))
    if problem = AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, generator.database)
      raise DependencyCommandFailed.new("Dependency install failed. #{problem}")
    end
    run_minecart(application_path, "Assistant setup", [minecart, "assistant", "init"], ".claude/CLAUDE.md")
  end

  private def self.run_minecart(application_path : String, phase : String, list_of_words : Array(String), expected_file : String) : Nil
    status, output = run_command(application_path, phase, list_of_words, expected_file)
    unless status.success?
      raise DependencyCommandFailed.new("#{phase} failed (#{status}) running #{list_of_words.join(" ")}\n#{output}")
    end
  end

  # Returns the exit status and combined output. A file keeps inherited pipes
  # from blocking the wait when a fetch outlives its parent.
  def self.run_command(application_path : String, phase : String, list_of_words : Array(String),
                       expected_file : String, time_limit : Time::Span = TIME_LIMIT) : {Process::Status, String}
    log = File.tempfile
    log.delete
    # Crystal's Process.new has no process group option. exec keeps the
    # launcher's PID as the group ID and passes each argument literally.
    ruby = File::Info.executable?("/usr/bin/ruby") ? "/usr/bin/ruby" : "ruby"
    list_of_arguments = ["--disable-gems", "-e", "Process.setpgrp; exec(*ARGV)", "--"] + list_of_words
    started_at = Time.instant
    process = Process.new(ruby, list_of_arguments, chdir: application_path, output: log, error: log)
    loop do
      case next_action(Time.instant - started_at, time_limit, group_has_finished?(process))
      in .wait?
        sleep 20.milliseconds
      in .finish?
        status = process.wait
        log.rewind
        output = log.gets_to_end
        if status.success? && !File.file?(File.join(application_path, expected_file))
          raise DependencyCommandFailed.new("#{phase} finished without #{expected_file} running #{list_of_words.join(" ")}\n#{output}")
        end
        return {status, output}
      in .stop?
        stopped = stop_process_group(process)
        log.pos = log.size > TAIL_BYTES ? log.size - TAIL_BYTES : 0
        tail = log.gets_to_end.scrub.lines.last(TAIL_LINES).join("\n")
        message = "#{phase} exceeded #{time_limit.total_seconds} seconds running #{list_of_words.join(" ")}"
        message += "\nProcess group #{process.pid} survived repeated KILL" unless stopped
        raise DependencyCommandFailed.new("#{message}\n#{tail}")
      end
    end
  ensure
    log.close if log
  end

  private def self.group_has_finished?(process : Process) : Bool
    process.terminated? && !Process.exists?(-process.pid)
  end

  private def self.stop_process_group(process : Process) : Bool
    # A single signal can miss a starting descendant. Keep checking even
    # after the leader exits. The launcher itself may still be before setpgrp.
    started_at = Time.instant
    until group_has_finished?(process)
      send_kill(-process.pid)
      send_kill(process.pid) unless process.terminated?
      sleep 20.milliseconds
      # Surface a stuck kernel wait or an unreaped orphan instead of hanging CI.
      if Time.instant - started_at > 5.seconds
        process.wait if process.terminated?
        return false
      end
    end
    process.wait
    true
  end

  # macOS answers EPERM while the last member of a group waits to be reaped.
  # The caller asks again until the group is gone or its own limit passes.
  private def self.send_kill(target : Int64) : Nil
    if LibC.kill(target.to_i32, Signal::KILL.value) < 0 && !Errno.value.in?(Errno::ESRCH, Errno::EPERM)
      raise RuntimeError.from_errno("kill #{target}")
    end
  end
end
