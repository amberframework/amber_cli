require "./spec_helper"

# On Windows a child has no process group, so there the runner ends the child
# alone; the specs below it are the ones every platform shares.
describe AmberCLI::MCP::CliRunner do
  {% if flag?(:win32) %}
    it "reads both streams and the exit status of a child" do
      result = AmberCLI::MCP::CliRunner.new("cmd.exe").run(["/c", "echo out& echo err>&2& exit 3"], chdir: Dir.tempdir)
      result.stdout.strip.should eq("out")
      result.stderr.strip.should eq("err")
      result.exit_code.should eq(3)
    end

    it "ends a late child itself" do
      started = Time.instant
      runner = AmberCLI::MCP::CliRunner.new("ping.exe", timeout: 1.second)
      result = runner.run(["-n", "30", "127.0.0.1"], chdir: Dir.tempdir)
      result.timed_out?.should be_true
      result.exit_code.should eq(-1)
      (Time.instant - started).should be < 10.seconds
    end

    it "ends a running child on close" do
      runner = AmberCLI::MCP::CliRunner.new("ping.exe")
      results = Channel(AmberCLI::MCP::CliRunner::Outcome).new(1)
      spawn { results.send(runner.run(["-n", "30", "127.0.0.1"], chdir: Dir.tempdir)) }
      sleep 1.second
      runner.close
      results.receive.success?.should be_false
    end
  {% end %}

  it "distinguishes a missing child from a timeout" do
    result = AmberCLI::MCP::CliRunner.new("/nonexistent/amber").run(["new"], chdir: Dir.tempdir)
    result.timed_out?.should be_false
    result.success?.should be_false
    result.stderr.should start_with("Could not run /nonexistent/amber: ")
  end
end

{% skip_file unless flag?(:unix) %}

# Stands in for `amber new`: leads its own group as the real CLI does, starts a
# program that inherits its pipes, prints that program's pid and waits for it.
private GROUP_LEADER = <<-RUBY
  Process.setpgrp if ENV.delete("AMBER_MCP_LEAD_GROUP")
  pid = Process.spawn("sleep", "30")
  $stdout.puts(pid)
  $stdout.flush
  Process.wait(pid)
  RUBY

# As GROUP_LEADER, but ends at once and leaves its program running, in its own
# group or, with "detached" as the argument, in another one.
private LEAVING_LEADER = <<-RUBY
  Process.setpgrp if ENV.delete("AMBER_MCP_LEAD_GROUP")
  pid = Process.spawn("sleep", "30", pgroup: ARGV.first == "detached" ? true : nil)
  $stdout.puts(pid)
  $stdout.flush
  exit!(Integer(ENV.fetch("LEAVING_STATUS", "0")))
  RUBY

private def wait_until_gone(pid : Int64) : Bool
  eventually(2.seconds) { !Process.exists?(pid) }
end

# Cannot learn how its child ended, as when the operating system refuses the wait.
private class BlindCliRunner < AmberCLI::MCP::CliRunner
  protected def wait_for(process : Process) : Process::Status
    process.wait
    raise RuntimeError.new("no status")
  end
end

# The server stops at the moment the command starts.
private class ClosedWhileStartingCliRunner < AmberCLI::MCP::CliRunner
  protected def start(args : Array(String), chdir : String, stdout : IO::FileDescriptor, stderr : IO::FileDescriptor) : Process
    process = super
    close
    process
  end
end

# Loses its child's output after the first read.
private class DeafCliRunner < AmberCLI::MCP::CliRunner
  private class LosingStream < IO
    @reads : UInt8 = 0_u8

    def initialize(@source : IO) : Nil
    end

    def read(slice : Bytes) : Int32
      raise IO::Error.new("device gone") if @reads == 1
      @reads += 1
      @source.read(slice)
    end

    def write(slice : Bytes) : Nil
      raise IO::Error.new("read only")
    end
  end

  protected def capture(stream : IO) : AmberCLI::MCP::StreamCapture
    super(LosingStream.new(stream))
  end
end

