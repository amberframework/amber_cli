require "../amber_cli_spec"
require "../support/stopping_new_command"
require "../support/web_app_locks"
require "../../src/amber_cli/commands/new_command"

# Minecart writes the lock on Windows, and installs the shipped one elsewhere.
private FIRST_INSTALL_OPTION = {{ flag?(:win32) ? "--strict-pinning" : "--frozen" }}

# Creates locked_app in the current folder with *list_of_options*.
private def create_web_app(list_of_options : Array(String)) : StoppingNewCommand
  command = StoppingNewCommand.new("new")
  command.parse_and_execute(["locked_app", "--type=web", "--skip-agent-setup"] + list_of_options)
  command
end

private def with_path(path : String, &)
  previous_path = ENV["PATH"]?
  ENV["PATH"] = path
  begin
    yield
  ensure
    ENV["PATH"] = previous_path
  end
end

# Puts a `minecart` first on PATH that records its arguments and the lock it
# was given, runs *shell_lines* for `install`, and writes the assistant file.
private def with_stand_in_minecart(temp_dir : String, shell_lines : String, &)
  tools = File.join(temp_dir, "tools")
  recorded_commands_path = File.join(temp_dir, "recorded_commands")
  Dir.mkdir(tools)
  stand_in = File.join(tools, "minecart")
  File.write(stand_in, <<-SHELL)
    #!/bin/sh
    echo "$*" >> '#{recorded_commands_path}'
    if [ "$1" = install ]; then
      cp shard.lock '#{File.join(temp_dir, "lock_at_install")}'
      #{shell_lines}
    else
      mkdir -p .claude && echo guide > .claude/CLAUDE.md
    fi
    SHELL
  File.chmod(stand_in, 0o755)
  with_path("#{tools}:#{ENV["PATH"]?}") { yield recorded_commands_path }
end

