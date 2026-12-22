require "../spec_helper"
require "file_utils"

private def with_helpers_temp_dir(&)
  dir = File.tempname("amber_helpers_spec")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe Amber::CLI::Helpers do
  describe ".run" do
    it "parses quoted command paths and arguments without invoking a shell" do
      with_helpers_temp_dir do |dir|
        bin_dir = File.join(dir, "my tools")
        Dir.mkdir_p(bin_dir)
        marker = File.join(dir, "ran.txt")
        script = File.join(bin_dir, "write_marker")
        File.write(script, "#!/bin/sh\nprintf '%s' \"$1\" > \"#{marker}\"\n")
        File.chmod(script, 0o755)

        result = Amber::CLI::Helpers.run("#{Process.quote(script)} hello_world")
        result.should be_a(Process::Status)
        if result.is_a?(Process::Status)
          result.success?.should be_true
        end
        File.read(marker).should eq("hello_world")
      end
    end

    it "does not execute shell metacharacters by default" do
      with_helpers_temp_dir do |dir|
        marker = File.join(dir, "injected")
        result = Amber::CLI::Helpers.run("amber_nonexistent_cmd; touch #{Process.quote(marker)}")
        result.should be_a(IO::Error)
        File.exists?(marker).should be_false
      end
    end

    it "spawns an async process when wait is false" do
      result = Amber::CLI::Helpers.run("env true", wait: false)
      result.should be_a(Process)
      if result.is_a?(Process)
        result.wait.success?.should be_true
      end
    end

    it "runs shell pipelines when shell is explicitly true" do
      with_helpers_temp_dir do |dir|
        marker = File.join(dir, "shell_ok")
        result = Amber::CLI::Helpers.run("true && touch #{Process.quote(marker)}", wait: true, shell: true)
        result.should be_a(Process::Status)
        if result.is_a?(Process::Status)
          result.success?.should be_true
        end
        File.exists?(marker).should be_true
      end
    end

    context "at the boundary" do
      it "returns nil for an empty or whitespace-only command" do
        Amber::CLI::Helpers.run("").should be_nil
        Amber::CLI::Helpers.run("   \t  ").should be_nil
      end
    end

    context "just past the boundary" do
      it "returns ArgumentError for an unterminated quote" do
        result = Amber::CLI::Helpers.run(%("unterminated))
        result.should_not be_a(Process::Status)
        result.should be_a(ArgumentError)
      end

      it "returns IO::Error for a nonexistent executable" do
        result = Amber::CLI::Helpers.run("amber_cli_nonexistent_binary_99999 --flag")
        result.should_not be_a(Process::Status)
        result.should be_a(IO::Error)
      end
    end
  end
end
