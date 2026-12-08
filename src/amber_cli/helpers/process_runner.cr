require "./helpers"

# :nodoc:
module Sentry
  class ProcessRunner
    Log = ::Log.for("watch")

    property processes = Hash(String, Array(Process)).new
    property process_name : String
    getter? app_running : Bool = false

    def initialize(
      @process_name : String,
      @before_build : Proc(Bool)? = nil,
      @build_commands = Hash(String, String).new,  # { "task1" => [ ... ], "task2" => [ ... ] }
      @run_commands = Hash(String, String).new,    # { "task1" => [ ... ], "task2" => [ ... ] }
      @includes = Hash(String, Array(String)).new, # { "task1" => [ ... ], "task2" => [ ... ] }
      @excludes = Hash(String, Array(String)).new, # { "task1" => [ ... ], "task2" => [ ... ] }
    )
      @app_running = false
      @file_timestamps = Hash(String, Int64).new
      @file_tasks = Hash(String, Array(String)).new
    end

    def run
      scan_files(no_actions: true)
      start_processes

      loop do
        scan_files
        check_processes
        sleep 1.second
      end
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
          Dir.glob(glob).each do |f|
            next if excluded_files.includes?(f)
            all_files[f] ||= Array(String).new
            all_files[f] << task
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

    # restart dead processes (currently limited to run task)
    private def check_processes
      @processes.each do |task, procs|
        # clean up process list and restart if terminated
        if !procs.empty?
          procs.reject!(&.terminated?)

          if procs.empty?
            # restarting currently limited to run task (server process), otherwise just notify
            if task == "run"
              log task, "All processes died. Trying to restart..."
              start_processes(task, skip_build: true)
            else
              log task, "Exited"
            end
          end
        end
      end
    end

    private def stop_processes(task_to_stop = :all)
      @processes.each do |task, procs|
        next unless task_to_stop == :all || task_to_stop.to_s == task

        if task == "run"
          log task, "Terminating app #{project_name}..."
        else
          log task, "Terminating process..."
        end
        procs.each do |process|
          process.signal(:term) unless process.terminated?
        end
        procs.clear
      end
    end

    protected def start_processes(task_to_start = :all, skip_build = false)
      if task_to_start == :all || task_to_start == "run"
        # handle run task first, exit immediately if it fails
        if (build_command_run = @build_commands["run"]) && (run_command_run = @run_commands["run"])
          ok_to_run = false
          if skip_build
            ok_to_run = true
          else
            if before_build = @before_build
              log :run, "Building static assets..."
              unless before_build.call
                log :run, "Static asset build failed; application compile skipped.", :red
                exit_on_failure unless @app_running
                return
              end
            end

            log :run, "Building..."
            time = Time.instant
            build_result = Amber::CLI::Helpers.run(build_command_run, wait: true, shell: true)
            exit_on_failure unless build_result.is_a? Process::Status
            if build_result.success?
              log :run, "Compiled in #{(Time.instant - time)}"
              stop_processes("run") if @app_running
              ok_to_run = true
            elsif !@app_running # first run
              log :run, "Compile time errors detected, exiting...", :red
              exit_on_failure
            end
          end

          if ok_to_run
            @app_running = start_process(run_command_run)
          end
        else
          log :run, "Build or run commands missing for run task, exiting...", :red
          exit_on_failure
        end
      end

      run_commands(skip_build, task_to_start)
    end

    protected def start_process(run_command_run) : Bool
      process = Amber::CLI::Helpers.run(run_command_run, wait: false)
      case process
      when Process
        @processes["run"] ||= Array(Process).new
        @processes["run"] << process
        true
      when Exception
        log :run, "Could not run (#{process.message}), exiting...", :red
        log :run, "Please check your watch config and try again.", :red
        exit_on_failure
      else
        log :run, "Run command is empty, exiting...", :red
        log :run, "Please check your watch config and try again.", :red
        exit_on_failure
      end
    end

    protected def run_commands(skip_build, task_to_start)
      @run_commands.each do |task, run_command|
        next if task == "run" # already handled
        next unless task_to_start == :all || task_to_start.to_s == task

        if (build_command = @build_commands[task]?) && !skip_build
          log task, "Building..."
          build_result = Amber::CLI::Helpers.run(build_command, wait: true, shell: true)
          unless build_result.is_a?(Process::Status) && build_result.success?
            log task, "Build step failed."
            next # don't continue to run command step
          end
        end

        log task, "Starting..."
        process = Amber::CLI::Helpers.run(run_command, wait: false, shell: true)
        if process.is_a? Process
          @processes[task] ||= Array(Process).new
          @processes[task] << process
        end
      end
    end

    protected def exit_on_failure : NoReturn
      exit 1
    end

    private def get_timestamp(file : String)
      File.info(file).modification_time.to_unix_ms
    end

    private def project_name
      process_name.capitalize.colorize(:white)
    end

    private def log(task, msg, color = :light_gray)
      Log.for(task.to_s).info { msg.colorize(color) }
    end
  end
end
