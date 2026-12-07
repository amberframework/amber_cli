require "../spec_helper"
require "../../src/amber_cli/commands/database"

private class RecordedDatabaseExit < Exception
  getter? error : Bool

  def initialize(message : String, @error : Bool)
    super(message)
  end
end

private class RecordingDatabaseCommand < AmberCLI::Commands::DatabaseCommand
  getter info_messages = [] of String

  def initialize(@custom_seed_command : String)
    super("database")
  end

  def seed_command : String
    @custom_seed_command
  end

  protected def info(message : String)
    @info_messages << message
  end

  protected def exit!(message : String = "", error : Bool = false) : NoReturn
    raise RecordedDatabaseExit.new(message, error)
  end
end

describe AmberCLI::Commands::DatabaseCommand do
  describe "#execute" do
    it "prints Seeded database when the seed command succeeds" do
      command = RecordingDatabaseCommand.new("env true")
      command.parse_and_execute(["seed"])

      command.info_messages.should eq(["Seeded database"])
    end

    context "at the boundary: seed command exits with a non-zero status" do
      it "exits with an error and does not print Seeded database" do
        dir = File.tempname("amber_db_seed_spec")
        Dir.mkdir_p(dir)
        begin
          script = File.join(dir, "fail_seed.sh")
          File.write(script, "#!/bin/sh\nexit 7\n")
          File.chmod(script, 0o755)

          command = RecordingDatabaseCommand.new(Process.quote(script))
          ex = expect_raises(RecordedDatabaseExit) do
            command.parse_and_execute(["seed"])
          end

          ex.error?.should be_true
          ex.message.to_s.should contain("7")
          command.info_messages.should_not contain("Seeded database")
        ensure
          FileUtils.rm_rf(dir)
        end
      end
    end

    context "just past the boundary: missing executable or empty seed command" do
      it "exits with an error without printing Seeded database" do
        missing = RecordingDatabaseCommand.new("amber_cli_nonexistent_seed_cmd_99999")
        missing_ex = expect_raises(RecordedDatabaseExit) do
          missing.parse_and_execute(["seed"])
        end
        missing_ex.error?.should be_true
        missing.info_messages.should be_empty

        blank = RecordingDatabaseCommand.new("   ")
        blank_ex = expect_raises(RecordedDatabaseExit) do
          blank.parse_and_execute(["seed"])
        end
        blank_ex.error?.should be_true
        blank.info_messages.should be_empty
      end
    end
  end
end
