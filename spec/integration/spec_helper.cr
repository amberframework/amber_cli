require "../../src/amber_cli/commands/new_command"

# Keeps the integration deadline separate from the installer used by amber new.
module Integration::InstallApplicationDependencies
  # On Dec 31 the first install of a CI run took up to 35.9 s on a hosted Mac,
  # with the assistant setup (run 52941380128). Two later
  # Macs compiled the CLI in 40 s instead of 20 s, and there 60 s was not
  # enough while the install still moved on (53054501413, 53058056301).
  # Allow five times the measured value per command.
  TIME_LIMIT = 180.seconds
  # A killed group is gone within milliseconds. Past this limit the message
  # says that it was not, so a process the kernel holds cannot hang CI.
  STOP_TIME_LIMIT = 5.seconds
  TAIL_LINES      = 10_u8

  # Reports which installation step failed.
  class DependencyCommandFailed < Exception
  end

  # Lists the allowed moves while observing a dependency command.
  enum Action
    Wait
    Finish
    Stop
  end

  # Accepts completion through the limit and gives up past it. Both the
  # command and the stopping of its group follow this rule.
  def self.next_action(elapsed : Time::Span, time_limit : Time::Span, has_finished : Bool) : Action
    return Action::Stop if elapsed > time_limit
    has_finished ? Action::Finish : Action::Wait
  end

  # Names the phase, the command and the limit, then shows the last lines.
  # `remaining_group` is the process group that outlived STOP_TIME_LIMIT.
  def self.time_limit_message(phase : String, list_of_words : Array(String), time_limit : Time::Span,
                              output : String, remaining_group : Int64? = nil) : String
    message = "#{phase} exceeded #{time_limit.total_seconds} seconds running #{list_of_words.join(" ")}"
    message += "\nProcess group #{remaining_group} was not gone in time after KILL" if remaining_group
    "#{message}\n#{last_lines(output)}"
  end

  # Returns the last TAIL_LINES lines. A command stopped in the middle of a
  # character leaves invalid bytes, which are shown as the replacement mark.
  def self.last_lines(output : String) : String
    output.scrub.lines.last(TAIL_LINES).join("\n")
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
                       expected_file : String, time_limit : Time::Span = TIME_LIMIT,
                       stop_time_limit : Time::Span = STOP_TIME_LIMIT) : {Process::Status, String}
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
        remaining_group = process.pid unless stop_process_group(process, stop_time_limit)
        log.rewind
        raise DependencyCommandFailed.new(time_limit_message(phase, list_of_words, time_limit, log.gets_to_end, remaining_group))
      end
    end
  ensure
    log.close if log
  end

  private def self.group_has_finished?(process : Process) : Bool
    process.terminated? && !Process.exists?(-process.pid)
  end

  # Returns whether the group was gone within the limit.
  private def self.stop_process_group(process : Process, time_limit : Time::Span) : Bool
    started_at = Time.instant
    loop do
      # A single signal can miss a starting descendant, so it is repeated even
      # after the leader exits. The launcher itself may still be before setpgrp.
      send_kill(-process.pid)
      send_kill(process.pid) unless process.terminated?
      case next_action(Time.instant - started_at, time_limit, group_has_finished?(process))
      in .wait?
        sleep 20.milliseconds
      in .finish?
        process.wait
        return true
      in .stop?
        process.wait if process.terminated?
        return false
      end
    end
  end

  # macOS answers EPERM while the last member of a group waits to be reaped.
  # The caller asks again until the group is gone or its own limit passes.
  private def self.send_kill(target : Int64) : Nil
    if LibC.kill(target.to_i32, Signal::KILL.value) < 0 && !Errno.value.in?(Errno::ESRCH, Errno::EPERM)
      raise RuntimeError.from_errno("kill #{target}")
    end
  end
end
