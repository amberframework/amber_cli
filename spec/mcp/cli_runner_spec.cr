require "./spec_helper"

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
      it "counts exit zero with no output as success" do
        runner = AmberCLI::MCP::CliRunner.new("/bin/sh")
        result = runner.run(["-c", "exit 0"], chdir: Dir.tempdir)
        result.success?.should be_true
        result.combined_output.should be_empty
      end
    end

    context "just past the boundary" do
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
end
