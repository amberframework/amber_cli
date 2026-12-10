require "../amber_cli_spec"
require "../../src/amber_cli/generators/game_app"

private def generate_game(temp_dir : String, project_name : String = "space_race") : String
  project_path = File.join(temp_dir, project_name)
  AmberCLI::Generators::GameApp.new(project_path, project_name).generate
  project_path
end

private def list_of_files_outside_lib(project_path : String) : Array(String)
  Dir.glob(File.join(project_path, "**", "*"), match: File::MatchOptions::DotFiles)
    .reject { |file_path| file_path.includes?("/lib/") || File.directory?(file_path) }
end

private def locked_kit_commit(lock_path : String) : String?
  lock = YAML.parse(File.read(lock_path))
  lock["shards"]["amber_game_kit"]["version"].as_s.split("+git.commit.").last?
end

describe AmberCLI::Generators::GameApp do
  describe "#generate" do
    it "writes every file of the kit's sample game under the new name" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)

        %w[
          shard.yml shard.lock README.md .gitignore
          src/space_race.cr src/space_race_wasm.cr src/space_race/world.cr src/space_race/player_action.cr
          src/space_race/room.cr src/space_race/walker.cr spec/world_spec.cr
          web/index.html web/game_config.js web/js/space_race.js web/css/space_race.css
          config/performance_budget.json config/tooling.json config/deploy.json
          relay/shard.yml relay/shard.lock relay/src/relay.cr relay/config/routes.cr
          relay/config/initializers/game_kit.cr relay/spec/relay_spec.cr
          tooling/first_run.rb tooling/playtest_steps.rb tooling/soak_bot.rb
          config/mac_app.json src/space_race_mac.cr mac/space_race/play_space_race_on_mac.cr spec/mac/spec_helper.cr
        ].each do |relative_path|
          File.exists?(File.join(project_path, relative_path)).should be_true, "missing #{relative_path}"
        end
      end
    end

    it "leaves no sample game identity in any file outside lib/" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)

        list_of_files_outside_lib(project_path).each do |file_path|
          file_path.should_not contain("sample_game")
          content = File.read(file_path)
          %w[sample_game SampleGame sampleGame sample-game].each do |spelling|
            content.should_not contain(spelling), "#{file_path} still says #{spelling}"
          end
          content.should_not contain("\"sample\"")
        end
      end
    end

    it "renames each spelling the way each file uses it" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)

        File.read(File.join(project_path, "src/space_race_wasm.cr")).should contain(
          %q{AmberGameKit::Bridge.export_rules(prefix: "space_race", world: SpaceRace::World})
        game_config = File.read(File.join(project_path, "web/game_config.js"))
        game_config.should contain(%q{game: "space_race"})
        game_config.should contain(%q{rulesPrefix: "space_race"})
        game_config.should contain(%q{playerId: "space_race.player_id", saveId: "space_race.save_id"})
        game_config.should contain("Join my Space Race room")
        File.read(File.join(project_path, "web/js/space_race.js")).should contain("window.spaceRace = {")
        File.read(File.join(project_path, "tooling/soak_bot.rb")).should contain("class SpaceRaceSoakBot")
        File.read(File.join(project_path, "config/deploy.json")).should contain(%q{"unit": "space-race-relay.service"})
        File.read(File.join(project_path, "relay/config/routes.cr")).should contain(
          %q{websocket "/space_race/ws", AmberGameKit::Relay::GameSocket})
        File.read(File.join(project_path, "relay/src/relay.cr")).should contain("SpaceRaceRelay::LIST_OF_GAME_KINDS")
      end
    end

    it "links relay/public/<name> to web/ so the relay serves the page" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)
        link = File.join(project_path, "relay/public/space_race")

        File.symlink?(link).should be_true
        File.readlink(link).should eq("../../web")
        File.exists?(File.join(link, "index.html")).should be_true
      end
    end

    it "depends on the kit by commit in both manifests, which stay package manifests" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)
        list_of_official_keys = %w[name version authors description crystal license repository homepage
          documentation dependencies development_dependencies targets executables libraries scripts]

        {"shard.yml", "relay/shard.yml"}.each do |manifest_path|
          manifest = YAML.parse(File.read(File.join(project_path, manifest_path)))
          kit = manifest["dependencies"]["amber_game_kit"]
          kit["github"].as_s.should eq("amberframework/amber_game_kit")
          kit["commit"].as_s.should eq(AmberCLI::Generators::GameApp::KIT_COMMIT)
          manifest.as_h.keys.map(&.as_s).each { |key| list_of_official_keys.should contain(key) }
        end
        relay_manifest = YAML.parse(File.read(File.join(project_path, "relay/shard.yml")))
        relay_manifest["name"].as_s.should eq("space_race_relay")
        relay_manifest["dependencies"]["amber"]["commit"].as_s.should eq(AmberCLI::Generators::GameApp::RELAY_AMBER_COMMIT)
      end
    end

    it "writes both shard.lock files pinned to the same kit commit with Minecart's checksum" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)
        root_lock_path = File.join(project_path, "shard.lock")
        relay_lock_path = File.join(project_path, "relay/shard.lock")

        locked_kit_commit(root_lock_path).should eq(AmberCLI::Generators::GameApp::KIT_COMMIT)
        locked_kit_commit(relay_lock_path).should eq(AmberCLI::Generators::GameApp::KIT_COMMIT)
        {root_lock_path, relay_lock_path}.each do |lock_path|
          lock = YAML.parse(File.read(lock_path))
          lock["shards"]["amber_game_kit"]["checksum"].as_s.should eq(AmberCLI::Generators::GameApp::KIT_LOCKED_SHARD.checksum)
          lock["shards"].as_h.each_value { |shard| shard["checksum"].as_s.should start_with("sha256-v2:") }
        end
        relay_lock = YAML.parse(File.read(relay_lock_path))
        relay_lock["shards"]["amber"]["version"].as_s.should end_with(AmberCLI::Generators::GameApp::RELAY_AMBER_COMMIT)
        # Amber 2.0.0-beta.21 depends on Beryl and Mica, so --frozen needs both locked too.
        relay_lock["shards"].as_h.keys.map(&.as_s).should eq %w[amber amber_game_kit beryl mica]
        relay_lock["shards"]["beryl"]["checksum"].as_s.should eq(AmberCLI::Generators::GameApp::RELAY_BERYL_LOCKED_SHARD.checksum)
        relay_lock["shards"]["mica"]["checksum"].as_s.should eq(AmberCLI::Generators::GameApp::RELAY_MICA_LOCKED_SHARD.checksum)
        YAML.parse(File.read(root_lock_path))["shards"].as_h.keys.map(&.as_s).should eq %w[amber_game_kit]
      end
    end

    it "writes tooling/first_run.rb executable" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)
        first_run = File.join(project_path, "tooling/first_run.rb")

        File.info(first_run).permissions.owner_execute?.should be_true
        content = File.read(first_run)
        content.should start_with("#!/usr/bin/ruby\n")
        content.should contain("minecart install --frozen")
        content.should contain("dev_server.rb")
        content.should contain("amber_game_kit/issues/6")
      end
    end

    it "ships the relay's systemd unit tuned for a small droplet, and names it in deploy.json" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)

        deploy_config = JSON.parse(File.read(File.join(project_path, "config/deploy.json")))
        deploy_config["unit"].as_s.should eq "space-race-relay.service"
        unit = File.read(File.join(project_path, "deploy", deploy_config["unit"].as_s))
        list_of_unit_lines = unit.lines.map(&.strip)
        service_directory = deploy_config["srv_dir"].as_s

        # Round 28 AC5: divisor 1 cut the relay's collections by 60% and its p99 by 19 to 61%.
        list_of_unit_lines.should contain("Environment=GC_FREE_SPACE_DIVISOR=1")
        list_of_unit_lines.should contain("LimitNOFILE=65536")
        # Round 28 AC5: 600 players left 189 MiB available at about 183 KiB a player, so a
        # 512 MB droplet keeps its 32 MiB floor and the collector's 25 MiB up to about 1,338.
        open_file_limit = list_of_unit_lines.select(&.starts_with?("LimitNOFILE=")).last.split('=', 2).last.to_i
        relay_max_connections = list_of_unit_lines.compact_map { |line| line.match(/\AEnvironment=AMBER_SERVER_MAX_CONNECTIONS=(\d+)\z/).try(&.[1].to_i) }
        relay_max_connections.should eq [1_200]
        memory_ceiling = 600 + ((189 - 32 - 25) * 1024) // 183
        relay_max_connections.first.should be <= memory_ceiling
        # The open file budget stays above the limit, with 256 descriptors for everything else.
        (open_file_limit - 256).should be > relay_max_connections.first
        # A connection that never finishes its head or upgrade gives its slot back.
        list_of_unit_lines.should contain("Environment=AMBER_SERVER_REQUEST_HEAD_TIMEOUT_SECONDS=10")
        list_of_unit_lines.should contain("EnvironmentFile=#{service_directory}/app.env")
        list_of_unit_lines.should contain("ExecStart=#{service_directory}/current/relay")
        list_of_unit_lines.should contain("WorkingDirectory=#{service_directory}/current")
        list_of_unit_lines.should contain("User=#{deploy_config["service_user"].as_s}")
        File.read(File.join(project_path, "README.md")).should contain("GC_FREE_SPACE_DIVISOR=1")
        File.read(File.join(project_path, "README.md")).should contain("#{service_directory}/app.env` with a new `AMBER_SERVER_SECRET_KEY_BASE`")
      end
    end

    # Amber 2.0.0-beta.21 refuses to start in production without a secret_key_base, and
    # the relay's production.yml leaves it blank, so the relay's only source is the
    # app.env deploy.rb writes under srv_dir and the unit reads.
    it "supplies AMBER_SERVER_SECRET_KEY_BASE to the relay from the app.env deploy.rb writes, and the README's deploy steps name it" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)
        deploy_config = JSON.parse(File.read(File.join(project_path, "config/deploy.json")))
        environment_file = "#{deploy_config["srv_dir"].as_s}/app.env"
        unit = File.read(File.join(project_path, "deploy", deploy_config["unit"].as_s))
        list_of_unit_lines = unit.lines.map(&.strip)

        # One required file: systemd skips a missing file only when its path starts with "-".
        list_of_unit_lines.select(&.starts_with?("EnvironmentFile=")).should eq ["EnvironmentFile=#{environment_file}"]
        list_of_unit_lines.any?(&.starts_with?("Environment=AMBER_SERVER_SECRET_KEY_BASE")).should be_false
        unit.should contain("AMBER_SERVER_SECRET_KEY_BASE")
        production = YAML.parse(File.read(File.join(project_path, "relay/config/environments/production.yml")))
        production["server"]["secret_key_base"].as_s.should be_empty

        readme = File.read(File.join(project_path, "README.md"))
        deploy_steps = readme.split("\n## Deploy\n", 2).last.split("\n## ", 2).first
        readme.should contain("\n## Deploy\n")
        deploy_steps.should contain("`AMBER_SERVER_SECRET_KEY_BASE`")
        deploy_steps.should contain("`EnvironmentFile=#{environment_file}`")
        deploy_steps.should contain("openssl rand -hex 32")
      end
    end

    it "names the kit commit in the README" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)

        readme = File.read(File.join(project_path, "README.md"))
        readme.should start_with("# Space Race\n")
        readme.should contain(AmberCLI::Generators::GameApp::KIT_COMMIT)
        readme.should_not contain("@kit_commit@")
      end
    end
  end

  describe "LIST_OF_SAMPLE_GAME_PATHS" do
    it "names every file in templates/game/sample_game, and only those" do
      template_root = File.expand_path("../../src/amber_cli/templates/game/sample_game", __DIR__)
      list_of_template_files = Dir.glob(File.join(template_root, "**", "*"), match: File::MatchOptions::DotFiles)
        .reject { |file_path| File.directory?(file_path) }
        .map(&.lchop("#{template_root}/").rchop(".template"))

      list_of_template_files.sort.should eq(AmberCLI::Generators::GameApp::LIST_OF_SAMPLE_GAME_PATHS.sort)
    end
  end

  describe "GameIdentity.from_project_name" do
    it "answers every spelling for a dashed or Pascal-case name" do
      {"space-race", "SpaceRace", "space_race"}.each do |project_name|
        identity = AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name)
        identity.snake_name.should eq("space_race")
        identity.pascal_name.should eq("SpaceRace")
        identity.camel_name.should eq("spaceRace")
        identity.kebab_name.should eq("space-race")
        identity.title.should eq("Space Race")
      end
    end

    it "renames a name that contains sample only once" do
      identity = AmberCLI::Generators::GameApp::GameIdentity.from_project_name("sample")

      identity.rename(%q{sample_game "sample" SampleGame}).should eq(%q{sample "sample" Sample})
    end

    it "refuses a name a Crystal module, shard and URL path cannot all carry" do
      {"2fast", "my game", "my__game", "amber_game_kit", "spec", "émile"}.each do |project_name|
        expect_raises(AmberCLI::Generators::GameApp::InvalidGameName) do
          AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name)
        end
      end
    end

    it "describes the accepted name forms in the refusal" do
      expect_raises(AmberCLI::Generators::GameApp::InvalidGameName, /MyGame becomes my_game/) do
        AmberCLI::Generators::GameApp::GameIdentity.from_project_name("2fast")
      end
    end

    it "refuses a name whose module is a standard library type, naming the clash" do
      {"time" => "Time", "process" => "Process", "random" => "Random"}.each do |project_name, constant_name|
        error = expect_raises(AmberCLI::Generators::GameApp::InvalidGameName) do
          AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name)
        end
        message = error.message.to_s
        message.should contain("#{constant_name} is already a top-level Crystal type")
        message.should contain("such as #{project_name}_game")
      end
    end

    it "refuses a name whose relay module is already a top-level type" do
      expect_raises(AmberCLI::Generators::GameApp::InvalidGameName, /AmberGameKitRelay|AmberGameKit/) do
        AmberCLI::Generators::GameApp::GameIdentity.from_project_name("amber_game_kit")
      end
    end

    it "refuses a name whose page global the browser already defines, naming the clash" do
      {"window", "performance"}.each do |project_name|
        expect_raises(AmberCLI::Generators::GameApp::InvalidGameName, /window\.#{project_name} is a browser page global/) do
          AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name)
        end
      end
    end

    it "accepts json, whose module Json clashes with nothing" do
      AmberCLI::Generators::GameApp::GameIdentity.from_project_name("json").pascal_name.should eq("Json")
    end

    it "accepts a name that clashes with nothing" do
      AmberCLI::Generators::GameApp::GameIdentity.from_project_name("time_trial").pascal_name.should eq("TimeTrial")
    end

    it "renames the kit's lowercase prose to plain game" do
      identity = AmberCLI::Generators::GameApp::GameIdentity.from_project_name("space_race")

      identity.rename("# The sample game's relay").should eq("# The game's relay")
      identity.rename("<title>Sample Game</title>").should eq("<title>Space Race</title>")
    end

    it "builds its replacement table and pattern once" do
      identity = AmberCLI::Generators::GameApp::GameIdentity.from_project_name("space_race")

      identity.replacements.should be(identity.replacements)
    end
  end
end
