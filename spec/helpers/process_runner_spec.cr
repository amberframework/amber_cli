require "../spec_helper"
require "file_utils"
require "../../src/amber_cli/helpers/process_runner"

private class RecordedProcessRunnerExit < Exception
end

private class TestableProcessRunner < Sentry::ProcessRunner
  def trigger_start(task_to_start = :all, skip_build = false)
    start_processes(task_to_start, skip_build)
  end

  def trigger_run_commands(skip_build = false, task_to_start = :all)
    run_commands(skip_build, task_to_start)
  end

  def wait_all : Nil
    @processes.each_value do |list|
      list.each { |process| process.wait unless process.terminated? }
    end
  end

  protected def exit_on_failure : NoReturn
    raise RecordedProcessRunnerExit.new("exited")
  end
end

private def with_process_runner_temp_dir(&)
  dir = File.tempname("amber_process_runner_spec")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe Sentry::ProcessRunner do
  describe "#run_commands" do
    it "runs a successful task build command exactly once before starting the task" do
      with_process_runner_temp_dir do |dir|
        counter_file = File.join(dir, "build_count.txt")
        runner = TestableProcessRunner.new(
          process_name: "demo",
          build_commands: {"assets" => "printf x >> #{Process.quote(counter_file)}"},
          run_commands: {"assets" => "true"},
        )
        begin
          runner.trigger_run_commands(skip_build: false, task_to_start: "assets")
          runner.wait_all

          File.read(counter_file).should eq("x")
          runner.processes["assets"].size.should eq(1)
        ensure
          runner.wait_all
        end
      end
    end

    context "at the boundary: task build command fails" do
      it "runs the build command once and skips starting the task process" do
        with_process_runner_temp_dir do |dir|
          counter_file = File.join(dir, "failed_build_count.txt")
          runner = TestableProcessRunner.new(
            process_name: "demo",
            build_commands: {"assets" => "printf x >> #{Process.quote(counter_file)} && exit 1"},
            run_commands: {"assets" => "true"},
          )
          runner.trigger_run_commands(skip_build: false, task_to_start: "assets")

          File.read(counter_file).should eq("x")
          runner.processes["assets"]?.should be_nil
        end
      end
    end
  end

  describe "#start_processes" do
    it "starts the run task and marks app_running? true for a valid run command" do
      runner = TestableProcessRunner.new(
        process_name: "demo",
        build_commands: {"run" => "true"},
        run_commands: {"run" => "env true"},
      )
      begin
        runner.trigger_start("run", skip_build: true)
        runner.app_running?.should be_true
        runner.processes["run"].size.should eq(1)
      ensure
        runner.wait_all
      end
    end

    context "at the boundary: run command with a quoted path containing spaces" do
      it "starts the binary whose path contains spaces without splitting it" do
        with_process_runner_temp_dir do |dir|
          bin_dir = File.join(dir, "bin")
          Dir.mkdir_p(bin_dir)
          marker = File.join(dir, "started.txt")
          script = File.join(bin_dir, "my app")
          File.write(script, "#!/bin/sh\nprintf ok > #{Process.quote(marker)}\n")
          File.chmod(script, 0o755)

          runner = TestableProcessRunner.new(
            process_name: "my app",
            build_commands: {"run" => "true"},
            run_commands: {"run" => Process.quote(script)},
          )
          begin
            runner.trigger_start("run", skip_build: true)
            runner.wait_all
            runner.app_running?.should be_true
            File.read(marker).should eq("ok")
          ensure
            runner.wait_all
          end
        end
      end
    end

    context "just past the boundary: empty or whitespace-only run command" do
      it "exits with failure and does not mark the app as running" do
        ["", "   \t  "].each do |empty_command|
          runner = TestableProcessRunner.new(
            process_name: "demo",
            build_commands: {"run" => "true"},
            run_commands: {"run" => empty_command},
          )

          expect_raises(RecordedProcessRunnerExit) do
            runner.trigger_start("run", skip_build: true)
          end
          runner.app_running?.should be_false
          runner.processes["run"]?.should be_nil
        end
      end
    end
  end
end
