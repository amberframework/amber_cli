require "./helpers"
require "./decide_watch_action"
require "./start_watch_process"

# :nodoc:
module Sentry
  # Owns the builds and applications launched by one watch command.
  class ProcessRunner
    Log = ::Log.for("watch")

    property processes = Hash(String, Array(Process)).new
    property process_name : String
    getter? app_running : Bool = false

    # Registers the commands and file patterns for this run.
    def initialize(
      @process_name : String,
      @before_build : Proc(Bool)? = nil,
      @build_commands = Hash(String, String).new,  # { "task1" => [ ... ], "task2" => [ ... ] }
      @run_commands = Hash(String, String).new,    # { "task1" => [ ... ], "task2" => [ ... ] }
      @includes = Hash(String, Array(String)).new, # { "task1" => [ ... ], "task2" => [ ... ] }
      @excludes = Hash(String, Array(String)).new, # { "task1" => [ ... ], "task2" => [ ... ] }
    )
      @file_timestamps = Hash(String, Int64).new
      @file_tasks = Hash(String, Array(String)).new
    end

    private alias Phase = DecideWatchAction::Phase
    private alias Event = DecideWatchAction::Event
    private alias Action = DecideWatchAction::Action

    @stop_request = Channel(Nil).new
    @active_build : Process?

    # Wakes the runner once. Only its own fiber launches, signals and waits.
    def request_stop : Nil
      @stop_request.close
    end

    # Watches until all commands owned by this runner have stopped.
    def run : Nil
      scan_files(no_actions: true)
      start_processes
      until @stop_request.closed?
        select
        when @stop_request.receive?
          break
        when timeout(1.second)
          scan_files
          check_processes unless @stop_request.closed?
        end
      end
    ensure
      list_of_processes = @processes.values.flatten
      if build = @active_build
        list_of_processes << build
      end
      drain_children(list_of_processes, @active_build ? Phase::Building : Phase::Running, Event::Signal)
      @processes.clear
      @active_build = nil
      @app_running = false
    end

    private def scan_files(no_actions = false)
      # build a list of all files, with their associated tasks
      all_files = Hash(String, Array(String)).new # { "file" => [ "task1", "task2" ]}
      changed_files = Array(String).new

      @includes.each do |task, includes|
        excluded_files = Array(String).new
        if excludes = @excludes[task]?
          excludes.each { |glob| excluded_files += Dir.glob(glob) }
        end
        includes.each do |glob|
          Dir.glob(glob).each do |file|
            next if excluded_files.includes?(file)
            all_files[file] ||= Array(String).new
            all_files[file] << task
          end
        end
      end

      all_files.each do |file, tasks|
        @file_tasks[file] = tasks
        timestamp = get_timestamp(file)
        if @file_timestamps[file]? != timestamp
          @file_timestamps[file] = timestamp
          unless no_actions
            log :scan, "File changed: #{file.colorize(:light_gray)} (will notify: #{tasks.join(", ")})"
            changed_files << file
          end
        end
      end

      deleted_files = @file_timestamps.keys.reject { |file| all_files.has_key?(file) }
      deleted_files.each do |file|
        tasks = @file_tasks.delete(file) || [] of String
        @file_timestamps.delete(file)
        next if no_actions

        log :scan, "File removed: #{file.colorize(:light_gray)} (will notify: #{tasks.join(", ")})"
        all_files[file] = tasks
        changed_files << file
      end

      return if no_actions || changed_files.empty?

      tasks_to_run = Hash(String, Int32).new
      changed_files.each do |file|
        all_files[file].each do |task|
          tasks_to_run[task] ||= 0
          tasks_to_run[task] += 1
        end
      end

      tasks_to_run.each do |task, changed_file_count|
        log task, "#{changed_file_count} file(s) changed."
        start_processes(task)
      end
    end

    private def check_processes : Nil
      @processes.each do |task, list_of_processes|
        next if list_of_processes.empty?
        reap_finished_groups(list_of_processes)
        next unless list_of_processes.empty?
        event = @stop_request.closed? ? Event::Signal : Event::AppEnded
        _, action = DecideWatchAction.next_step(Phase::Running, event)
        if task == "run" && action.start?
          log task, "All processes died. Trying to restart..."
          start_processes(task, skip_build: true)
        elsif task != "run"
          log task, "Exited"
        end
      end
    end

    private def reap_finished_groups(list_of_processes : Array(Process)) : Nil
      list_of_processes.reject! do |process|
        next false if StartWatchProcess.group_alive?(process)
        process.wait
        true
      end
    end

    # All groups receive TERM together and share the same monotonic deadline.
    private def drain_children(list_of_processes : Array(Process), phase : Phase, event : Event) : Action
      phase, action = DecideWatchAction.next_step(phase, event)
      started = Time.instant
      if action.terminate?
        list_of_processes.each { |process| StartWatchProcess.signal_group(process, action) }
      end
      loop do
        reap_finished_groups(list_of_processes)
        if phase.restarting? && @stop_request.closed?
          phase, _ = DecideWatchAction.next_step(phase, Event::Signal)
        end
        if list_of_processes.empty?
          _, result = DecideWatchAction.next_step(phase, Event::AppEnded)
          return result
        end
        sleep 10.milliseconds
        next if action.kill?
        phase, action = DecideWatchAction.next_step(phase, Event::Tick, Time.instant - started)
        if action.kill?
          list_of_processes.each { |process| StartWatchProcess.signal_group(process, action) }
        end
      end
    end

    private def build_succeeded?(command : String) : Bool
      return false if @stop_request.closed?
      process = StartWatchProcess.start_command(command, shell: true)
      @active_build = process
      while StartWatchProcess.group_alive?(process)
        select
        when @stop_request.receive?
          return false
        when timeout(10.milliseconds)
        end
      end
      result = process.wait
      @active_build = nil
      result.success?
    end

    private def assets_ready? : Bool
      before_build = @before_build
      return true unless before_build
      log :run, "Building static assets..."
      return true if before_build.call
      return false if @stop_request.closed?
      log :run, "Static asset build failed. Application compile skipped.", :red
      exit_on_failure unless @app_running
      false
    end

    private def start_processes(task_to_start : String | Symbol = :all, skip_build : Bool = false) : Nil
      return if @stop_request.closed?
      if task_to_start == :all || task_to_start == "run"
        run_command = @run_commands["run"]
        unless skip_build
          return unless assets_ready?
          log :run, "Building..."
          time = Time.instant
          has_succeeded = build_succeeded?(@build_commands["run"])
          return if @stop_request.closed?
          if has_succeeded
            log :run, "Compiled in #{Time.instant - time}"
            list_of_previous_processes = @processes["run"]? || [] of Process
            return unless drain_children(list_of_previous_processes, Phase::Building, Event::BuildFinished).start?
          elsif @app_running
            return run_commands(skip_build, task_to_start)
          else
            log :run, "Compile time errors detected, exiting...", :red
            exit_on_failure
          end
        end

        return if @stop_request.closed?
        start_process("run", run_command)
        @app_running = true
      end

      run_commands(skip_build, task_to_start)
    end

    private def start_process(task : String, command : String) : Nil
      process = StartWatchProcess.start_command(command, shell: task != "run")
      @processes[task] ||= Array(Process).new
      @processes[task] << process
    rescue ex : IO::Error | ArgumentError
      log task, "Could not run (#{ex.message}), exiting...", :red
      log task, "Please check your watch config and try again.", :red
      exit_on_failure
    end

    private def run_commands(skip_build : Bool, task_to_start : String | Symbol) : Nil
      @run_commands.each do |task, run_command|
        next if task == "run"
        next unless task_to_start == :all || task_to_start.to_s == task
        return if @stop_request.closed?
        if (build_command = @build_commands[task]?) && !skip_build
          log task, "Building..."
          unless build_succeeded?(build_command)
            return if @stop_request.closed?
            log task, "Build step failed."
            next
          end
        end

        return if @stop_request.closed?
        log task, "Starting..."
        start_process(task, run_command)
      end
    end

    private def exit_on_failure : NoReturn
      exit 1
    end

    private def get_timestamp(file : String)
      File.info(file).modification_time.to_unix_ms
    end

    private def log(task, msg, color = :light_gray)
      Log.for(task.to_s).info { msg.colorize(color) }
    end
  end
end
