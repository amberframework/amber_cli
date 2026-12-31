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
  it "refuses a folder that holds a file, and keeps the file" do
    SpecHelper.within_temp_directory do |temp_dir|
      File.write("notes", "mine")

      expect_raises(AmberCLI::Generators::GameApp::GenerationRefused, %(it holds "notes". Nothing was changed.)) do
        AmberCLI::Generators::GameApp.new(temp_dir, "space_race").generate
      end
      Dir.children(temp_dir).should eq(["notes"])
      File.read("notes").should eq("mine")
    end
  end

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
          tooling/first_run.rb tooling/playtest_steps.rb tooling/room_floor.rb tooling/soak_bot.rb
          web/js/party_copy_sending.js web/js/save_notes.js
          config/mac_app.json src/space_race_mac.cr mac/space_race/play_space_race_on_mac.cr spec/mac/spec_helper.cr
        ].each do |relative_path|
          File.exists?(File.join(project_path, relative_path)).should be_true, "missing #{relative_path}"
        end
      end
    end

    it "writes the kit's files, the added files, the manifests and the locks, and no other file" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)
        list_of_expected_paths = (AmberCLI::Generators::GameApp::LIST_OF_SAMPLE_GAME_PATHS +
                                  AmberCLI::Generators::GameApp::LIST_OF_ADDED_PATHS +
                                  %w[shard.yml shard.lock relay/shard.yml relay/shard.lock])
          .map(&.gsub("sample_game", "space_race").gsub("sample-game", "space-race"))
        list_of_written_paths = list_of_files_outside_lib(project_path).map(&.lchop("#{project_path}/"))

        list_of_written_paths.sort.should eq(list_of_expected_paths.sort)
        list_of_written_paths.size.should eq(49)
        list_of_written_paths.should contain("relay/public/robots.txt")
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

    it "ships the relay's systemd unit at deploy.json's paths, leaving the relay's limits to production.yml" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)

        deploy_config = JSON.parse(File.read(File.join(project_path, "config/deploy.json")))
        deploy_config["unit"].as_s.should eq "space-race-relay.service"
        unit = File.read(File.join(project_path, "deploy", deploy_config["unit"].as_s))
        list_of_unit_lines = unit.lines.map(&.strip)
        service_directory = deploy_config["srv_dir"].as_s
        service_user = deploy_config["service_user"].as_s

        list_of_unit_lines.should contain("EnvironmentFile=#{service_directory}/app.env")
        list_of_unit_lines.should contain("ExecStart=#{service_directory}/current/relay")
        list_of_unit_lines.should contain("WorkingDirectory=#{service_directory}/current")
        list_of_unit_lines.should contain("User=#{service_user}")
        list_of_unit_lines.should contain("Group=#{service_user}")
        # The kit's production.yml (measured on Amber 2.0.0-beta.21) owns the connection
        # limit, the request deadlines and the collector; an Environment= line would win over it.
        list_of_unit_lines.select(&.starts_with?("Environment=")).should be_empty
        production = YAML.parse(File.read(File.join(project_path, "relay/config/environments/production.yml")))
        relay_max_connections = production["server"]["max_connections"].as_i
        relay_max_connections.should eq 2_000
        production["server"]["request_head_timeout_seconds"].as_i.should eq 10
        production["server"]["gc_max_heap_mib"].as_i.should eq 192
        # One descriptor per player's WebSocket, with 256 more for everything else.
        open_file_limit = list_of_unit_lines.select(&.starts_with?("LimitNOFILE=")).last.split('=', 2).last.to_i
        (open_file_limit - 256).should be > relay_max_connections

        readme = File.read(File.join(project_path, "README.md"))
        readme.should contain("#{service_directory}/app.env` with a new `AMBER_SERVER_SECRET_KEY_BASE`")
        readme.should contain("`server.max_connections: 2000`")
        readme.should contain("`gc_max_heap_mib: 192`")
        readme.should_not contain("GC_FREE_SPACE_DIVISOR")
        readme.should_not contain("AMBER_SERVER_MAX_CONNECTIONS")
        # Step 1 names the deploy.json keys the unit's lines must match.
        readme.should contain("`srv_dir` (`#{service_directory}`), `service_user` (`#{service_user}`) and `unit` must match `deploy/space-race-relay.service`")
      end
    end

    it "gives the Mac app the neutral com.example identity, with no AgentC bundle identifier or copyright" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = generate_game(temp_dir)
        mac_app_config_text = File.read(File.join(project_path, "config/mac_app.json"))
        mac_app_config = JSON.parse(mac_app_config_text)

        mac_app_config["bundle_identifier"].as_s.should eq "com.example.space-race"
        mac_app_config["display_name"].as_s.should eq "Space Race"
        mac_app_config["executable_name"].as_s.should eq "space_race"
        mac_app_config["crystal_module"].as_s.should eq "SpaceRace"
        mac_app_config.as_h.has_key?("copyright").should be_false
        mac_app_config_text.downcase.should_not contain("agentc")

        readme = File.read(File.join(project_path, "README.md"))
        readme.should contain("\n## Mac app\n")
        readme.should contain("`config/mac_app.json`, set `bundle_identifier` to your own reverse-DNS name (it starts as `com.example.space-race`")
        readme.should contain("lib/amber_game_kit/tooling/build_mac_app.rb --unsigned")
        readme.should contain("#{AmberCLI::Generators::GameApp::KIT_COMMIT}/docs/guide.md#8-a-mac-app-from-the-same-rules")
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

  describe ".mac_app_config_with_owners_identity" do
    it "rewrites the kit's renamed config/mac_app.json exactly as the kit ships it" do
      identity = AmberCLI::Generators::GameApp::GameIdentity.from_project_name("space_race")
      kit_mac_app_config = identity.rename(AmberCLI::Generators::GameApp::SAMPLE_GAME_FILES["config/mac_app.json"])

      owners_mac_app_config = AmberCLI::Generators::GameApp.mac_app_config_with_owners_identity(kit_mac_app_config, identity)
      owners_mac_app_config.should contain(%("bundle_identifier": "com.example.space-race",))
      owners_mac_app_config.should_not contain("copyright")
      JSON.parse(owners_mac_app_config).as_h.keys.size.should eq JSON.parse(kit_mac_app_config).as_h.keys.size - 1
    end

    it "refuses a config whose bundle identifier is not the kit's, naming the line" do
      identity = AmberCLI::Generators::GameApp::GameIdentity.from_project_name("space_race")
      kit_mac_app_config = identity.rename(AmberCLI::Generators::GameApp::SAMPLE_GAME_FILES["config/mac_app.json"])
      changed = kit_mac_app_config.sub("consulting.agentc.amber-game-kit.space-race", "consulting.agentc.games.space-race")

      expect_raises(AmberCLI::Generators::GameApp::GenerationRefused, /does not hold "bundle_identifier": "consulting\.agentc\.amber-game-kit\.space-race"/) do
        AmberCLI::Generators::GameApp.mac_app_config_with_owners_identity(changed, identity)
      end
    end

    it "refuses a config whose copyright is not the kit's, naming the line" do
      identity = AmberCLI::Generators::GameApp::GameIdentity.from_project_name("space_race")
      kit_mac_app_config = identity.rename(AmberCLI::Generators::GameApp::SAMPLE_GAME_FILES["config/mac_app.json"])
      changed = kit_mac_app_config.sub("AgentC Consulting LLC", "AgentC Consulting, LLC")

      expect_raises(AmberCLI::Generators::GameApp::GenerationRefused, /does not hold "copyright": "AgentC Consulting LLC"/) do
        AmberCLI::Generators::GameApp.mac_app_config_with_owners_identity(changed, identity)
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

  describe "LIST_OF_STANDARD_LIBRARY_TOP_LEVEL_CONSTANTS" do
    it "keeps the standard library's top-level constants, including ones with no located method" do
      list_of_constant_names = AmberCLI::Generators::GameApp::LIST_OF_STANDARD_LIBRARY_TOP_LEVEL_CONSTANTS

      {"Time", "Process", "Random", "Object", "String", "Int32", "LibC", "Bytes", "Deprecated"}.each do |constant_name|
        list_of_constant_names.should contain(constant_name)
      end
    end

    it "leaves out amber_cli's own constants and its shards' constants" do
      list_of_constant_names = AmberCLI::Generators::GameApp::LIST_OF_STANDARD_LIBRARY_TOP_LEVEL_CONSTANTS

      {"AmberCLI", "Sentry", "Components", "Grant", "AssetPipeline", "Beryl", "Mica", "DB", "MySql"}.each do |constant_name|
        list_of_constant_names.should_not contain(constant_name)
      end
    end
  end