describe AmberCLI::Commands::NewCommand do
  describe ".find_minecart_executable" do
    it "selects Minecart for checksum-verified installs" do
      lookup_calls = [] of String
      executable = AmberCLI::Commands::NewCommand.find_minecart_executable(
        ->(command : String) do
          lookup_calls << command
          command == "minecart" ? "/tools/minecart" : "/tools/other"
        end
      )

      executable.should eq("/tools/minecart")
      lookup_calls.should eq(["minecart"])
    end

    it "returns nil rather than selecting an unverified installer" do
      executable = AmberCLI::Commands::NewCommand.find_minecart_executable(
        ->(command : String) { nil }
      )

      executable.should be_nil
    end
  end

  describe ".minecart_lock_problem" do
    amber_lock_entry = <<-LOCK
    amber:
      git: https://github.com/amberframework/amber.git
      version: #{AmberCLI::AmberRelease::VERSION}+git.commit.#{AmberCLI::AmberRelease::COMMIT}
      checksum: #{AmberCLI::AmberRelease::CHECKSUM}
  LOCK

    grant_lock_entry = <<-LOCK
    grant:
      git: https://github.com/crimson-knight/grant.git
      version: #{AmberCLI::GrantRelease::VERSION}+git.commit.#{AmberCLI::GrantRelease::COMMIT}
      checksum: #{AmberCLI::GrantRelease::CHECKSUM}
  LOCK

    asset_pipeline_lock_entry = <<-LOCK
    asset_pipeline:
      git: https://github.com/amberframework/asset_pipeline.git
      version: #{AmberCLI::AssetPipelineRelease::VERSION}+git.commit.#{AmberCLI::AssetPipelineRelease::COMMIT}
      checksum: #{AmberCLI::AssetPipelineRelease::CHECKSUM}
  LOCK

    # Amber and crystal-mysql ask for Beryl, and Amber for Mica, by version
    # only, so Minecart locks both at their bare version.
    beryl_lock_entry = <<-LOCK
    beryl:
      git: https://github.com/amberframework/beryl.git
      version: #{AmberCLI::BerylRelease::VERSION}
      checksum: #{AmberCLI::BerylRelease::CHECKSUM}
  LOCK

    mica_lock_entry = <<-LOCK
    mica:
      git: https://github.com/amberframework/mica.git
      version: #{AmberCLI::MicaRelease::VERSION}
      checksum: #{AmberCLI::MicaRelease::CHECKSUM}
  LOCK

    # Grant asks for db by version only.
    db_lock_entry = <<-LOCK
    db:
      git: https://github.com/crystal-lang/crystal-db.git
      version: #{AmberCLI::CrystalDbRelease::VERSION}
      checksum: #{AmberCLI::CrystalDbRelease::CHECKSUM}
  LOCK

    pinned_entries = [amber_lock_entry, grant_lock_entry, asset_pipeline_lock_entry, beryl_lock_entry, mica_lock_entry, db_lock_entry].join("\n")

    it "accepts a lock with Amber, Grant, asset_pipeline, Beryl, Mica and db at their pinned releases and checksums" do
      lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").should be_nil
    end

    it "accepts the git-tree checksums an older Minecart records" do
      older_entries = pinned_entries
        .sub(AmberCLI::AmberRelease::CHECKSUM, "git-tree:#{AmberCLI::AmberRelease::TREE}")
        .sub(AmberCLI::GrantRelease::CHECKSUM, "git-tree:#{AmberCLI::GrantRelease::TREE}")
        .sub(AmberCLI::AssetPipelineRelease::CHECKSUM, "git-tree:#{AmberCLI::AssetPipelineRelease::TREE}")
        .sub(AmberCLI::BerylRelease::CHECKSUM, "git-tree:#{AmberCLI::BerylRelease::TREE}")
        .sub(AmberCLI::MicaRelease::CHECKSUM, "git-tree:#{AmberCLI::MicaRelease::TREE}")
        .sub(AmberCLI::CrystalDbRelease::CHECKSUM, "git-tree:#{AmberCLI::CrystalDbRelease::TREE}")
      lock = "version: 2.0\nshards:\n#{older_entries}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").should be_nil
    end

    it "accepts Beryl locked at its commit, as when the app pins it by commit" do
      lock = "version: 2.0\nshards:\n#{pinned_entries.sub("version: #{AmberCLI::BerylRelease::VERSION}\n", "version: #{AmberCLI::BerylRelease::VERSION}+git.commit.#{AmberCLI::BerylRelease::COMMIT}\n")}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").should be_nil
    end

    amber_problem = "Minecart locked Amber at a revision other than v2.0.0-beta.26 " \
                    "(commit #{AmberCLI::AmberRelease::COMMIT}, checksum #{AmberCLI::AmberRelease::CHECKSUM})"

    it "rejects an Amber commit off by one hex digit or a missing version line" do
      commit = AmberCLI::AmberRelease::COMMIT
      other_commit = commit[0...-1] + (commit.ends_with?('0') ? "1" : "0")
      lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock.sub(commit, other_commit), "sqlite").should eq(amber_problem)
      without_version = lock.sub("    version: #{AmberCLI::AmberRelease::VERSION}+git.commit.#{commit}\n", "")
      AmberCLI::Commands::NewCommand.minecart_lock_problem(without_version, "sqlite").should eq(amber_problem)
    end

    it "rejects a lock that leaves out Amber" do
      lock = "version: 2.0\nshards:\n#{[grant_lock_entry, asset_pipeline_lock_entry, beryl_lock_entry, mica_lock_entry].join("\n")}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").should eq("Minecart did not lock Amber")
    end

    it "rejects a lock whose Amber entry has no checksum" do
      lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
      without_checksum = lock.sub("    checksum: #{AmberCLI::AmberRelease::CHECKSUM}\n", "")
      AmberCLI::Commands::NewCommand.minecart_lock_problem(without_checksum, "sqlite")
        .should eq("Minecart did not lock every dependency with exactly one checksum")
    end

    grant_problem = "Minecart locked Grant at a revision other than v0.32.5 " \
                    "(commit #{AmberCLI::GrantRelease::COMMIT}, checksum #{AmberCLI::GrantRelease::CHECKSUM})"

    it "rejects a Grant commit off by one hex digit or a missing version line" do
      commit = AmberCLI::GrantRelease::COMMIT
      other_commit = commit[0...-1] + (commit.ends_with?('0') ? "1" : "0")
      lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock.sub(commit, other_commit), "sqlite").should eq(grant_problem)
      without_version = lock.sub("    version: #{AmberCLI::GrantRelease::VERSION}+git.commit.#{commit}\n", "")
      AmberCLI::Commands::NewCommand.minecart_lock_problem(without_version, "sqlite").should eq(grant_problem)
    end

    it "rejects a lock that leaves out Grant" do
      lock = "version: 2.0\nshards:\n#{[amber_lock_entry, asset_pipeline_lock_entry, beryl_lock_entry, mica_lock_entry].join("\n")}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").should eq("Minecart did not lock Grant")
    end

    it "rejects a lock that leaves out Beryl or Mica" do
      without_beryl = [amber_lock_entry, grant_lock_entry, asset_pipeline_lock_entry, mica_lock_entry].join("\n")
      AmberCLI::Commands::NewCommand.minecart_lock_problem("version: 2.0\nshards:\n#{without_beryl}\n", "sqlite").should eq("Minecart did not lock Beryl")
      without_mica = [amber_lock_entry, grant_lock_entry, asset_pipeline_lock_entry, beryl_lock_entry].join("\n")
      AmberCLI::Commands::NewCommand.minecart_lock_problem("version: 2.0\nshards:\n#{without_mica}\n", "pg").should eq("Minecart did not lock Mica")
    end

    it "rejects a lock that leaves out db, or holds another version of it" do
      without_db = [amber_lock_entry, grant_lock_entry, asset_pipeline_lock_entry, beryl_lock_entry, mica_lock_entry].join("\n")
      AmberCLI::Commands::NewCommand.minecart_lock_problem("version: 2.0\nshards:\n#{without_db}\n", "sqlite").should eq("Minecart did not lock crystal-db")
      other_version = "version: 2.0\nshards:\n#{pinned_entries.sub("version: 0.15.0\n", "version: 0.14.0\n")}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(other_version, "sqlite")
        .should eq("Minecart locked crystal-db at a revision other than v0.15.0 " \
                   "(commit ec7b045b3e2cf5962c029bf676f238f812f40872, " \
                   "checksum sha256-v2:e7bed32e11b4d05384a5f2795808ac86682594a390c3c7b5a12d7e961f7b07f8)")
    end

    it "rejects a lock with asset_pipeline at another commit" do
      other_commit = "2" * 40
      lock = "version: 2.0\nshards:\n#{pinned_entries.sub(AmberCLI::AssetPipelineRelease::COMMIT, other_commit)}\n"
      problem = AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite")
      problem.to_s.should contain("Minecart locked asset_pipeline at a revision other than v#{AmberCLI::AssetPipelineRelease::VERSION}")
    end

    it "rejects a lock with Beryl at another bare version, or at another commit" do
      other_version = "version: 2.0\nshards:\n#{pinned_entries.sub("version: #{AmberCLI::BerylRelease::VERSION}\n", "version: 0.2.4\n")}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(other_version, "sqlite").to_s
        .should contain("Minecart locked Beryl at a revision other than v#{AmberCLI::BerylRelease::VERSION}")
      other_commit = "version: 2.0\nshards:\n#{pinned_entries.sub("version: #{AmberCLI::BerylRelease::VERSION}\n", "version: #{AmberCLI::BerylRelease::VERSION}+git.commit.#{"5" * 40}\n")}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(other_commit, "sqlite").to_s.should contain("Minecart locked Beryl")
    end

    {% unless flag?(:win32) %}
      it "rejects a lock whose Grant checksum differs from the pinned release" do
        checksum = AmberCLI::GrantRelease::CHECKSUM
        other_checksum = checksum[0...-1] + (checksum.ends_with?('0') ? "1" : "0")
        lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock.sub(checksum, other_checksum), "sqlite").should eq(grant_problem)
        without_checksum = lock.sub("    checksum: #{checksum}\n", "")
        AmberCLI::Commands::NewCommand.minecart_lock_problem(without_checksum, "sqlite")
          .should eq("Minecart did not lock every dependency with exactly one checksum")
      end

      it "rejects a lock whose Amber checksum differs from the pinned release" do
        checksum = AmberCLI::AmberRelease::CHECKSUM
        other_checksum = checksum[0...-1] + (checksum.ends_with?('0') ? "1" : "0")
        lock = "version: 2.0\nshards:\n#{pinned_entries.sub(checksum, other_checksum)}\n"
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").should eq(amber_problem)
      end

      # A bare version names no commit, so the checksum is all that holds the
      # entry to the release.
      it "rejects Beryl or Mica at their bare version with another checksum" do
        other_checksum = "sha256-v2:#{"0" * 64}"
        beryl_lock = "version: 2.0\nshards:\n#{pinned_entries.sub(AmberCLI::BerylRelease::CHECKSUM, other_checksum)}\n"
        beryl_problem = AmberCLI::Commands::NewCommand.minecart_lock_problem(beryl_lock, "sqlite").to_s
        beryl_problem.should contain("Minecart locked Beryl")
        beryl_problem.should contain(AmberCLI::BerylRelease::CHECKSUM)
        mica_lock = "version: 2.0\nshards:\n#{pinned_entries.sub(AmberCLI::MicaRelease::CHECKSUM, "git-tree:#{"4" * 40}")}\n"
        AmberCLI::Commands::NewCommand.minecart_lock_problem(mica_lock, "pg").to_s.should contain("Minecart locked Mica")
      end
    {% end %}

    it "rejects a lock where one entry has two checksums and another has none" do
      amber_with_two_checksums = amber_lock_entry + "\n    checksum: git-tree:#{AmberCLI::AmberRelease::TREE}"
      lock = "version: 2.0\nshards:\n#{amber_with_two_checksums}\n  grant:\n    git: https://github.com/crimson-knight/grant.git\n    version: 0.23.4\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").to_s.should contain("exactly one checksum")
    end

    it "rejects a dependency without a checksum" do
      lock = "version: 2.0\nshards:\n#{amber_lock_entry}\n  grant:\n    git: https://github.com/crimson-knight/grant.git\n    version: 0.23.4\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").to_s.should contain("exactly one checksum")
    end

    it "accepts a pg lock with the pinned releases at their pins and checksums" do
      lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
      AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "pg").should be_nil
    end

    describe "for a MySQL application" do
      mysql_lock_entry = <<-LOCK
      mysql:
        git: https://github.com/crimson-knight/crystal-mysql.git
        version: #{AmberCLI::CrystalMysqlRelease::VERSION}+git.commit.#{AmberCLI::CrystalMysqlRelease::COMMIT}
        checksum: #{AmberCLI::CrystalMysqlRelease::CHECKSUM}
    LOCK

      mysql_entries = "#{pinned_entries}\n#{mysql_lock_entry}"

      it "accepts a lock with crystal-mysql at its pinned commit and checksum" do
        lock = "version: 2.0\nshards:\n#{mysql_entries}\n"
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "mysql").should be_nil
      end

      it "accepts the git-tree checksum an older Minecart records for crystal-mysql" do
        older_entries = mysql_entries.sub(AmberCLI::CrystalMysqlRelease::CHECKSUM, "git-tree:#{AmberCLI::CrystalMysqlRelease::TREE}")
        lock = "version: 2.0\nshards:\n#{older_entries}\n"
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "mysql").should be_nil
      end

      it "rejects a lock that leaves out crystal-mysql" do
        lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "mysql").should eq("Minecart did not lock crystal-mysql")
      end

      it "rejects a lock with crystal-mysql at another commit" do
        lock = "version: 2.0\nshards:\n#{mysql_entries.sub(AmberCLI::CrystalMysqlRelease::COMMIT, "3" * 40)}\n"
        problem = AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "mysql")
        problem.to_s.should contain("Minecart locked crystal-mysql at a revision other than v#{AmberCLI::CrystalMysqlRelease::VERSION}")
      end

      {% unless flag?(:win32) %}
        it "rejects a lock whose crystal-mysql checksum differs from the pinned release" do
          other_checksum = "sha256-v2:#{"0" * 64}"
          lock = "version: 2.0\nshards:\n#{mysql_entries.sub(AmberCLI::CrystalMysqlRelease::CHECKSUM, other_checksum)}\n"
          problem = AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "mysql")
          problem.to_s.should contain("Minecart locked crystal-mysql")
          problem.to_s.should contain(AmberCLI::CrystalMysqlRelease::CHECKSUM)
        end
      {% end %}

      it "holds a SQLite or pg lock to the shared releases only" do
        lock = "version: 2.0\nshards:\n#{pinned_entries}\n"
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "sqlite").should be_nil
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "pg").should be_nil
        AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "mysql").should eq("Minecart did not lock crystal-mysql")
      end
    end
  end

  describe ".route_table_spec_content" do
    it "runs the route audit in the new app's own spec suite" do
      content = AmberCLI::Commands::NewCommand.route_table_spec_content

      content.should start_with %(require "./spec_helper")
      content.should contain "Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform"
      content.should contain ".select(&.error?)"
    end

    it "is pending, not failing, on an Amber without the audit" do
      content = AmberCLI::Commands::NewCommand.route_table_spec_content

      content.should contain %({% if Amber::Router.has_constant?("RouteAudit") %})
      content.should contain %(pending "has no duplicate, shadowed or dropped routes (needs Amber 2.0.0-beta.18 or later)")
    end
  end

  describe "#setup_command_options" do
    it "accepts --type web (default)" do
      command = AmberCLI::Commands::NewCommand.new("new")
      command.app_type.should eq("web")
    end

    it "accepts --type native flag" do
      command = AmberCLI::Commands::NewCommand.new("new")
      args = ["my_app", "--type", "native"]

      command.option_parser.unknown_args do |unknown_args, _|
        command.remaining_arguments.concat(unknown_args)
      end
      command.option_parser.parse(args)

      command.app_type.should eq("native")
      command.remaining_arguments.should eq(["my_app"])
    end

    it "accepts --type game" do
      command = AmberCLI::Commands::NewCommand.new("new")
      args = ["my_game", "--type", "game"]

      command.option_parser.unknown_args do |unknown_args, _|
        command.remaining_arguments.concat(unknown_args)
      end
      command.option_parser.parse(args)

      command.app_type.should eq("game")
      command.remaining_arguments.should eq(["my_game"])
    end

    it "accepts --type=game with equals syntax" do
      command = AmberCLI::Commands::NewCommand.new("new")
      command.option_parser.parse(["my_game", "--type=game"])

      command.app_type.should eq("game")
    end

    it "accepts --type=native with equals syntax" do
      command = AmberCLI::Commands::NewCommand.new("new")
      args = ["my_app", "--type=native"]

      command.option_parser.unknown_args do |unknown_args, _|
        command.remaining_arguments.concat(unknown_args)
      end
      command.option_parser.parse(args)

      command.app_type.should eq("native")
    end

    it "accepts --type web explicitly" do
      command = AmberCLI::Commands::NewCommand.new("new")
      args = ["my_app", "--type=web"]

      command.option_parser.unknown_args do |unknown_args, _|
        command.remaining_arguments.concat(unknown_args)
      end
      command.option_parser.parse(args)

      command.app_type.should eq("web")
    end

    it "preserves database and ECR flags alongside --type" do
      command = AmberCLI::Commands::NewCommand.new("new")
      args = ["my_app", "-d", "sqlite", "-t", "ecr", "--type=web"]

      command.option_parser.unknown_args do |unknown_args, _|
        command.remaining_arguments.concat(unknown_args)
      end
      command.option_parser.parse(args)

      command.database.should eq("sqlite")
      command.template.should eq("ecr")
      command.app_type.should eq("web")
    end

    it "combines --type native with --no-deps" do
      command = AmberCLI::Commands::NewCommand.new("new")
      args = ["my_app", "--type=native", "--no-deps"]

      command.option_parser.unknown_args do |unknown_args, _|
        command.remaining_arguments.concat(unknown_args)
      end
      command.option_parser.parse(args)

      command.app_type.should eq("native")
      command.should_skip_dependency_installation.should be_true
    end

    it "accepts --skip-agent-setup" do
      command = AmberCLI::Commands::NewCommand.new("new")
      args = ["my_app", "--skip-agent-setup"]

      command.option_parser.unknown_args do |unknown_args, _|
        command.remaining_arguments.concat(unknown_args)
      end
      command.option_parser.parse(args)

      command.should_skip_agent_setup.should be_true
    end
  end

  # collar: none, it lists fixed commands and refuses nothing
  describe ".list_of_getting_started_lines" do
    it "ends its getting-started lines with how to make the production secret" do
      plan = AmberCLI::Generators::WebAppDependencyPlan.decide("sqlite", is_windows: false, should_skip_installation: false)
      list_of_lines = AmberCLI::Commands::NewCommand.list_of_getting_started_lines("my_app", plan)
      list_of_lines.first.should eq("  cd my_app")
      list_of_lines.should contain("  crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later")
      list_of_lines.last.should contain("AMBER_SERVER_SECRET_KEY_BASE")
      list_of_lines.last.should contain("openssl rand -hex 32")
    end
  end

  describe "#execute" do
    it "creates the supported web template at an absolute path" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "outside", "beta_smoke")
        command = AmberCLI::Commands::NewCommand.new("new")

        command.parse_and_execute([destination, "--type=web", "--no-deps", "-d", "sqlite"])

        File.exists?(File.join(destination, "src/beta_smoke.cr")).should be_true
        Dir.exists?(File.join(destination, "bin")).should be_true
        File.file?(File.join(destination, ".amber/agent_setup.json")).should be_true
        File.file?(File.join(destination, ".amber/amber-agent-hook")).should be_true
        File.file?(File.join(destination, ".claude/settings.json")).should be_true
        File.file?(File.join(destination, ".codex/hooks.json")).should be_true

        shard = File.read(File.join(destination, "shard.yml"))
        shard.should contain("github: amberframework/amber")
        YAML.parse(shard)["crystal"].as_s.should eq(">= 1.22.0, < 2.0")
        shard.should contain("commit: #{AmberCLI::AmberRelease::COMMIT} # v#{AmberCLI::AmberRelease::VERSION}")
        shard.should contain("grant:")
        shard.should contain("github: crimson-knight/grant")
        shard.should contain("commit: #{AmberCLI::GrantRelease::COMMIT} # v#{AmberCLI::GrantRelease::VERSION}")
        shard.should contain("asset_pipeline:")
        shard.should contain("github: amberframework/asset_pipeline")
        shard.should contain("commit: #{AmberCLI::AssetPipelineRelease::COMMIT} # v#{AmberCLI::AssetPipelineRelease::VERSION}")
        shard.should_not contain("version: ~> 0.37.1")
        shard.should_not contain("crystal-sqlite3")
        shard.should_not contain("crystal-pg")
        shard.should_not contain("slang")

        {% if flag?(:win32) %}
          File.exists?(File.join(destination, "shard.lock")).should be_false
        {% else %}
          File.read(File.join(destination, "shard.lock")).should eq(WebAppLocks::SHARED)
        {% end %}
        policy = File.read(File.join(destination, ".minecart-policy.yml"))
        policy.should contain("require_exact: true")
        readme = File.read(File.join(destination, "README.md"))
        readme.should contain("Grant `#{AmberCLI::GrantRelease::VERSION}`")
        readme.should contain("minecart install --frozen")
        readme.should_not contain("--skip-ai-docs")
        readme.should contain("crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later")
        readme.should contain("sha256-v2:")
        readme.should_not contain("shards install")

        amber_config_template = File.read(File.expand_path("../../src/amber_cli/templates/app/.amber.yml.ecr", __DIR__))
        amber_config_template.should contain("crystal-alpha build ./src/<%= @name %>.cr -o bin/<%= @name %>  # or crystal build with Crystal 1.22.3 or later")
        amber_config_template.should contain("AMBER_ENV=test crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later")

        amber_config = YAML.parse(File.read(File.join(destination, ".amber.yml")))
        amber_config["database"].as_s.should eq("sqlite")
        amber_config["model"].as_s.should eq("grant")

        database_config = File.read(File.join(destination, "config/database.cr"))
        database_config.should contain(%(require "grant/adapter/sqlite/grant_engine"))
        database_config.should contain(%(require "grant/adapter/sqlite" above))
        database_config.should contain(%(database: "primary"))
        database_config.should contain("Grant::ConnectionRegistry.establish_connection")
        database_config.should contain(%(ENV["DATABASE_URL"]? || Amber.settings.database_url))

        application_config = File.read(File.join(destination, "config/application.cr"))
        application_config.should contain(%(require "./assets"))
        assets_config = File.read(File.join(destination, "config/assets.cr"))
        assets_config.should eq(%(Amber::Assets.configure(manifest_path: "public/assets/manifest.json")\n))
        assets_config.should_not contain("AssetPipeline::StaticAssets::Compiler")

        config = YAML.parse(File.read(File.join(destination, "config/environments/development.yml")))
        config["server"]["port"].as_i.should eq(3000)
        config["database"]["url"].as_s.should contain("sqlite3:")
        %w[development test].each do |environment_name|
          session_config = YAML.parse(File.read(File.join(destination, "config/environments/#{environment_name}.yml")))["session"]
          session_config["store"].as_s.should eq("signed_cookie")
          session_config["expires"].as_i.should eq(1_209_600)
        end

        routes = File.read(File.join(destination, "config/routes.cr"))
        routes.should contain("pipeline :static")
        routes.should contain("Amber::Pipe::Static.new")
        routes.should contain(%(get "/*", Amber::Controller::Static, :index))
        (routes.index!("# routes :api do") < routes.index!("routes :static do")).should be_true

        index = File.read(File.join(destination, "src/views/home/index.ecr"))
        index.should contain("Your new idea")
        index.should contain("Amber V2 · Web application")
        index.should contain("Ready to customize")
        index.should contain("amber generate controller Posts")
        index.should_not contain("class=\"welcome\"")

        stylesheet = File.read(File.join(destination, "app/assets/stylesheets/app.css"))
        stylesheet.should contain("--amber-accent: #e96918")
        stylesheet.should contain(".starter-main")
        stylesheet.should contain(".starter-crystal")
        stylesheet.should contain(%(url("../images/amber-crystal.svg")))

        layout = File.read(File.join(destination, "src/views/layouts/application.ecr"))
        layout.should contain(%(favicon_tag("images/favicon.svg")))
        layout.should contain(%(stylesheet_link_tag("stylesheets/app.css")))
        layout.should contain("javascript_importmap_tag({\"app\" => \"javascript/app.js\"}")
        layout.should contain(%(type="module">import "app";))
        layout.should_not contain(%(<script src="/js/app.js">))

        javascript = File.read(File.join(destination, "app/assets/javascript/app.js"))
        javascript.should contain(%(document.documentElement.dataset.javascript = "ready"))

        File.exists?(File.join(destination, "app/assets/images/amber-crystal.svg")).should be_true
        File.exists?(File.join(destination, "app/assets/images/favicon.svg")).should be_true
        Dir.exists?(File.join(destination, "app/assets/fonts")).should be_true
        Dir.exists?(File.join(destination, "app/assets/files")).should be_true
        File.exists?(File.join(destination, "app/assets/fonts/.gitkeep")).should be_true
        File.exists?(File.join(destination, "app/assets/files/.gitkeep")).should be_true
        File.exists?(File.join(destination, "public/css/app.css")).should be_false
        File.exists?(File.join(destination, "public/js/app.js")).should be_false
        File.exists?(File.join(destination, "public/favicon.ico")).should be_false

        manifest_path = File.join(destination, "public/assets/manifest.json")
        File.exists?(manifest_path).should be_true
        manifest = JSON.parse(File.read(manifest_path))
        manifest["schema_version"].as_i.should eq(1)
        assets = manifest["assets"].as_h
        assets.keys.sort.should eq([
          "images/amber-crystal.svg",
          "images/favicon.svg",
          "javascript/app.js",
          "stylesheets/app.css",
        ])
        css_url = assets["stylesheets/app.css"]["path"].as_s
        logo_url = assets["images/amber-crystal.svg"]["path"].as_s
        assets["stylesheets/app.css"]["integrity"].as_s.should start_with("sha256-")
        compiled_stylesheet = File.read(File.join(destination, "public", css_url.lchop('/')))
        compiled_stylesheet.should contain(logo_url)

        spec_helper = File.read(File.join(destination, "spec/spec_helper.cr"))
        spec_helper.should start_with(%(# Specs use the test database.))
        (spec_helper.index!(%(ENV["AMBER_ENV"] ||= "test")) < spec_helper.index!(%(require "../config/*"))).should be_true

        gitignore = File.read(File.join(destination, ".gitignore"))
        gitignore.should contain("/public/assets/")
        gitignore.should contain("*.db\n")
        gitignore.should contain("*.db-wal")
        gitignore.should contain("*.db-shm")

        File.exists?(File.join(destination, "src/views/home/index.ecr")).should be_true
        File.exists?(File.join(destination, "src/views/home/index.slang")).should be_false

        readme = File.read(File.join(destination, "README.md"))
        readme.should contain("amber generate scaffold Pet")
        readme.should contain("amber database migrate")
        readme.should contain("amber assets build")
        readme.should contain("app/assets/stylesheets/")
        readme.should contain("public/assets/manifest.json")
      end
    end

    it "says where the production secret comes from, under the name Amber reads" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "secret_app")
        AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

        production_text = File.read(File.join(destination, "config/environments/production.yml"))
        YAML.parse(production_text)["server"]["secret_key_base"].as_s.should eq("")
        development = YAML.parse(File.read(File.join(destination, "config/environments/development.yml")))
        development["server"]["secret_key_base"].as_s.size.should eq(64)

        [production_text, File.read(File.join(destination, "README.md"))].each do |text|
          text.should contain("openssl rand -hex 32")
          text.should contain("AMBER_SERVER_SECRET_KEY_BASE")
          text.gsub("AMBER_SERVER_SECRET_KEY_BASE", "").should_not contain("SECRET_KEY_BASE")
        end
      end
    end

    it "names crystal-alpha in the generated README, README template, and .amber.yml template" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "homebrew_readme_app")
        AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

        expected_spec_line = "crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later"
        expected_build_line = "crystal-alpha build ./src/<%= @name %>.cr -o bin/<%= @name %>  # or crystal build with Crystal 1.22.3 or later"

        readme = File.read(File.join(destination, "README.md"))
        readme.should contain(expected_spec_line)
        readme.lines.none? { |line| line.strip == "crystal spec" }.should be_true

        list_of_bash_commands = [] of String
        inside_bash_fence = false
        readme.each_line do |line|
          stripped = line.strip
          if stripped == "```bash"
            inside_bash_fence = true
            next
          elsif inside_bash_fence && stripped == "```"
            inside_bash_fence = false
            next
          end
          list_of_bash_commands << stripped if inside_bash_fence && !stripped.empty?
        end
        list_of_bash_commands.should_not be_empty
        list_of_bash_commands.none? { |command| command.starts_with?("crystal ") || command.starts_with?("shards ") }.should be_true

        readme_template = File.read(File.expand_path("../../src/amber_cli/templates/app/README.md.ecr", __DIR__))
        readme_template.lines.count { |line| line.strip == expected_spec_line }.should eq(2)
        readme_template.lines.none? { |line| line.strip == "crystal spec" }.should be_true

        amber_config_template = File.read(File.expand_path("../../src/amber_cli/templates/app/.amber.yml.ecr", __DIR__))
        amber_config_template.should contain(expected_build_line)
        amber_config_template.should contain("AMBER_ENV=test #{expected_spec_line}")

        rendered_amber_yml = amber_config_template.gsub("<%= @name %>", "homebrew_readme_app").gsub("<%= @database %>", "sqlite")
        parsed_watch = YAML.parse(rendered_amber_yml)["watch"]
        parsed_watch["run"]["build_commands"].as_a.map(&.as_s).should contain("crystal-alpha build ./src/homebrew_readme_app.cr -o bin/homebrew_readme_app")
        parsed_watch["spec"]["run_commands"].as_a.map(&.as_s).should eq(["AMBER_ENV=test crystal-alpha spec"])

        documentation = File.read(File.expand_path("../../src/amber_cli/documentation.cr", __DIR__))
        documentation.should contain("# #{expected_spec_line}")
        documentation.lines.count("#   crystal-alpha docs  # or crystal docs with Crystal 1.22.3 or later").should eq(1)
        documentation.lines.none? { |line| line.strip == "#   crystal docs" }.should be_true
        documentation.should contain(%(#       - "crystal-alpha build ./src/app.cr -o bin/app"  # or crystal build with Crystal 1.22.3 or later))
        documentation.should_not contain(%(#       - "crystal build ./src/app.cr -o bin/app"))
      end
    end

    context "at the boundary: the shard.lock a web app ships with" do
      {% unless flag?(:win32) %}
        %w[sqlite pg mysql].each do |database|
          it "locks a #{database} app to the commits its shard.yml pins, ready for minecart install --frozen" do
            SpecHelper.within_temp_directory do |temp_dir|
              command = create_web_app(["--no-deps", "-d", database])
              app = File.join(temp_dir, "locked_app")

              lock = File.read(File.join(app, "shard.lock"))
              lock.should eq(WebAppLocks.for(database))
              locked_shards = YAML.parse(lock)["shards"].as_h
              pinned_shards = YAML.parse(File.read(File.join(app, "shard.yml")))["dependencies"].as_h
              locked_commits = {} of String => String
              locked_shards.each do |shard_name, entry|
                version = entry["version"].as_s
                locked_commits[shard_name.as_s] = version.split("+git.commit.").last if version.includes?("+git.commit.")
              end
              pinned_shards.map { |shard_name, pin| {shard_name.as_s, pin["commit"].as_s} }.to_h.should eq(locked_commits)
              pinned_shards.each do |shard_name, pin|
                locked_shards[shard_name]["git"].as_s.should eq("https://github.com/#{pin["github"].as_s}.git")
              end

              command.list_of_information.skip_while { |line| line != "To get started:" }[1, 4].should eq([
                "  cd locked_app",
                "  minecart install --frozen",
                "  minecart assistant init",
                "  crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later",
              ])
              readme = File.read(File.join(app, "README.md"))
              readme.should contain("```bash\nminecart install --frozen\nminecart assistant init\namber assets build\n")
              readme.should contain("`amber new` writes a `shard.lock` with `sha256-v2:` checksums. Minecart installs\n" \
                                    "exactly what it records and adds `.claude/` assistant files.\n")
              readme.should contain("with `--no-deps`, first run\n`minecart install --frozen` and `minecart assistant init`.\n")
              readme.should contain("After you change `shard.yml`, run `minecart install`")
            end
          end
        end

        it "installs with minecart install --frozen from that lock, then writes the assistant files" do
          SpecHelper.within_temp_directory do |temp_dir|
            with_stand_in_minecart(temp_dir, "") do |recorded_commands_path|
              command = create_web_app([] of String)

              File.read(recorded_commands_path).should eq("install --frozen\nassistant init\n")
              File.read(File.join(temp_dir, "lock_at_install")).should eq(WebAppLocks::SHARED)
              File.read(File.join(temp_dir, "locked_app", "README.md"))
                .should contain("```bash\nminecart install --frozen\namber assets build\n")
              command.list_of_errors.should be_empty
              command.list_of_information.skip_while { |line| line != "To get started:" }[1, 2].should eq([
                "  cd locked_app",
                "  minecart install --frozen  # For later installs",
              ])
            end
          end
        end

        it "writes the lock and leaves Minecart alone with --no-deps" do
          SpecHelper.within_temp_directory do |temp_dir|
            with_stand_in_minecart(temp_dir, "") do |recorded_commands_path|
              create_web_app(["--no-deps"])

              File.exists?(recorded_commands_path).should be_false
              File.read(File.join(temp_dir, "locked_app", "shard.lock")).should eq(WebAppLocks::SHARED)
            end
          end
        end

        it "replaces a shard.lock that amber new . finds, as it replaces shard.yml" do
          SpecHelper.within_temp_directory do |temp_dir|
            app = File.join(temp_dir, "existing_app")
            Dir.mkdir(app)
            File.write(File.join(app, "shard.yml"), "name: before\n")
            File.write(File.join(app, "shard.lock"), "version: 2.0\nshards: {}\n")
            Dir.cd(app) do
              StoppingNewCommand.new("new").parse_and_execute([".", "--type=web", "--no-deps", "--skip-agent-setup"])
            end

            YAML.parse(File.read(File.join(app, "shard.yml")))["name"].as_s.should eq("existing_app")
            File.read(File.join(app, "shard.lock")).should eq(WebAppLocks::SHARED)
          end
        end
      {% else %}
        [[] of String, ["shard.lock"]].each do |list_of_files_found|
          it "leaves a Windows app without a lock and names the install that writes it, in a folder that holds #{list_of_files_found}" do
            SpecHelper.within_temp_directory do |temp_dir|
              app = File.join(temp_dir, "existing_app")
              Dir.mkdir(app)
              list_of_files_found.each { |file_name| File.write(File.join(app, file_name), WebAppLocks::SHARED) }
              command = StoppingNewCommand.new("new")
              Dir.cd(app) do
                command.parse_and_execute([".", "--type=web", "--no-deps", "--skip-agent-setup", "-d", "mysql"])
              end

              YAML.parse(File.read(File.join(app, "shard.yml")))["dependencies"].as_h.has_key?("mysql").should be_true
              File.exists?(File.join(app, "shard.lock")).should be_false
              File.read(File.join(app, "README.md")).should contain(
                "```bash\nminecart install --strict-pinning\nminecart assistant init\nminecart install --frozen  # For later installs\n")
              command.list_of_information.skip_while { |line| line != "To get started:" }[1, 3].should eq([
                "  minecart install --strict-pinning",
                "  minecart assistant init",
                "  minecart install --frozen  # For later installs",
              ])
            end
          end
        end
      {% end %}
    end

    context "just past the boundary: an install that Minecart refuses, changes or cannot start" do
      it "names the first install when Minecart is not installed" do
        SpecHelper.within_temp_directory do |temp_dir|
          command = StoppingNewCommand.new("new")
          with_path(File.join(temp_dir, "no_tools")) do
            expect_raises(StoppingNewCommand::Stopped, "exit 1") do
              command.parse_and_execute(["locked_app", "--type=web", "--skip-agent-setup"])
            end
          end
          command.list_of_errors.should eq(["Minecart is required to create a checksum-verified Amber web app."])
          command.list_of_information.last.should eq(
            "Install Minecart with Amber, then run 'minecart install #{FIRST_INSTALL_OPTION}' in #{File.join(Dir.current, "locked_app")}.")
        end
      end

      {% unless flag?(:win32) %}
        it "keeps the project files and stops when Minecart refuses the lock" do
          SpecHelper.within_temp_directory do |temp_dir|
            with_stand_in_minecart(temp_dir, "exit 1") do
              command = StoppingNewCommand.new("new")

              expect_raises(StoppingNewCommand::Stopped, "exit 1") do
                command.parse_and_execute(["locked_app", "--type=web", "--skip-agent-setup"])
              end
              command.list_of_errors.should eq(["Minecart install --frozen failed; the project files were kept."])
              File.read(File.join(temp_dir, "locked_app", "shard.lock")).should eq(WebAppLocks::SHARED)
            end
          end
        end

        it "still checks the lock after the install" do
          SpecHelper.within_temp_directory do |temp_dir|
            with_stand_in_minecart(temp_dir, "sed 's/version: 0.15.0/version: 0.14.0/' shard.lock > changed && mv changed shard.lock") do
              command = StoppingNewCommand.new("new")

              expect_raises(StoppingNewCommand::Stopped, "exit 1") do
                command.parse_and_execute(["locked_app", "--type=web", "--skip-agent-setup"])
              end
              command.list_of_errors.should eq([
                "Minecart locked crystal-db at a revision other than v0.15.0 " \
                "(commit ec7b045b3e2cf5962c029bf676f238f812f40872, " \
                "checksum sha256-v2:e7bed32e11b4d05384a5f2795808ac86682594a390c3c7b5a12d7e961f7b07f8); " \
                "the project files were kept.",
              ])
            end
          end
        end
      {% end %}
    end

    it "keeps the encryption key out of version control" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "ignored_key_app")
        command = AmberCLI::Commands::NewCommand.new("new")

        command.parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

        list_of_ignored_entries = File.read(File.join(destination, ".gitignore")).lines
        list_of_ignored_entries.should contain(".encryption_key")
        list_of_ignored_entries.should contain(".env")
      end
    end

    describe "tuned defaults" do
      it "pins Grant's own drivers and lists no database driver shard for Postgres" do
        SpecHelper.within_temp_directory do |temp_dir|
          destination = File.join(temp_dir, "tuned_pg")
          AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup", "-d", "pg"])

          shard = File.read(File.join(destination, "shard.yml"))
          shard.should_not contain("crystal-pg")

          database_config = File.read(File.join(destination, "config/database.cr"))
          database_config.should contain(%(require "grant/adapter/pg"))
          database_config.should_not contain("grant_engine")
          database_config.should_not contain("SQLite")

          production = YAML.parse(File.read(File.join(destination, "config/environments/production.yml")))
          production["database"]["url"].as_s.should eq("postgres:///tuned_pg_production?host=/var/run/postgresql")
          File.read(File.join(destination, "README.md")).should contain("DATABASE_URL")
        end
      end

      it "keeps the mysql shard pinned to the version Grant locks" do
        SpecHelper.within_temp_directory do |temp_dir|
          destination = File.join(temp_dir, "tuned_mysql")
          AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup", "-d", "mysql"])

          shard = File.read(File.join(destination, "shard.yml"))
          shard.should contain("github: crimson-knight/crystal-mysql")
          shard.should contain("commit: #{AmberCLI::CrystalMysqlRelease::COMMIT}")

          database_config = File.read(File.join(destination, "config/database.cr"))
          database_config.should contain(%(require "grant/adapter/mysql"))
          database_config.should_not contain("grant_engine")
          database_config.should_not contain("SQLite")
        end
      end

      it "generates a sized pool, the SQLite page cache and production defaults" do
        SpecHelper.within_temp_directory do |temp_dir|
          destination = File.join(temp_dir, "tuned_sqlite")
          AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

          database_config = File.read(File.join(destination, "config/database.cr"))
          database_config.should contain(%(ENV["DB_POOL_SIZE"]? || "4"))
          database_config.should contain("pool_size: connections_in_pool")
          database_config.should contain(%({"cache_size" => "-8000"}))

          production = YAML.parse(File.read(File.join(destination, "config/environments/production.yml")))
          production["database"]["url"].as_s.should eq("sqlite3:./db/tuned_sqlite_production.db")
          production["session"]["expires"].as_i.should eq(1_209_600)
          production["static"]["headers"]["Cache-Control"].as_s.should eq("no-cache")

          # 8 MiB keeps the generated app under 20 MiB peak memory; see the constant.
          AmberCLI::Commands::NewCommand::GC_INITIAL_HEAP_MIB.should eq 8
          %w[development test production].each do |environment_name|
            environment = YAML.parse(File.read(File.join(destination, "config/environments/#{environment_name}.yml")))
            environment["server"]["gc_initial_heap_mib"].as_i.should eq(AmberCLI::Commands::NewCommand::GC_INITIAL_HEAP_MIB)
          end
          File.read(File.join(destination, "README.md")).should contain("server.gc_initial_heap_mib")
          File.read(File.join(destination, "README.md")).should contain("trades memory for less collector work")

          routes = File.read(File.join(destination, "config/routes.cr"))
          lean_block = routes[routes.index!("pipeline :lean_read do")...routes.index!("pipeline :web do")]
          lean_block.should contain("Amber::Pipe::Error.new")
          lean_block.should contain("Amber::Pipe::SecurityHeaders.new")
          lean_block.should_not contain("Session")
          # The api and static pipelines carry the security headers too, so their
          # responses, 404s and error pages included, are covered like web pages.
          {"api", "static"}.each do |pipeline_name|
            block_start = routes.index!("pipeline :#{pipeline_name} do")
            pipeline_block = routes[block_start...routes.index!("\n  end\n", block_start)]
            pipeline_block.should contain("plug Amber::Pipe::Error.new")
            pipeline_block.should contain("plug Amber::Pipe::SecurityHeaders.new")
          end
          routes.should contain("plug Amber::Pipe::Logger.new unless Amber.env.production?")
          routes.should_not contain("plug Amber::Pipe::Logger.new\n")
          routes.should contain("plug CompressedResponsePipe.new")
          routes.should contain(%(get "/", HomeController, :index))
          routes.index!("routes :lean_read do").should be < routes.index!(%(get "/", HomeController))

          pipe = File.read(File.join(destination, "src/pipes/compressed_response_pipe.cr"))
          pipe.should contain("class CompressedResponsePipe < Amber::Pipe::Compression")
          pipe.should_not contain("HTTP::CompressHandler")

          page_cache_config = File.read(File.join(destination, "config/initializers/page_cache.cr"))
          page_cache_config.should contain("config.use_memory_cache")
          page_cache_config.should contain(%(ENV["PAGE_CACHE_MB"]? || "32"))

          main = File.read(File.join(destination, "src/tuned_sqlite.cr"))
          main.index!("require \"./channels/**\"").should be < main.index!("Amber.settings.logging.apply_severity_to_log")
          main.index!("Amber.settings.logging.apply_severity_to_log").should be < main.index!("Components::StatelessView.warm_all")
          main.index!("Components::StatelessView.warm_all").should be < main.index!("Amber::Server.start")

          File.read(File.join(destination, "src/components/site_header.cr")).should contain("struct SiteHeader < Components::StatelessView")
          File.read(File.join(destination, "src/components/site_footer.cr")).should contain("struct SiteFooter < Components::StatelessView")
          layout = File.read(File.join(destination, "src/views/layouts/application.ecr"))
          layout.should contain("SiteHeader.new.cached_html")
          layout.should contain("SiteFooter.new.cached_html")

          home = File.read(File.join(destination, "src/controllers/home_controller.cr"))
          home.should contain("Components::Cache.page_cache.answer")

          File.read(File.join(destination, "db/seeds.cr")).should contain(%(require "../src/pipes/**"))

          readme = File.read(File.join(destination, "README.md"))
          %w[DB_POOL_SIZE PAGE_CACHE_MB lean_read CompressedResponsePipe per-visitor process_count].each do |phrase|
            readme.should contain(phrase)
          end
        end
      end
    end

    describe "defaults for the smallest droplet" do
      it "writes the connection limit, listen backlog and collector pace into every environment" do
        SpecHelper.within_temp_directory do |temp_dir|
          destination = File.join(temp_dir, "droplet_app")
          AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

          %w[development test production].each do |environment_name|
            server = YAML.parse(File.read(File.join(destination, "config/environments/#{environment_name}.yml")))["server"]
            # Round 28 AC1: about 61 KiB per idle TLS connection; a 512 MB droplet ran out of memory past about 4,000.
            server["max_connections"].as_i.should eq 3_000
            server["listen_backlog"].as_i.should eq 4_096
            server["keep_alive_timeout_seconds"].as_i.should eq 150
            server["request_head_timeout_seconds"].as_i.should eq 10
            server["request_body_timeout_seconds"].as_i.should eq 30
            server["write_timeout_seconds"].as_i.should eq 30
            # Round 28 AC5: divisor 1 costs 12 to 25 MiB, which a web app keeps for connections.
            server["gc_free_space_divisor"].as_i.should eq 0
            server["ssl"]?.should be_nil
          end

          readme = File.read(File.join(destination, "README.md"))
          %w[server.max_connections server.listen_backlog server.gc_free_space_divisor server.keep_alive_timeout_seconds server.request_head_timeout_seconds server.request_body_timeout_seconds server.write_timeout_seconds].each do |setting_name|
            readme.should contain(setting_name)
          end
        end
      end

      it "writes TLS 1.3 preferences into an app made with --tls" do
        SpecHelper.within_temp_directory do |temp_dir|
          destination = File.join(temp_dir, "droplet_tls_app")
          AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--tls", "--no-deps", "--skip-agent-setup"])

          %w[development test production].each do |environment_name|
            server = YAML.parse(File.read(File.join(destination, "config/environments/#{environment_name}.yml")))["server"]
            server["max_connections"].as_i.should eq 3_000
            server["listen_backlog"].as_i.should eq 4_096
            ssl = server["ssl"]
            ssl["cipher_suites"].as_a.map(&.as_s).should eq ["TLS_AES_128_GCM_SHA256", "TLS_CHACHA20_POLY1305_SHA256", "TLS_AES_256_GCM_SHA384"]
            ssl["key_exchange_groups"].as_a.map(&.as_s).should eq ["x25519", "secp256r1"]
            ssl["session_ticket_count"].as_i.should eq 1
          end
          File.read(File.join(destination, "README.md")).should contain("AMBER_SERVER_SSL_KEY_FILE")
        end
      end
    end

    it "loads ApplicationController before the controllers that sort ahead of it, and sockets after channels" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "load_order")
        AmberCLI::Commands::NewCommand.new("new").parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

        {
          "src/load_order.cr"   => "./",
          "spec/spec_helper.cr" => "../src/",
          "db/seeds.cr"         => "../src/",
        }.each do |entry_file, path_prefix|
          source = File.read(File.join(destination, entry_file))
          base_require = source.index!(%(require "#{path_prefix}controllers/application_controller"))
          base_require.should be < source.index!(%(require "#{path_prefix}controllers/**"))
          source.index!(%(require "#{path_prefix}channels/**")).should be < source.index!(%(require "#{path_prefix}sockets/**"))
        end
      end
    end

    it "leaves amber/tls out of a default web app, so it links no OpenSSL" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "plain_app")
        command = AmberCLI::Commands::NewCommand.new("new")

        command.parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

        command.should_serve_tls.should be_false
        application_config = File.read(File.join(destination, "config/application.cr"))
        list_of_code_lines = application_config.lines.reject(&.lstrip.starts_with?("#"))
        list_of_code_lines.any?(&.includes?("amber/tls")).should be_false
        # The comment tells the developer how to opt in.
        application_config.should contain(%(`require "amber/tls"`))
      end
    end

    it "requires amber/tls right after amber in an app made with --tls" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "tls_app")
        command = AmberCLI::Commands::NewCommand.new("new")

        command.parse_and_execute([destination, "--type=web", "--tls", "--no-deps", "--skip-agent-setup"])

        command.should_serve_tls.should be_true
        application_config = File.read(File.join(destination, "config/application.cr"))
        list_of_code_lines = application_config.lines.reject(&.lstrip.starts_with?("#")).map(&.strip).reject(&.empty?)
        list_of_code_lines.first(2).should eq([%(require "amber"), %(require "amber/tls")])
        application_config.should contain("TLS 1.3")
      end
    end

    it "requires config/initializers before the generated config files that read Amber.settings" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "initializer_app")
        command = AmberCLI::Commands::NewCommand.new("new")

        command.parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

        initializers_directory = File.join(destination, "config/initializers")
        Dir.exists?(initializers_directory).should be_true
        Dir.children(initializers_directory).sort.should eq([".keep", "page_cache.cr"])
        File.read(File.join(initializers_directory, ".keep")).should be_empty

        application_config = File.read(File.join(destination, "config/application.cr"))
        initializers_position = application_config.index!(%(require "./initializers/*"))
        (application_config.index!(%(require "amber")) < initializers_position).should be_true
        (initializers_position < application_config.index!(%(require "./assets"))).should be_true

        # The entry point and spec helper load config/ with a sorted glob, so
        # application.cr must sort ahead of every config file that reads
        # Amber.settings.
        list_of_config_files = Dir.children(File.join(destination, "config"))
          .select(&.ends_with?(".cr"))
          .sort!
        list_of_config_files.first.should eq("application.cr")
        list_of_settings_readers = list_of_config_files.select do |file_name|
          list_of_code_lines = File.read(File.join(destination, "config", file_name)).lines.reject(&.lstrip.starts_with?("#"))
          list_of_code_lines.any?(&.includes?("Amber.settings"))
        end
        list_of_settings_readers.should_not be_empty
        list_of_settings_readers.should_not contain("application.cr")

        File.read(File.join(destination, "src/initializer_app.cr")).should start_with(%(require "../config/*"))
        File.read(File.join(destination, "spec/spec_helper.cr")).should contain(%(require "../config/*"))
      end
    end

    it "leaves agent setup for a later command when --skip-agent-setup is passed" do
      SpecHelper.within_temp_directory do |temp_dir|
        destination = File.join(temp_dir, "skip_agent_app")
        command = AmberCLI::Commands::NewCommand.new("new")

        command.parse_and_execute([destination, "--type=web", "--no-deps", "--skip-agent-setup"])

        File.exists?(File.join(destination, "src/skip_agent_app.cr")).should be_true
        File.file?(File.join(destination, ".amber/agent_setup.json")).should be_false
        File.file?(File.join(destination, ".codex/hooks.json")).should be_false
      end
    end
  end
