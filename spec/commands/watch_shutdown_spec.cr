require "../spec_helper"
require "file_utils"
require "socket"

{% unless flag?(:win32) %}
  # Reuse the spec executable so the watcher and listener run in separate OS
  # processes without a nested compiler or a dependency on a particular port.
  case ENV.delete("WATCH_SPEC_ROLE")
  when "watcher"
    executable = Process.executable_path || raise "Cannot locate the spec executable"
    run = Process.quote(["sh", "-c", "WATCH_SPEC_ROLE=listener #{Process.quote(executable)}; :"])
    AmberCLI.run(["watch", "--build", "true", "--run", run])
    Process.exit(0)
  when "listener"
    server = TCPServer.new("127.0.0.1", 0)
    File.write("opening", "#{Process.pid} #{server.local_address.port}")
    File.rename("opening", "ready")
    sleep
  end

  describe AmberCLI::Commands::WatchCommand do
    it "releases a shell child's port before watch returns on watcher-only INT" do
      executable = Process.executable_path || raise "Cannot locate the spec executable"
      directory = File.tempname("watch-shutdown")
      ready = File.join(directory, "ready")
      Dir.mkdir_p(File.join(directory, "app/assets"))
      watcher = Process.new(executable, env: {"WATCH_SPEC_ROLE" => "watcher"}, chdir: directory, error: :inherit)
      begin
        deadline = Time.instant + 10.seconds
        until File.exists?(ready) && !File.read(ready).empty?
          raise "Listener failed to start" if watcher.terminated? || Time.instant >= deadline
          sleep 10.milliseconds
        end
        pid, port = File.read(ready).split
        watcher.signal(:int)
        until watcher.terminated?
          raise "Watch failed to stop" if Time.instant >= deadline
          sleep 10.milliseconds
        end
        watcher.wait.success?.should be_true
        TCPServer.new("127.0.0.1", port.to_u16).close
        Process.exists?(pid.to_i64).should be_false
      ensure
        unless watcher.terminated?
          watcher.signal(:kill)
          watcher.wait
        end
        if File.exists?(ready) && (child = File.read(ready).split.first?)
          Process.signal(:kill, child.to_i64) if Process.exists?(child.to_i64)
        end
        FileUtils.rm_rf(directory)
      end
    end
  end
{% end %}