describe AmberCLI::MCP::CliRunner do
  describe "#run" do
    it "captures streams and exit status separately in the requested directory" do
      with_mcp_tempdir do |dir|
        runner = AmberCLI::MCP::CliRunner.new("/bin/sh")
        result = runner.run(["-c", "printf out; printf err >&2; exit 3"], chdir: dir)
        result.stdout.should eq("out")
        result.stderr.should eq("err")
        result.combined_output.should eq("out\nerr")
        result.exit_code.should eq(3)
        result.timed_out?.should be_false
        result.output_complete?.should be_true

        where = runner.run(["-c", "pwd -P; exec 1>&-; cat"], chdir: dir)
        where.stdout.chomp.should eq(File.realpath(dir))
      end
    end

    context "at the boundary" do
      it "keeps all output of a child that fills both pipes to the limit and exits at once" do
        script = "$stdout.write('o' * 1_000_000); $stderr.write('e' * 1_000_000)"
        result = AmberCLI::MCP::CliRunner.new("ruby", retention_limit: 1_000_000_u32).run(["-e", script], chdir: Dir.tempdir)
        result.stdout.bytesize.should eq(1_000_000)
        result.stderr.bytesize.should eq(1_000_000)
        result.success?.should be_true
        result.output_complete?.should be_true
      end

      it "counts exit zero with no output as success" do
        runner = AmberCLI::MCP::CliRunner.new("/bin/sh")
        result = runner.run(["-c", "exit 0"], chdir: Dir.tempdir)
        result.success?.should be_true
        result.combined_output.should be_empty
      end
    end

    context "just past the boundary" do
      it "ends the programs a late child started and keeps the output so far" do
        started = Time.instant
        runner = AmberCLI::MCP::CliRunner.new("ruby", timeout: 2.seconds)
        result = runner.run(["-e", GROUP_LEADER], chdir: Dir.tempdir)
        result.timed_out?.should be_true
        result.exit_code.should eq(-1)
        wait_until_gone(result.stdout.to_i64).should be_true
        (Time.instant - started).should be < 10.seconds
      end

      it "says how much output it left out, and keeps the end" do
        script = "$stdout.write('x' + 'o' * 65_535 + 'z')"
        result = AmberCLI::MCP::CliRunner.new("ruby").run(["-e", script], chdir: Dir.tempdir)
        result.success?.should be_true
        result.stdout.should eq("#{"o" * 65_535}z")
        result.output_complete?.should be_false
        result.combined_output.should end_with("z\n[the first 1 bytes of stdout are left out]")
      end

      it "ends what a finished command left in its group, after success and after failure" do
        {"0" => 0, "3" => 3}.each do |status, exit_code|
          script = "ENV['LEAVING_STATUS'] = '#{status}'\n#{LEAVING_LEADER}"
          started = Time.instant
          result = AmberCLI::MCP::CliRunner.new("ruby").run(["-e", script], chdir: Dir.tempdir)
          result.exit_code.should eq(exit_code)
          result.output_complete?.should be_true
          wait_until_gone(result.stdout.to_i64).should be_true
          (Time.instant - started).should be < 10.seconds
        end
      end

      it "answers, and says so, when a program outside the group keeps the output open" do
        result = within(20.seconds) { AmberCLI::MCP::CliRunner.new("ruby").run(["-e", LEAVING_LEADER, "detached"], chdir: Dir.tempdir) }
        program = result.stdout.to_i64
        begin
          result.success?.should be_true
          result.output_complete?.should be_false
          result.combined_output.should contain("[stdout may be incomplete: a program that left the command's process group still held it open]")
          Process.exists?(program).should be_true
        ensure
          Process.signal(Signal::KILL, program)
        end
      end

      it "answers when it cannot learn how the command ended" do
        result = within(20.seconds) { BlindCliRunner.new("/bin/sh").run(["-c", "printf said"], chdir: Dir.tempdir) }
        result.success?.should be_false
        result.exit_code.should eq(-1)
        result.combined_output.should eq("said\n[could not learn how the command ended: no status]")
      end

      it "marks the output of a successful command whose stream failed" do
        result = DeafCliRunner.new("/bin/sh").run(["-c", "printf said"], chdir: Dir.tempdir)
        result.success?.should be_true
        result.stdout.should eq("said")
        result.output_complete?.should be_false
        result.combined_output.should eq("said\n[stdout may be incomplete: device gone]")
      end

      it "reports a child ended by a signal as 128 plus the signal" do
        result = AmberCLI::MCP::CliRunner.new("/bin/sh").run(["-c", "printf partial; kill -TERM $$"], chdir: Dir.tempdir)
        result.exit_code.should eq(143)
        result.timed_out?.should be_false
        result.stdout.should eq("partial")
        result.stderr.should be_empty
      end

      it "terminates a late child, reaps it and can run another command" do
        runner = AmberCLI::MCP::CliRunner.new("/bin/sh", timeout: 3.seconds)
        runner.run(["-c", "exit 0"], chdir: Dir.tempdir).success?.should be_true
        result = runner.run(["-c", "exec sleep 60"], chdir: Dir.tempdir)
        result.success?.should be_false
        result.timed_out?.should be_true
        result.exit_code.should eq(-1)
        runner.run(["-c", "exit 0"], chdir: Dir.tempdir).success?.should be_true
      end
    end
  end

  describe "#close" do
    it "ends a running child and what it started" do
      runner = AmberCLI::MCP::CliRunner.new("ruby")
      results = Channel(AmberCLI::MCP::CliRunner::Outcome).new(1)
      with_mcp_tempdir do |dir|
        marker = File.join(dir, "started")
        program = GROUP_LEADER.sub("Process.wait(pid)", "File.write(#{marker.inspect}, pid)\nProcess.wait(pid)")
        spawn(name: "MCP running child") { results.send(runner.run(["-e", program], chdir: dir)) }
        deadline = Time.instant + 10.seconds
        until File.exists?(marker)
          fail("the child did not start") if Time.instant >= deadline
          sleep 10.milliseconds
        end
        runner.close
        result = results.receive
        result.exit_code.should eq(137)
        result.timed_out?.should be_false
        wait_until_gone(result.stdout.to_i64).should be_true
      end
    end

    context "at the boundary" do
      it "ends a command that was being started at that moment" do
        started = Time.instant
        result = ClosedWhileStartingCliRunner.new("/bin/sh").run(["-c", "sleep 30"], chdir: Dir.tempdir)
        result.exit_code.should eq(137)
        (Time.instant - started).should be < 10.seconds
      end
    end

    context "just past the boundary" do
      it "starts nothing afterward, and is harmless when called again" do
        with_mcp_tempdir do |dir|
          runner = AmberCLI::MCP::CliRunner.new("/bin/sh")
          runner.run(["-c", "printf done"], chdir: dir).stdout.should eq("done")
          2.times { runner.close }
          refused = runner.run(["-c", "touch started"], chdir: dir)
          refused.success?.should be_false
          refused.exit_code.should eq(-1)
          refused.stderr.should eq("Could not run /bin/sh: the server is shutting down")
          Dir.empty?(dir).should be_true
        end
      end
    end
  end

  # setpgid can move this process back, so the specs leave its group as it was.
  describe ".lead_group" do
    it "makes this process the leader of its own group" do
      group = Process.pgid
      begin
        AmberCLI::MCP::CliRunner.lead_group
        Process.pgid.should eq(Process.pid)
      ensure
        LibC.setpgid(0, LibC::PidT.new(group))
      end
    end

    context "at the boundary" do
      it "accepts a process that already leads its group" do
        group = Process.pgid
        begin
          2.times { AmberCLI::MCP::CliRunner.lead_group }
          Process.pgid.should eq(Process.pid)
        ensure
          LibC.setpgid(0, LibC::PidT.new(group))
        end
      end
    end

    context "just past the boundary" do
      it "raises for a process that does not exist" do
        expect_raises(RuntimeError, "getpgid: No such process") do
          AmberCLI::MCP::CliRunner.lead_group(Int32::MAX.to_i64)
        end
      end
    end
  end
end