end

describe AmberCLI::Generators::GameApp::GameIdentity do
  describe ".from_project_name" do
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

    it "refuses a name whose module is a shard the game's relay requires, naming the clash" do
      {"beryl" => "Beryl", "mica" => "Mica", "amber" => "Amber"}.each do |project_name, constant_name|
        expect_raises(AmberCLI::Generators::GameApp::InvalidGameName, /#{constant_name} is already a top-level Crystal type/) do
          AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name)
        end
      end
    end

    context "at the boundary: a name one letter away from a script of the kit" do
      it "is accepted" do
        AmberCLI::Generators::GameApp::GameIdentity.from_project_name("save_note").snake_name.should eq("save_note")
      end
    end

    context "just past the boundary: the name of a script of the kit" do
      it "refuses a name that one of the game's own scripts carries, naming the file" do
        {"own_use_tally", "party_copy_sending", "save_notes"}.each do |project_name|
          expected_message = "'#{project_name}' cannot name a game: two of the game's files would both be " \
                             "web/js/#{project_name}.js; pick another name such as #{project_name}_game"
          expect_raises(AmberCLI::Generators::GameApp::InvalidGameName, /\A#{Regex.escape(expected_message)}\z/) do
            AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name)
          end
          AmberCLI::Generators::GameApp::GameIdentity.from_project_name("#{project_name}_game")
            .snake_name.should eq("#{project_name}_game")
        end
      end
    end

    it "accepts names of amber_cli's own shards, which the game never loads" do
      {"sentry" => "Sentry", "components" => "Components", "grant" => "Grant", "asset_pipeline" => "AssetPipeline"}.each do |project_name, pascal_name|
        AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name).pascal_name.should eq(pascal_name)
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

  describe "#path_written_twice" do
    it "names the file that the game's main script and the kit's script would share" do
      AmberCLI::Generators::GameApp::GameIdentity.new("save_notes").path_written_twice.should eq("web/js/save_notes.js")
    end

    context "at the boundary: a name that shares only a part with a script of the kit" do
      it "answers nil" do
        {"save_note", "save_notes2", "save_notes_game", "notes"}.each do |snake_name|
          AmberCLI::Generators::GameApp::GameIdentity.new(snake_name).path_written_twice.should be_nil
        end
      end
    end

    context "just past the boundary: every name under which two files of the game would share a path" do
      it "finds each of them, and there are three" do
        list_of_paths = AmberCLI::Generators::GameApp::LIST_OF_SAMPLE_GAME_PATHS +
                        AmberCLI::Generators::GameApp::LIST_OF_ADDED_PATHS
        list_of_renamed_paths, list_of_kept_paths = list_of_paths.partition(&.matches?(/sample[_-]game/))
        list_of_names = list_of_renamed_paths.flat_map do |renamed_path|
          pattern = /\A#{renamed_path.split(/sample[_-]game/).join("([a-z0-9_-]+)") { |part| Regex.escape(part) }}\z/
          list_of_kept_paths.compact_map(&.match(pattern)).map(&.[1])
        end

        list_of_names.uniq.sort!.should eq(["own_use_tally", "party_copy_sending", "save_notes"])
        list_of_names.each do |snake_name|
          identity = AmberCLI::Generators::GameApp::GameIdentity.new(snake_name)
          identity.path_written_twice.should_not be_nil
          identity.path_written_twice.should eq("web/js/#{snake_name}.js")
        end
      end
    end
  end
end
