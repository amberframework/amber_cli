require "../amber_cli_spec"
require "socket"
require "../../src/amber_cli/generators/game_app"

# Specs for the tooling/first_run.rb every generated game carries. Each one
# writes a game, puts a stand-in for the kit's dev_server.rb (or for minecart
# and crystal-alpha) where the script looks for it, and runs the script on
# Ruby, so no toolchain or network is needed. They run it on /usr/bin/ruby
# where that exists (Ruby 2.6 on macOS, the Ruby the script promises to run
# on); elsewhere, as on Linux CI, on the ruby found on PATH.
module FirstRunSpecSupport
  # A dev server that answers every request with FAKE_CODE for FAKE_LIFE
  # seconds, then exits with FAKE_EXIT; with FAKE_PID_FILE it writes its pid;
  # with FAKE_IGNORE_TERM_FILE it ignores TERM, noting it there.
  FAKE_DEV_SERVER = <<-RUBY
    require "socket"
    if ENV["FAKE_IGNORE_TERM_FILE"]
      trap("TERM") { File.write(ENV["FAKE_IGNORE_TERM_FILE"], "TERM") }
    end
    File.write(ENV["FAKE_PID_FILE"], Process.pid.to_s) if ENV["FAKE_PID_FILE"]
    server = TCPServer.new("127.0.0.1", Integer(ENV.fetch("FAKE_PORT")))
    deadline = Time.now + Float(ENV.fetch("FAKE_LIFE"))
    while Time.now < deadline
      next unless IO.select([server], nil, nil, 0.1)
      client = server.accept
      client.gets
      client.write("HTTP/1.1 \#{ENV.fetch("FAKE_CODE")} Fake\\r\\nContent-Length: 0\\r\\nConnection: close\\r\\n\\r\\n")
      client.close
    end
    exit Integer(ENV.fetch("FAKE_EXIT"))
    RUBY

  # A minecart or crystal-alpha that writes its pid to FAKE_CHILD_PID_FILE,
  # then waits; the INT or TERM it receives is written to
  # FAKE_CHILD_SIGNAL_FILE and ends it with 128 + the signal number.
  FAKE_SIGNAL_RECORDING_TOOL = <<-SH
    #!/bin/sh
    trap 'echo INT > "$FAKE_CHILD_SIGNAL_FILE"; kill $sleeper; exit 130' INT
    trap 'echo TERM > "$FAKE_CHILD_SIGNAL_FILE"; kill $sleeper; exit 143' TERM
    sleep 20 &
    sleeper=$!
    echo $$ > "$FAKE_CHILD_PID_FILE"
    wait $sleeper
    SH

  # /usr/bin/ruby (Ruby 2.6 on macOS) where it exists, else the ruby on PATH.
  def self.ruby : String?
    File::Info.executable?("/usr/bin/ruby") ? "/usr/bin/ruby" : Process.find_executable("ruby")
  end

  # Waits up to *seconds* for *path* to hold text.
  def self.wait_for_file(path : String, seconds : Float64 = 10.0) : String
    deadline = Time.instant + seconds.seconds
    until File.exists?(path) && !File.read(path).strip.empty?
      raise "#{path} was never written" if Time.instant > deadline
      sleep 20.milliseconds
    end
    File.read(path).strip
  end

  # Waits up to *seconds* for *process* to exit; kills it and raises when it
  # does not.
  def self.wait_for_exit(process : Process, seconds : Float64) : Process::Status
    deadline = Time.instant + seconds.seconds
    until process.terminated?
      if Time.instant > deadline
        process.signal(Signal::KILL)
        process.wait
        raise "first_run.rb did not exit within #{seconds} s"
      end
      sleep 20.milliseconds
    end
    process.wait
  end

  # Writes a game whose *recording_tool* (minecart or crystal-alpha) is the
  # signal-recording stand-in; the other tool and the kit's build scripts
  # succeed at once.
  def self.game_with_fake_tools(temp_dir : String, recording_tool : String) : {String, Hash(String, String)}
    project_path = File.join(temp_dir, "space_race")
    AmberCLI::Generators::GameApp.new(project_path, "space_race").generate
    kit_tooling = File.join(project_path, "lib", "amber_game_kit", "tooling")
    Dir.mkdir_p(kit_tooling)
    {"fetch_wasm_toolchain.rb", "build_wasm.rb", "build_web.rb"}.each do |script|
      File.write(File.join(kit_tooling, script), "exit 0\n")
    end
    fake_bin = File.join(temp_dir, "bin")
    Dir.mkdir_p(fake_bin)
    {"minecart", "crystal-alpha"}.each do |tool|
      tool_path = File.join(fake_bin, tool)
      File.write(tool_path, tool == recording_tool ? FAKE_SIGNAL_RECORDING_TOOL : "#!/bin/sh\nexit 0\n")
      File.chmod(tool_path, 0o755)
    end
    env = {
      "PATH"                   => "#{fake_bin}:#{ENV["PATH"]}",
      "FAKE_CHILD_PID_FILE"    => File.join(temp_dir, "child.pid"),
      "FAKE_CHILD_SIGNAL_FILE" => File.join(temp_dir, "child.signal"),
    }
    {project_path, env}
  end

  def self.free_port : Int32
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    server.close
    port
  end

  # Writes a game with the fake dev server in place and its url on *port*.
  def self.game_with_fake_dev_server(temp_dir : String, port : Int32) : String
    project_path = File.join(temp_dir, "space_race")
    AmberCLI::Generators::GameApp.new(project_path, "space_race").generate
    kit_tooling = File.join(project_path, "lib", "amber_game_kit", "tooling")
    Dir.mkdir_p(kit_tooling)
    File.write(File.join(kit_tooling, "dev_server.rb"), FAKE_DEV_SERVER)
    tooling_config = File.join(project_path, "config", "tooling.json")
    File.write(tooling_config, File.read(tooling_config).sub("http://127.0.0.1:4232/", "http://127.0.0.1:#{port}/"))
    project_path
  end

  # Runs only the start step, as first_run.rb does after building, and exits
  # as first_run.rb does on a signal.
  def self.start_step_command(project_path : String, stop_seconds : Float64 = 10.0) : Array(String)
    script = File.join(project_path, "tooling", "first_run.rb")
    ["-e", "load #{script.inspect}; begin; FirstRun::StartGameAndShowLink.new(number: 7, stop_seconds: #{stop_seconds}).perform; " \
           "rescue SignalException => e; exit 128 + e.signo; end"]
  end