end

# Records a refusal instead of ending the spec process.
class RefusalRecordingNewCommand < AmberCLI::Commands::NewCommand
  class Refused < Exception
  end

  protected def refuse(message : String) : NoReturn
    raise Refused.new(message)
  end
end

private def run_new_game_command(list_of_arguments : Array(String)) : Nil
  command = RefusalRecordingNewCommand.new("new")
  command.option_parser.unknown_args do |unknown_args, _|
    command.remaining_arguments.concat(unknown_args)
  end
  command.option_parser.parse(list_of_arguments)
  command.validate_arguments
  command.execute
end

describe "amber new --type game" do
  it "refuses a directory that already holds files and writes nothing into it" do
    SpecHelper.within_temp_directory do |temp_dir|
      target = File.join(temp_dir, "space_race")
      Dir.mkdir_p(target)
      File.write(File.join(target, "notes.txt"), "mine")

      expect_raises(RefusalRecordingNewCommand::Refused, /already exists and is not empty/) do
        run_new_game_command([target, "--type", "game", "--skip-agent-setup"])
      end
      Dir.children(target).should eq(["notes.txt"])
    end
  end

  it "refuses a name the game cannot carry and writes nothing" do
    SpecHelper.within_temp_directory do |temp_dir|
      {"2fast" => /cannot name a game/, "time" => /Time is already a top-level Crystal type/}.each do |project_name, message|
        target = File.join(temp_dir, project_name)

        expect_raises(RefusalRecordingNewCommand::Refused, message) do
          run_new_game_command([target, "--type", "game", "--skip-agent-setup"])
        end
        File.exists?(target).should be_false
      end
    end
  end

  it "accepts sentry and components, which name amber_cli's own shards, and writes the game" do
    SpecHelper.within_temp_directory do |temp_dir|
      {"sentry" => "Sentry", "components" => "Components"}.each do |project_name, pascal_name|
        target = File.join(temp_dir, project_name)

        run_new_game_command([target, "--type", "game", "--skip-agent-setup"])

        File.read(File.join(target, "src", project_name, "world.cr")).should contain("module #{pascal_name}")
      end
    end
  end
