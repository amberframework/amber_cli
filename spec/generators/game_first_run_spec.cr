require "../amber_cli_spec"
require "socket"
require "../../src/amber_cli/generators/game_app"

# Specs for the tooling/first_run.rb every generated game carries. Each one
# writes a game, puts a stand-in for the kit's dev_server.rb (or for minecart
# and crystal-alpha) where the script looks for it, and runs the script on
# Ruby, so no toolchain or network is needed.
module FirstRunSpecSupport
  # A dev server that answers every request with FAKE_CODE for FAKE_LIFE
  # seconds, then exits with FAKE_EXIT; with FAKE_PID_FILE it writes its pid.
  FAKE_DEV_SERVER = <<-RUBY
    require "socket"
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

  def self.ruby : String?
    Process.find_executable("ruby")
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

  # Runs only the start step, as first_run.rb does after building.
  def self.start_step_command(project_path : String) : Array(String)
    script = File.join(project_path, "tooling", "first_run.rb")
    ["-e", "load #{script.inspect}; FirstRun::StartGameAndShowLink.new(number: 7).perform"]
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
        first_run.wait
        sleep 300.milliseconds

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
end
