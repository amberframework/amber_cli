require "./spec_helper"

# Stands in for `amber new`: leads its own group as the real CLI does, starts a
# program that inherits its pipes, prints that program's pid and waits for it.
private GROUP_LEADER = <<-RUBY
  Process.setpgrp if ENV.delete("AMBER_MCP_LEAD_GROUP")
  pid = Process.spawn("sleep", "30")
  $stdout.puts(pid)
  $stdout.flush
  Process.wait(pid)
  RUBY

private def wait_until_gone(pid : Int64) : Bool
  deadline = Time.instant + 2.seconds
  while Process.exists?(pid)
    return false if Time.instant >= deadline
    sleep 10.milliseconds
  end
  true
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
      end
    end

    context "at the boundary" do
      it "keeps all output of a child that fills both pipes and exits at once" do
        script = "$stdout.write('o' * 1_000_000); $stderr.write('e' * 1_000_000)"
        result = AmberCLI::MCP::CliRunner.new("ruby").run(["-e", script], chdir: Dir.tempdir)
        result.stdout.bytesize.should eq(1_000_000)
        result.stderr.bytesize.should eq(1_000_000)
        result.success?.should be_true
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

      it "answers when a program the child left behind still holds the pipes" do
        started = Time.instant
        result = AmberCLI::MCP::CliRunner.new("/bin/sh").run(["-c", "sleep 8 & printf started"], chdir: Dir.tempdir)
        result.success?.should be_true
        result.timed_out?.should be_false
        result.stdout.should eq("started")
        (Time.instant - started).should be < 6.seconds
      end

      it "reports a child ended by a signal as 128 plus the signal" do
        result = AmberCLI::MCP::CliRunner.new("/bin/sh").run(["-c", "printf partial; kill -TERM $$"], chdir: Dir.tempdir)
        result.exit_code.should eq(143)
        result.timed_out?.should be_false
        result.stdout.should eq("partial")
        result.stderr.should be_empty
      end

      it "terminates a late child, reaps it and can run another command" do
        runner = AmberCLI::MCP::CliRunner.new("/bin/sh", timeout: 250.milliseconds)
        runner.run(["-c", "exit 0"], chdir: Dir.tempdir).success?.should be_true
        result = runner.run(["-c", "exec sleep 5"], chdir: Dir.tempdir)
        result.success?.should be_false
        result.timed_out?.should be_true
        result.exit_code.should eq(-1)
        runner.run(["-c", "exit 0"], chdir: Dir.tempdir).success?.should be_true
      end

      it "distinguishes a missing child from a timeout" do
        result = AmberCLI::MCP::CliRunner.new("/nonexistent/amber").run(["new"], chdir: Dir.tempdir)
        result.timed_out?.should be_false
        result.success?.should be_false
        result.stderr.should start_with("Could not run /nonexistent/amber: ")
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
      it "does nothing when no child runs" do
        runner = AmberCLI::MCP::CliRunner.new("/bin/sh")
        runner.close
        runner.run(["-c", "exit 0"], chdir: Dir.tempdir).success?.should be_true
      end
    end

    context "just past the boundary" do
      it "leaves a finished child's result alone and still reports later failures" do
        runner = AmberCLI::MCP::CliRunner.new("/bin/sh")
        finished = runner.run(["-c", "printf done"], chdir: Dir.tempdir)
        runner.close
        finished.stdout.should eq("done")
        failed = runner.run(["-c", "exit 3"], chdir: Dir.tempdir)
        failed.success?.should be_false
        failed.exit_code.should eq(3)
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
