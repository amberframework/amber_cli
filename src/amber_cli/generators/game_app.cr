# Generates a co-op browser game on the Amber Game Kit: `amber new my_game --type game`.
#
# The game is the kit's `sample_game/` at `KIT_COMMIT`, copied into
# `src/amber_cli/templates/game/sample_game/` and embedded here at compile time,
# with every `sample_game` identity renamed to the new project's name. The kit
# keeps its game logic in `lib/amber_game_kit/` after `minecart install --frozen`;
# both manifests depend on the kit by commit and both lockfiles are written here,
# pinned to that commit with the checksums Minecart records.
#
# Moving to a new kit release is one place: copy the release's `sample_game/`
# over `templates/game/sample_game/` (leaving out its two `shard.yml`, two
# `shard.lock` and the `relay/public/sample_game` link, which this class writes,
# and adding `.template` to each `.cr` file so `crystal docs`, the formatter and
# ameba leave the game's Crystal out of amber_cli's own, as `.cr.ecr` does),
# update `LIST_OF_SAMPLE_GAME_PATHS` if files were added or removed, update
# `KIT_COMMIT`, `KIT_RELEASE_TAG`, `KIT_TARBALL_SHA256`, `KIT_VERSION` and the
# checksum in `KIT_LOCKED_SHARD` (and the relay's Amber pin when the kit's
# supported list moves, with a locked entry for each shard that Amber itself
# depends on), then the kit-toolchain `uses:` SHA in .github/workflows/ci.yml,
# which CI checks against `KIT_COMMIT`.
module AmberCLI::Generators
  class GameApp
    # amberframework/amber_game_kit release v0.1.5 (signed tag).
    KIT_COMMIT      = "0d74f4c3e3c47cd447085040187cbb55b5d60181"
    KIT_RELEASE_TAG = "v0.1.5"
    # sha256 of the release's source tarball amber_game_kit-0.1.5.tar.gz
    # (`git archive --prefix=amber_game_kit-0.1.5/ v0.1.5 | gzip -n -9`), as the
    # release notes publish it; CI checks templates/game/sample_game/ against it.
    KIT_TARBALL_SHA256 = "433f3ab4b492a7a357e9da7749f21926ef3985765b8079ba147fcf0edcff59de"
    # The version the kit's shard.yml names at KIT_COMMIT.
    KIT_VERSION = "0.1.5"

    # The Amber V2 commit the relay pins: the one the kit's toolchain.lock.json
    # lists in list_of_supported_amber_commits (verify_toolchain.rb refuses others).
    RELAY_AMBER_COMMIT  = "19ee27724652306fc28453f621a4110aaa3c56d1"
    RELAY_AMBER_VERSION = "2.0.0-beta.21"

    # One entry of a shard.lock a generated game ships with.
    record LockedShard, shard_name : String, git : String, version : String, checksum : String

    # The checksums are what Minecart recorded (the kit's when its pin moved, the
    # others on 2026-12-12) for a fresh `minecart install` of a root and a relay/
    # manifest pinned to these commits (trust on first use, then checked against
    # the kit's release tarball; Amber's equals the one `amber new` writes for web apps, and
    # Beryl's and Mica's equal the kit's own relay lock); moving a pin means
    # re-recording its checksum the same way.
    KIT_LOCKED_SHARD = LockedShard.new("amber_game_kit", "https://github.com/amberframework/amber_game_kit.git",
      "#{KIT_VERSION}+git.commit.#{KIT_COMMIT}", "sha256-v2:00ad278599752d1c8afe559dd402b3f9d5b4c36b08262a99a99936652fd4a7fd")
    RELAY_AMBER_LOCKED_SHARD = LockedShard.new("amber", "https://github.com/amberframework/amber.git",
      "#{RELAY_AMBER_VERSION}+git.commit.#{RELAY_AMBER_COMMIT}", "sha256-v2:953a523467bd9427ef1cb2545c6d2cc60b2cb5ddb6e12cf8ea4585af7f3203d2")

    # Amber 2.0.0-beta.21's own dependencies, at the versions its shard.yml pins.
    RELAY_BERYL_LOCKED_SHARD = LockedShard.new("beryl", "https://github.com/amberframework/beryl.git",
      "0.2.10", "sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad")
    RELAY_MICA_LOCKED_SHARD = LockedShard.new("mica", "https://github.com/amberframework/mica.git",
      "0.10.3", "sha256-v2:ef02311320ba955b07f7f4bde4c606fe32ad48f66f3349fe5bed4c265bf32a79")

    # The root shard.lock pins only the kit; the relay's pins Amber, the kit and
    # Amber's own dependencies, in Minecart's alphabetical order.
    LIST_OF_ROOT_LOCKED_SHARDS  = [KIT_LOCKED_SHARD]
    LIST_OF_RELAY_LOCKED_SHARDS = [RELAY_AMBER_LOCKED_SHARD, KIT_LOCKED_SHARD, RELAY_BERYL_LOCKED_SHARD, RELAY_MICA_LOCKED_SHARD]

    # The name the kit's sample game carries, in the spelling of each file.
    TEMPLATE_SNAKE_NAME = "sample_game"

    # Every file of the kit's sample game this generator writes, relative to
    # the sample game's root (in templates/game/sample_game/ each `.cr` file is
    # stored as `.cr.template`).
    LIST_OF_SAMPLE_GAME_PATHS = [
      "config/deploy.json",
      "config/mac_app.json",
      "config/performance_budget.json",
      "config/tooling.json",
      "mac/sample_game/build_room_draw_list.cr",
      "mac/sample_game/play_sample_game_on_mac.cr",
      "mac/sample_game/playtest_script.cr",
      "relay/config/application.cr",
      "relay/config/environments/development.yml",
      "relay/config/environments/production.yml",
      "relay/config/environments/test.yml",
      "relay/config/initializers/game_kit.cr",
      "relay/config/routes.cr",
      "relay/public/robots.txt",
      "relay/spec/relay_spec.cr",
      "relay/spec/spec_helper.cr",
      "relay/src/controllers/game_controller.cr",
      "relay/src/controllers/health_controller.cr",
      "relay/src/relay.cr",
      "spec/mac/device_save_spec.cr",
      "spec/mac/play_sample_game_on_mac_spec.cr",
      "spec/mac/spec_helper.cr",
      "spec/spec_helper.cr",
      "spec/world_spec.cr",
      "src/sample_game.cr",
      "src/sample_game_mac.cr",
      "src/sample_game/player_action.cr",
      "src/sample_game/room.cr",
      "src/sample_game/walker.cr",
      "src/sample_game/world.cr",
      "src/sample_game_wasm.cr",
      "tooling/playtest_steps.rb",
      "tooling/room_floor.rb",
      "tooling/soak_bot.rb",
      "web/css/sample_game.css",
      "web/game_config.js",
      "web/index.html",
      "web/js/own_use_tally.js",
      "web/js/party_copy_sending.js",
      "web/js/sample_game.js",
      "web/js/save_notes.js",
    ]

    # Files amber_cli adds to every game (README, .gitignore, the relay's systemd unit,
    # first run script).
    LIST_OF_ADDED_PATHS = [
      ".gitignore",
      "README.md",
      "deploy/sample-game-relay.service",
      "tooling/first_run.rb",
    ]

    # Relative path => contents, read from templates/game/ at compile time.
    {% begin %}
      SAMPLE_GAME_FILES = {
        {% for relative_path in LIST_OF_SAMPLE_GAME_PATHS %}
          {% stored_path = relative_path.ends_with?(".cr") ? "#{relative_path.id}.template" : relative_path %}
          {{ relative_path }} => {{ read_file("#{__DIR__}/../templates/game/sample_game/#{stored_path.id}") }},
        {% end %}
      } of String => String
      ADDED_FILES = {
        {% for relative_path in LIST_OF_ADDED_PATHS %}
          {{ relative_path }} => {{ read_file("#{__DIR__}/../templates/game/added/#{relative_path.id}") }},
        {% end %}
      } of String => String
    {% end %}

    # Paths written executable.
    LIST_OF_EXECUTABLE_PATHS = ["tooling/first_run.rb"]

    # The standard library's top-level constants amber_cli compiles with (Time,
    # Process, Random, ...). A game's rules module `<Pascal>` and its relay module
    # `<Pascal>Relay` sit at the top level, so a name that reuses one of these
    # either fails to compile ("Time is not a module, it's a struct") or reopens
    # a stdlib module.
    #
    # amber_cli's own constants and its shards' (AmberCLI, Sentry, Components,
    # Grant, ...) are left out: the game never loads them. A constant counts as
    # amber_cli's own when some method of it, or of a type nested up to four
    # levels below it, has a known file and none of those files is under the
    # compiler's standard library directory (the one holding `object.cr`). A
    # constant with no located method (annotations, aliases, primitives) stays
    # in the list, so the check errs toward refusing a name. The list is built
    # once every file is loaded, so it sees the whole program.
    macro finished
      LIST_OF_STANDARD_LIBRARY_TOP_LEVEL_CONSTANTS = {% begin %}
        {% object_file = Object.methods.map(&.filename).find { |filename| filename && filename.ends_with?("object.cr") } %}
        {% standard_library_directory = object_file[0...-"object.cr".size] %}
        {% list_of_constant_names = [] of StringLiteral %}
        {% for constant_name in @top_level.constants %}
          {% constant = @top_level.constant(constant_name) %}
          {% list_of_filenames = [] of StringLiteral %}
          {% if constant.is_a?(TypeNode) %}
            {% list_of_types = [constant] %}
            {% for _depth in [1, 2, 3, 4] %}
              {% list_of_nested_types = [] of TypeNode %}
              {% for type in list_of_types %}
                {% list_of_filenames = list_of_filenames + (type.methods + type.class.methods).map(&.filename) %}
                {% for nested_name in type.constants %}
                  {% nested = type.constant(nested_name) %}
                  {% if nested.is_a?(TypeNode) && nested.name.starts_with?("#{type.name}::") %}
                    {% list_of_nested_types << nested %}
                  {% end %}
                {% end %}
              {% end %}
              {% list_of_types = list_of_nested_types %}
            {% end %}
          {% else %}
            {% list_of_filenames << constant.filename %}
          {% end %}
          {% list_of_located_filenames = list_of_filenames.reject(&.nil?) %}
          {% if list_of_located_filenames.empty? || list_of_located_filenames.any?(&.starts_with?(standard_library_directory)) %}
            {% list_of_constant_names << constant_name.stringify %}
          {% end %}
        {% end %}
        {{ list_of_constant_names }}
      {% end %}
    end

    # Top-level constants a game loads beyond that standard library: the shards
    # the game and its relay require (the kit, Amber and Amber's Beryl and Mica)
    # and stdlib modules outside amber_cli's own requires.
    LIST_OF_GAME_TOP_LEVEL_CONSTANTS = %w[
      Amber AmberGameKit Beryl Mica LibBrotliEncodeIntrinsics
      Spec Log JSON YAML HTTP URI XML CSV ECR UUID Base64 Digest Crypto OpenSSL
      Compress Socket OptionParser WebSocket Benchmark Colorize Termios Semantic SemanticVersion
    ]

    # Browser globals the page would replace with `window.<camelName> = {...}`
    # (some are read-only and throw in a module's strict mode; others are what
    # the kit's probe, logging and invite code use).
    LIST_OF_RESERVED_PAGE_GLOBALS = %w[
      window document location top self parent frames name length history navigator performance
      console crypto origin status event screen opener closed external globalThis amberGameKitProbe
    ]

    # Raised when the game cannot be written; the message says why and what to do.
    class GenerationRefused < Exception
    end

    # Raised for a project name the game cannot carry.
    class InvalidGameName < GenerationRefused
    end

    # The new game's name in each spelling the sample game's files use.
    struct GameIdentity
      getter snake_name : String
      getter pascal_name : String
      getter camel_name : String
      getter kebab_name : String
      getter title : String
      # Sample-game spelling => this game's spelling, built once.
      getter replacements : Hash(String, String)

      @replacement_pattern : Regex

      # Answers the identity for a project name such as `my_game`, `my-game` or
      # `MyGame`; raises `InvalidGameName`, naming the clash, for one that a
      # Crystal module, a shard, a URL path and a page global cannot all carry.
      def self.from_project_name(project_name : String) : GameIdentity
        snake_name = project_name.underscore.tr("-", "_")
        unless snake_name.matches?(/\A[a-z][a-z0-9]*(_[a-z0-9]+)*\z/)
          raise InvalidGameName.new("'#{project_name}' cannot name a game: use letters, digits and single " \
                                    "underscores or dashes, starting with a letter (my_game, my-game and " \
                                    "MyGame all work; MyGame becomes my_game)")
        end
        identity = new(snake_name)
        if clash = identity.top_level_clash
          raise InvalidGameName.new("'#{project_name}' cannot name a game: #{clash} is already a top-level " \
                                    "Crystal type (standard library or a shard the game requires), so the " \
                                    "game's module would clash with it; pick another name such as " \
                                    "#{snake_name}_game")
        end
        if LIST_OF_RESERVED_PAGE_GLOBALS.includes?(identity.camel_name)
          raise InvalidGameName.new("'#{project_name}' cannot name a game: window.#{identity.camel_name} is a " \
                                    "browser page global the game's page would replace; pick another name such " \
                                    "as #{snake_name}_game")
        end
        if repeated_path = identity.path_written_twice
          raise InvalidGameName.new("'#{project_name}' cannot name a game: two of the game's files would both be " \
                                    "#{repeated_path}; pick another name such as #{snake_name}_game")
        end
        identity
      end

      def initialize(@snake_name : String)
        list_of_words = @snake_name.split('_')
        @pascal_name = list_of_words.map(&.capitalize).join
        @camel_name = list_of_words.first + list_of_words.skip(1).map(&.capitalize).join
        @kebab_name = list_of_words.join('-')
        @title = list_of_words.map(&.capitalize).join(' ')
        # The rules prefix appears only quoted (`prefix: "sample"`), so it is
        # matched with its quotes; lowercase prose ("the sample game's relay")
        # reads as plain "game".
        @replacements = {
          "SampleGame"   => @pascal_name,
          "sampleGame"   => @camel_name,
          "sample_game"  => @snake_name,
          "sample-game"  => @kebab_name,
          "Sample Game"  => @title,
          "sample game"  => "game",
          "\"sample\""   => "\"#{@snake_name}\"",
          "../tooling/"  => "lib/amber_game_kit/tooling/",
          "@kit_commit@" => KIT_COMMIT,
        }
        @replacement_pattern = Regex.union(@replacements.keys)
      end

      # The top-level constant the game's rules module or relay module would
      # reuse, if any.
      def top_level_clash : String?
        {pascal_name, "#{pascal_name}Relay"}.find do |module_name|
          LIST_OF_STANDARD_LIBRARY_TOP_LEVEL_CONSTANTS.includes?(module_name) ||
            LIST_OF_GAME_TOP_LEVEL_CONSTANTS.includes?(module_name)
        end
      end

      # The path that two of the game's files would share under this name, if
      # any: `web/js/save_notes.js` for `save_notes`, where the game's main
      # script and the kit's `save_notes.js` meet.
      def path_written_twice : String?
        set_of_paths = Set(String).new
        list_of_paths = LIST_OF_SAMPLE_GAME_PATHS + LIST_OF_ADDED_PATHS
        list_of_paths.map { |relative_path| rename(relative_path) }.find { |new_path| !set_of_paths.add?(new_path) }
      end

      # Answers *text* with every sample-game spelling replaced in one pass,
      # so a name that contains "sample" is never renamed twice.
      def rename(text : String) : String
        text.gsub(@replacement_pattern) { |found| @replacements[found] }
      end
    end

    getter path : String
    getter identity : GameIdentity

    # Raises `InvalidGameName` for a name the game cannot carry and
    # `GenerationRefused` for a *path* that already holds files, before anything
    # is written.
    def initialize(@path : String, project_name : String)
      @identity = GameIdentity.from_project_name(project_name)
      if Dir.exists?(@path) && !Dir.empty?(@path)
        raise GenerationRefused.new("#{@path} already exists and is not empty; a game starts in a new or empty directory.")
      end
    end

    def generate : Nil
      write_template_files(SAMPLE_GAME_FILES)
      write_template_files(ADDED_FILES)
      create_shard_yml
      create_relay_shard_yml
      write_shard_lock(File.join(path, "shard.lock"), LIST_OF_ROOT_LOCKED_SHARDS)
      write_shard_lock(File.join(path, "relay", "shard.lock"), LIST_OF_RELAY_LOCKED_SHARDS)
      link_relay_public_to_web
      name_the_relay_unit_file_in_deploy_config
      give_the_mac_app_the_owners_identity
    end

    private def write_template_files(files : Hash(String, String)) : Nil
      files.each do |relative_path, content|
        target = File.join(path, identity.rename(relative_path))
        Dir.mkdir_p(File.dirname(target))
        File.write(target, identity.rename(content))
        File.chmod(target, 0o755) if LIST_OF_EXECUTABLE_PATHS.includes?(relative_path)
      end
    end

    private def create_shard_yml : Nil
      File.write(File.join(path, "shard.yml"), <<-SHARD)
        name: #{identity.snake_name}
        version: 0.1.0

        description: |
          #{identity.title}: a co-op browser game on the Amber Game Kit. Its rules compile to
          WebAssembly; its relay lives in relay/.

        crystal: ">= 1.22.0, < 2.0"

        license: MIT

        dependencies:
          amber_game_kit:
            github: amberframework/amber_game_kit
            commit: #{KIT_COMMIT}

        SHARD
    end

    private def create_relay_shard_yml : Nil
      File.write(File.join(path, "relay", "shard.yml"), <<-SHARD)
        name: #{identity.snake_name}_relay
        version: 0.1.0

        description: |
          #{identity.title}'s relay: a thin Amber V2 app over the Amber Game Kit's relay base.
          It seats players in rooms, passes messages between them and serves the game's page.

        crystal: ">= 1.22.0, < 2.0"

        license: MIT

        targets:
          relay:
            main: src/relay.cr

        dependencies:
          amber:
            github: amberframework/amber
            commit: #{RELAY_AMBER_COMMIT} # the Amber V2 commit the kit supports
          amber_game_kit:
            github: amberframework/amber_game_kit
            commit: #{KIT_COMMIT}

        SHARD
    end

    private def write_shard_lock(lock_path : String, list_of_locked_shards : Array(LockedShard)) : Nil
      content = String.build do |lock|
        lock << "version: 2.0\nshards:\n"
        list_of_locked_shards.each_with_index do |shard, index|
          lock << "\n" if index > 0
          lock << "  #{shard.shard_name}:\n"
          lock << "    git: #{shard.git}\n"
          lock << "    version: #{shard.version}\n"
          lock << "    checksum: #{shard.checksum}\n"
        end
      end
      File.write(lock_path, content)
    end

    # The kit's config/deploy.json names the unit without its `.service` suffix, and
    # deploy.rb installs `deploy/<unit>` under exactly that name, which systemd does not
    # load. The generated game ships `deploy/<kebab>-relay.service`, so its deploy.json
    # names that file.
    private def name_the_relay_unit_file_in_deploy_config : Nil
      deploy_config_path = File.join(path, "config", "deploy.json")
      relay_unit = %("unit": "#{identity.kebab_name}-relay")
      deploy_config = File.read(deploy_config_path)
      unless deploy_config.includes?(relay_unit)
        raise GenerationRefused.new("config/deploy.json does not name the unit #{relay_unit}; the kit's sample changed")
      end
      File.write(deploy_config_path, deploy_config.sub(relay_unit, %("unit": "#{identity.kebab_name}-relay.service")))
    end

    # The kit's config/mac_app.json carries AgentC's reverse-DNS bundle identifier and
    # copyright. build_mac_app.rb writes both into the app's Info.plist, and the Mac app
    # keeps its device saves under the bundle identifier, so the generated game starts
    # in the neutral `com.example.<kebab>` namespace amber_cli's native apps use, with no
    # copyright (an optional key the README tells the owner to add).
    private def give_the_mac_app_the_owners_identity : Nil
      mac_app_config_path = File.join(path, "config", "mac_app.json")
      File.write(mac_app_config_path, self.class.mac_app_config_with_owners_identity(File.read(mac_app_config_path), identity))
    end

    # Answers the renamed kit config/mac_app.json *kit_mac_app_config* with the bundle
    # identifier `com.example.<kebab>` and without the copyright line. Raises
    # `GenerationRefused` when either kit line is not there word for word, so a kit
    # release that changes them is noticed instead of shipping AgentC's identity.
    def self.mac_app_config_with_owners_identity(kit_mac_app_config : String, identity : GameIdentity) : String
      kit_bundle_identifier = %("bundle_identifier": "consulting.agentc.amber-game-kit.#{identity.kebab_name}",)
      kit_copyright = %(\n  "copyright": "AgentC Consulting LLC",)
      {kit_bundle_identifier, kit_copyright}.each do |kit_line|
        unless kit_mac_app_config.includes?(kit_line)
          raise GenerationRefused.new("config/mac_app.json does not hold #{kit_line.strip}; the kit's sample changed")
        end
      end
      owners_bundle_identifier = %("bundle_identifier": "com.example.#{identity.kebab_name}",)
      kit_mac_app_config.sub(kit_bundle_identifier, owners_bundle_identifier).sub(kit_copyright, "")
    end

    # The relay serves the page from relay/public/<game>, a link to web/.
    private def link_relay_public_to_web : Nil
      File.symlink("../../web", File.join(path, "relay", "public", identity.snake_name))
    end
  end
end
