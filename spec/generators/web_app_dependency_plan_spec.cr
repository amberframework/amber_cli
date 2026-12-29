require "../amber_cli_spec"
require "../support/web_app_locks"
require "../../src/amber_cli/generators/web_app_dependency_plan"

private alias WebAppDependencyPlan = AmberCLI::Generators::WebAppDependencyPlan

private FROZEN_INSTALL_FOR_LATER = "minecart install --frozen  # For later installs"

private def plan_for(database : String, is_windows : Bool = false, should_skip_installation : Bool = false) : WebAppDependencyPlan
  WebAppDependencyPlan.decide(database, is_windows, should_skip_installation)
end

# The lock in a folder that held *lock_found* once *plan* has been written there.
private def lock_left_by(plan : WebAppDependencyPlan, lock_found : String?) : String?
  SpecHelper.within_temp_directory do |temp_dir|
    lock_path = File.join(temp_dir, "shard.lock")
    File.write(lock_path, lock_found) if lock_found
    plan.write_shard_lock(temp_dir)
    File.exists?(lock_path) ? File.read(lock_path) : nil
  end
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

      # Every plan, in an empty folder and in one that holds another database's lock.
      it "keeps its rules in every combination" do
        number_of_combinations = 0_u8
        AmberCLI::Commands::NewCommand::VALID_DATABASES.each do |database|
          other_lock = WebAppLocks.for(database == "mysql" ? "sqlite" : "mysql")
          [false, true].each do |is_windows|
            [false, true].each do |should_skip_installation|
              plan = plan_for(database, is_windows, should_skip_installation)

              [nil, other_lock].each do |lock_found|
                number_of_combinations += 1
                lock_left = lock_left_by(plan, lock_found)

                # The folder ends with this plan's lock or none, whatever it held.
                lock_left.should eq(plan.shard_lock)
                # Nobody's first install is a frozen one without a lock to read.
                first_command = plan.should_install_now ? plan.install_command : plan.list_of_readme_commands.first
                first_command.includes?("--frozen").should eq(!lock_left.nil?)
              end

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
              # The README opens with every command that is still to run.
              plan.list_of_readme_commands.should eq(
                should_skip_installation ? plan.list_of_next_commands : ["minecart install --frozen"])
              # It says who writes the lock.
              plan.readme_lock_note.starts_with?("`amber new` writes a `shard.lock`").should eq(!is_windows)
              plan.readme_lock_note.starts_with?("Minecart writes `shard.lock`").should eq(is_windows)
            end
          end
        end
        number_of_combinations.should eq(24_u8)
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

  # collar: none, it writes the text the plan already holds and refuses nothing
  describe "#write_shard_lock" do
    it "writes the lock into an empty folder, and none on Windows" do
      lock_left_by(plan_for("mysql"), nil).should eq(WebAppLocks::MYSQL)
      lock_left_by(plan_for("mysql", is_windows: true), nil).should be_nil
    end

    it "replaces a SQLite lock when the new app uses MySQL, and removes it on Windows" do
      lock_left_by(plan_for("mysql"), WebAppLocks::SHARED).should eq(WebAppLocks::MYSQL)
      lock_left_by(plan_for("mysql", is_windows: true), WebAppLocks::SHARED).should be_nil
    end
  end

  # collar: none, it chooses between fixed commands and refuses nothing
  describe "#list_of_readme_commands" do
    it "opens with the install a clone needs, or with what --no-deps left to run" do
      plan_for("sqlite").list_of_readme_commands.should eq(["minecart install --frozen"])
      plan_for("sqlite", is_windows: true).list_of_readme_commands.should eq(["minecart install --frozen"])
      plan_for("sqlite", should_skip_installation: true).list_of_readme_commands
        .should eq(["minecart install --frozen", "minecart assistant init"])
      plan_for("sqlite", is_windows: true, should_skip_installation: true).list_of_readme_commands
        .should eq(["minecart install --strict-pinning", "minecart assistant init", FROZEN_INSTALL_FOR_LATER])
    end
  end

  # collar: none, it chooses between fixed sentences and refuses nothing
  describe "#readme_lock_note" do
    it "says who writes the lock" do
      plan_for("sqlite").readme_lock_note.should eq(
        "`amber new` writes a `shard.lock` with `sha256-v2:` checksums. Minecart installs\n" \
        "exactly what it records and adds `.claude/` assistant files.")
      plan_for("sqlite", is_windows: true).readme_lock_note.should eq(
        "Minecart writes `shard.lock` with a `sha256-v2:` checksum for every dependency\n" \
        "during the first install, and adds `.claude/` assistant files.")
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
