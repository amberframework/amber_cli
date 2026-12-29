require "../amber_cli_spec"
require "../support/web_app_locks"
require "../../src/amber_cli/generators/web_app_dependency_plan"

private alias WebAppDependencyPlan = AmberCLI::Generators::WebAppDependencyPlan

private FROZEN_INSTALL_FOR_LATER = "minecart install --frozen  # For later installs"

private def plan_for(database : String, is_windows : Bool = false, should_skip_installation : Bool = false) : WebAppDependencyPlan
  WebAppDependencyPlan.decide(database, is_windows, should_skip_installation)
end

describe AmberCLI::Generators::WebAppDependencyPlan do
  describe ".decide" do
    it "ships the shared lock and installs exactly it for SQLite" do
      plan = plan_for("sqlite")

      plan.shard_lock.should eq(WebAppLocks::SHARED)
      plan.list_of_install_arguments.should eq(["install", "--frozen"])
      plan.should_install_now.should be_true
      plan.list_of_next_commands.should eq([FROZEN_INSTALL_FOR_LATER])
    end

    context "at the boundary: each database, platform and choice about installing" do
      it "ships PostgreSQL the SQLite lock, byte for byte" do
        plan_for("pg").shard_lock.should eq(WebAppLocks::SHARED)
      end

      it "ships MySQL the same entries plus mysql" do
        plan_for("mysql").shard_lock.should eq(WebAppLocks::MYSQL)
        WebAppLocks::MYSQL.should start_with(WebAppLocks::SHARED)
      end

      it "ships Windows no lock and lets Minecart resolve the pins" do
        plan = plan_for("sqlite", is_windows: true)

        plan.shard_lock.should be_nil
        plan.list_of_install_arguments.should eq(["install", "--strict-pinning"])
        plan.should_install_now.should be_true
        plan.list_of_next_commands.should eq([FROZEN_INSTALL_FOR_LATER])
      end

      it "with --no-deps, ships the lock and names the frozen install, then the assistant files" do
        plan = plan_for("sqlite", should_skip_installation: true)

        plan.shard_lock.should eq(WebAppLocks::SHARED)
        plan.should_install_now.should be_false
        plan.list_of_next_commands.should eq(["minecart install --frozen", "minecart assistant init"])
      end

      it "with --no-deps on Windows, names the install that writes the lock first" do
        plan = plan_for("sqlite", is_windows: true, should_skip_installation: true)

        plan.shard_lock.should be_nil
        plan.should_install_now.should be_false
        plan.list_of_next_commands.should eq(["minecart install --strict-pinning", "minecart assistant init", FROZEN_INSTALL_FOR_LATER])
      end

      # Each rule below reads the plan alone, for all twelve combinations.
      it "keeps its rules in every combination" do
        number_of_combinations = 0_u8
        AmberCLI::Commands::NewCommand::VALID_DATABASES.each do |database|
          [false, true].each do |is_windows|
            [false, true].each do |should_skip_installation|
              plan = plan_for(database, is_windows, should_skip_installation)
              number_of_combinations += 1

              # An app installs frozen exactly when it ships a lock.
              plan.list_of_install_arguments.includes?("--frozen").should eq(!plan.shard_lock.nil?)
              # It ships one on every platform but Windows, whatever --no-deps says.
              plan.shard_lock.nil?.should eq(is_windows)
              # A shipped lock passes the check `amber new` makes after the install.
              if shard_lock = plan.shard_lock
                AmberCLI::Commands::NewCommand.minecart_lock_problem(shard_lock, database).should be_nil
                shard_lock.includes?("\n  mysql:\n").should eq(database == "mysql")
              end
              # The first install is either run or named, never both.
              plan.should_install_now.should eq(!should_skip_installation)
              plan.list_of_next_commands.includes?(plan.install_command).should eq(should_skip_installation)
              plan.list_of_next_commands.includes?("minecart assistant init").should eq(should_skip_installation)
            end
          end
        end
        number_of_combinations.should eq(12_u8)
      end
    end

    context "just past the boundary: a database amber new does not generate" do
      it "raises on every platform" do
        [false, true].each do |is_windows|
          error = expect_raises(AmberCLI::UnknownDatabaseError) { plan_for("oracle", is_windows) }
          error.message.should eq("No pinned releases for database 'oracle' (expected pg, mysql or sqlite)")
        end
      end
    end
  end

  # collar: none, it joins the plan's own arguments and refuses nothing
  describe "#install_command" do
    it "is the first install as a person types it" do
      plan_for("pg").install_command.should eq("minecart install --frozen")
      plan_for("pg", is_windows: true).install_command.should eq("minecart install --strict-pinning")
    end
  end
end