end

describe "AmberCLI::Commands::NewCommand#list_of_options_the_game_ignores" do
  it "names the web-only options given with --type game" do
    command = AmberCLI::Commands::NewCommand.new("new")
    command.option_parser.parse(["my_game", "--type", "game", "-d", "pg", "--tls", "--no-deps"])

    command.list_of_options_the_game_ignores.should eq(["-d pg", "--tls", "--no-deps"])
  end

  it "names nothing when only game options are given" do
    command = AmberCLI::Commands::NewCommand.new("new")
    command.option_parser.parse(["my_game", "--type", "game"])

    command.list_of_options_the_game_ignores.should be_empty
  end
end

# Generates for any name, so a spec can read what the generator writes for a
# name the name rule would refuse.
class NameRuleSkippingNewCommand < AmberCLI::Commands::NewCommand
  protected def refuse_an_unusable_name(full_path_name : String, project_name : String) : Nil
  end
end

LIST_OF_NAMES_WITH_YAML_PUNCTUATION = ["My App: Staging", "Shop #1", %(a'b"c), "two\nlines"]

describe "amber new application names" do
  it "refuses a name with YAML punctuation, a space or a line break, and writes nothing" do
    SpecHelper.within_temp_directory do |temp_dir|
      LIST_OF_NAMES_WITH_YAML_PUNCTUATION.each_with_index do |project_name, index|
        target = File.join(temp_dir, "case_#{index}", project_name)
        command = RefusalRecordingNewCommand.new("new")

        expect_raises(RefusalRecordingNewCommand::Refused, /use letters, digits, underscores \(_\) and dashes \(-\), starting with a letter/) do
          command.parse_and_execute([target, "--type=web", "--no-deps", "--skip-agent-setup"])
        end
        File.exists?(target).should be_false
      end
    end
  end

  it "says how to choose a name when the folder's name refuses `amber new .`" do
    SpecHelper.within_temp_directory do |temp_dir|
      {"web" => "example.com", "native" => "_blog", "game" => "2048"}.each do |app_type, folder_name|
        folder = File.join(temp_dir, folder_name)
        Dir.mkdir_p(folder)

        Dir.cd(folder) do
          expect_raises(RefusalRecordingNewCommand::Refused, /run `amber new <name>` from the parent folder/) do
            RefusalRecordingNewCommand.new("new").parse_and_execute([".", "--type=#{app_type}", "--skip-agent-setup"])
          end
        end
        Dir.children(folder).should be_empty
      end
    end
  end

  it "refuses such a name for a native app too" do
    SpecHelper.within_temp_directory do |temp_dir|
      target = File.join(temp_dir, "Shop #1")

      expect_raises(RefusalRecordingNewCommand::Refused, /cannot name an application/) do
        RefusalRecordingNewCommand.new("new").parse_and_execute([target, "--type=native", "--skip-agent-setup"])
      end
      File.exists?(target).should be_false
    end
  end

  it "accepts letters, digits, underscores and dashes" do
    SpecHelper.within_temp_directory do |temp_dir|
      target = File.join(temp_dir, "My-blog_2")

      RefusalRecordingNewCommand.new("new").parse_and_execute([target, "--type=web", "--no-deps", "--skip-agent-setup"])

      File.exists?(File.join(target, "src/My-blog_2.cr")).should be_true
    end
  end

  it "writes each value into YAML as one value, whatever the name holds" do
    SpecHelper.within_temp_directory do |temp_dir|
      LIST_OF_NAMES_WITH_YAML_PUNCTUATION.each_with_index do |project_name, index|
        target = File.join(temp_dir, "case_#{index}", project_name)

        NameRuleSkippingNewCommand.new("new").parse_and_execute([target, "--type=web", "--no-deps", "--skip-agent-setup"])

        {"development", "test", "production"}.each do |environment|
          settings = YAML.parse(File.read(File.join(target, "config/environments/#{environment}.yml")))
          settings["name"].as_s.should eq(project_name)
          settings["session"]["key"].as_s.should eq("#{project_name}.session")
          settings["database"]["url"].as_s.should eq("sqlite3:./db/#{project_name}_#{environment}.db")
          settings["server"]["port"].as_i.should eq(3000)
        end

        shard = YAML.parse(File.read(File.join(target, "shard.yml")))
        shard["name"].as_s.should eq(project_name)
        shard["targets"][project_name]["main"].as_s.should eq("src/#{project_name}.cr")
        YAML.parse(File.read(File.join(target, ".amber.yml")))["app"].as_s.should eq(project_name)
      end
    end
  end
end
