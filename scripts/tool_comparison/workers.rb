# frozen_string_literal: true

# Each worker owns a process group. A fresh command marker starts its deadline.
# Stop the whole group on failure so a compiler child cannot keep the job open.
module ComparisonWorkers
  module_function

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def stop_group(pid)
    Process.kill("KILL", -pid)
  rescue Errno::ESRCH
    # The worker and its children have already exited.
  end

  def expired?(now, deadline)
    now >= deadline
  end

  def measure(folder, count, mode, seconds)
    active = {}
    count.times do |worker|
      env = { "CRYSTAL_CACHE_DIR" => "#{folder}/cache-#{worker}" }
      pid = Process.spawn(env, "#{folder}/measure", worker.to_s, count.to_s, folder, mode, pgroup: true)
      active[pid] = ["#{folder}/project-#{worker}.active", nil, monotonic + seconds]
    end
    until active.empty?
      active.delete_if do |pid, state|
        marker, previous, deadline = state
        stamp = File.mtime(marker) if File.file?(marker)
        if stamp != previous
          state[1] = stamp
          deadline = state[2] = monotonic + seconds
        end
        status = Process.waitpid2(pid, Process::WNOHANG)
        if status
          unless status.last.success?
            stop_group(pid)
            active.delete(pid)
            abort "Worker failed: #{describe(marker)}"
          end
          true
        elsif expired?(monotonic, deadline)
          abort "Command exceeded #{seconds}s: #{describe(marker)}"
        end
      end
      sleep 0.05
    end
  ensure
    active.each_key { |pid| stop_group(pid) }
    active.each_key { |pid| Process.waitpid(pid) }
  end

  def describe(marker)
    File.file?(marker) ? File.read(marker) : "starting #{File.basename(marker)}"
  end
end

if $PROGRAM_NAME == __FILE__
  ComparisonWorkers.measure(ARGV.fetch(0), Integer(ARGV.fetch(1)), ARGV.fetch(2), Integer(ARGV.fetch(3)))
end