end

describe "the generated tooling/first_run.rb" do
  it "counts only a 2xx or 3xx answer as the game being served" do
    ruby = FirstRunSpecSupport.ruby
    next pending!("no ruby on PATH") unless ruby
    SpecHelper.within_temp_directory do |temp_dir|
      port = FirstRunSpecSupport.free_port
      project_path = FirstRunSpecSupport.game_with_fake_dev_server(temp_dir, port)
      env = {"FAKE_PORT" => port.to_s, "FAKE_CODE" => "404", "FAKE_LIFE" => "2", "FAKE_EXIT" => "0"}
      output = IO::Memory.new

      status = Process.run(ruby, FirstRunSpecSupport.start_step_command(project_path), env: env, output: output, error: output)

      status.success?.should be_false
      output.to_s.should_not contain("Press Control-C")
      output.to_s.should contain("stopped before")
    end
  end

  it "fails with the dev server's failure when it stops on its own" do
    ruby = FirstRunSpecSupport.ruby
    next pending!("no ruby on PATH") unless ruby
    SpecHelper.within_temp_directory do |temp_dir|
      port = FirstRunSpecSupport.free_port
      project_path = FirstRunSpecSupport.game_with_fake_dev_server(temp_dir, port)
      env = {"FAKE_PORT" => port.to_s, "FAKE_CODE" => "200", "FAKE_LIFE" => "2", "FAKE_EXIT" => "3"}
      output = IO::Memory.new

      status = Process.run(ruby, FirstRunSpecSupport.start_step_command(project_path), env: env, output: output, error: output)

      output.to_s.should contain("Press Control-C")
      status.success?.should be_false
      output.to_s.should contain("status 3")
    end
  end

  it "stops and reaps the dev server when it is told to stop while waiting for the game" do
    ruby = FirstRunSpecSupport.ruby
    next pending!("no ruby on PATH") unless ruby
    SpecHelper.within_temp_directory do |temp_dir|
      port = FirstRunSpecSupport.free_port
      project_path = FirstRunSpecSupport.game_with_fake_dev_server(temp_dir, port)
      pid_file = File.join(temp_dir, "dev_server.pid")
      env = {"FAKE_PORT" => port.to_s, "FAKE_CODE" => "503", "FAKE_LIFE" => "20", "FAKE_EXIT" => "0", "FAKE_PID_FILE" => pid_file}
      first_run = Process.new(ruby, FirstRunSpecSupport.start_step_command(project_path), env: env, output: Process::Redirect::Close, error: Process::Redirect::Close)
      dev_server_pid = 0_i64
      begin
        200.times do
          break if File.exists?(pid_file) && !File.read(pid_file).empty?
          sleep 50.milliseconds
        end
        raise "the dev server never started" unless File.exists?(pid_file) && !File.read(pid_file).empty?
        dev_server_pid = File.read(pid_file).to_i64
        sleep 300.milliseconds

        first_run.signal(Signal::TERM)
        status = first_run.wait
        sleep 300.milliseconds

        status.exit_code.should eq(143)
        Process.exists?(dev_server_pid).should be_false
      ensure
        Process.signal(Signal::KILL, dev_server_pid) rescue nil if dev_server_pid > 0 && Process.exists?(dev_server_pid)
        first_run.terminate rescue nil unless first_run.terminated?
      end
    end
  end

  it "answers Control-C during a build step with a plain message" do
    ruby = FirstRunSpecSupport.ruby
    next pending!("no ruby on PATH") unless ruby
    SpecHelper.within_temp_directory do |temp_dir|
      project_path = File.join(temp_dir, "space_race")
      AmberCLI::Generators::GameApp.new(project_path, "space_race").generate
      fake_bin = File.join(temp_dir, "bin")
      Dir.mkdir_p(fake_bin)
      {"minecart" => "sleep 2", "crystal-alpha" => "exit 0"}.each do |tool, body|
        tool_path = File.join(fake_bin, tool)
        File.write(tool_path, "#!/bin/sh\n#{body}\n")
        File.chmod(tool_path, 0o755)
      end
      env = {"PATH" => "#{fake_bin}:#{ENV["PATH"]}"}
      error = IO::Memory.new
      first_run = Process.new(ruby, [File.join(project_path, "tooling", "first_run.rb"), "--build-only"],
        env: env, output: Process::Redirect::Close, error: error)
      sleep 700.milliseconds

      first_run.signal(Signal::INT)
      status = first_run.wait

      status.exit_code.should eq(130)
      error.to_s.should contain("first_run: stopped")
      error.to_s.should_not contain("Interrupt")
    end
  end
  it "sends KILL to a dev server that ignores TERM once its time limit passes" do
    ruby = FirstRunSpecSupport.ruby
    next pending!("no ruby on PATH") unless ruby
    SpecHelper.within_temp_directory do |temp_dir|
      port = FirstRunSpecSupport.free_port
      project_path = FirstRunSpecSupport.game_with_fake_dev_server(temp_dir, port)
      pid_file = File.join(temp_dir, "dev_server.pid")
      term_file = File.join(temp_dir, "dev_server.term")
      env = {"FAKE_PORT" => port.to_s, "FAKE_CODE" => "200", "FAKE_LIFE" => "30", "FAKE_EXIT" => "0",
             "FAKE_PID_FILE" => pid_file, "FAKE_IGNORE_TERM_FILE" => term_file}
      first_run = Process.new(ruby, FirstRunSpecSupport.start_step_command(project_path, stop_seconds: 0.5),
        env: env, output: Process::Redirect::Close, error: Process::Redirect::Close)
      dev_server_pid = 0_i64
      begin
        dev_server_pid = FirstRunSpecSupport.wait_for_file(pid_file).to_i64
        sleep 300.milliseconds

        first_run.signal(Signal::TERM)
        status = FirstRunSpecSupport.wait_for_exit(first_run, seconds: 5.0)

        status.exit_code.should eq(143)
        File.read(term_file).should eq("TERM")
        Process.exists?(dev_server_pid).should be_false
      ensure
        Process.signal(Signal::KILL, dev_server_pid) rescue nil if dev_server_pid > 0 && Process.exists?(dev_server_pid)
        first_run.signal(Signal::KILL) rescue nil unless first_run.terminated?
      end
    end
  end

  {"minecart" => "step 1", "crystal-alpha" => "step 6"}.each do |tool, step|
    {Signal::INT => 130, Signal::TERM => 143}.each do |signal, exit_code|
      it "passes #{signal} it receives alone during #{step} to #{tool} and exits #{exit_code}" do
        ruby = FirstRunSpecSupport.ruby
        next pending!("no ruby on PATH") unless ruby
        SpecHelper.within_temp_directory do |temp_dir|
          project_path, env = FirstRunSpecSupport.game_with_fake_tools(temp_dir, tool)
          error = IO::Memory.new
          first_run = Process.new(ruby, [File.join(project_path, "tooling", "first_run.rb"), "--build-only"],
            env: env, output: Process::Redirect::Close, error: error)
          child_pid = 0_i64
          begin
            child_pid = FirstRunSpecSupport.wait_for_file(env["FAKE_CHILD_PID_FILE"]).to_i64

            first_run.signal(signal)
            status = FirstRunSpecSupport.wait_for_exit(first_run, seconds: 5.0)

            status.exit_code.should eq(exit_code)
            FirstRunSpecSupport.wait_for_file(env["FAKE_CHILD_SIGNAL_FILE"]).should eq(signal.to_s)
            Process.exists?(child_pid).should be_false
            error.to_s.should contain("first_run: stopped")
            Dir.exists?(File.join(project_path, "relay", "bin")).should eq(tool == "crystal-alpha")
          ensure
            Process.signal(Signal::KILL, child_pid) rescue nil if child_pid > 0 && Process.exists?(child_pid)
            first_run.signal(Signal::KILL) rescue nil unless first_run.terminated?
          end
        end
      end
    end
  end
end
