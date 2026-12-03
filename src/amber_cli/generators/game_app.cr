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
# supported list moves), then the kit-toolchain `uses:` SHA in
# .github/workflows/ci.yml, which CI checks against `KIT_COMMIT`.
module AmberCLI::Generators
  class GameApp
    # amberframework/amber_game_kit release v0.1.1 (signed tag).
    KIT_COMMIT      = "5b03a7382d9ec97afbf90a6eabe683116fa573f2"
    KIT_RELEASE_TAG = "v0.1.1"
    # sha256 of the release's source tarball amber_game_kit-0.1.1.tar.gz
    # (`git archive --prefix=amber_game_kit-0.1.1/ v0.1.1 | gzip -n -9`), as the
    # release notes publish it; CI checks templates/game/sample_game/ against it.
    KIT_TARBALL_SHA256 = "2c4a04d4f1c77f193725b26e875fc48b3c7599645a3a89bfddb01f14106d9300"
    # The version the kit's shard.yml names at KIT_COMMIT.
    KIT_VERSION = "0.1.0"

    # The Amber V2 commit the relay pins: the one the kit's toolchain.lock.json
    # lists in list_of_supported_amber_commits (verify_toolchain.rb refuses others).
    RELAY_AMBER_COMMIT  = "c49aa6549c95b77b591a9f373312ddafd1daf961"
    RELAY_AMBER_VERSION = "2.0.0-beta.16"

    # One entry of a shard.lock a generated game ships with.
    record LockedShard, shard_name : String, git : String, version : String, checksum : String

    # The checksums are what Minecart 2025.11.25.10 recorded on 2026-12-03 for a
    # fresh `minecart install` of a root and a relay/ manifest pinned to these
    # commits (trust on first use, then checked against the kit's release
    # tarball); moving a pin means re-recording its checksum the same way.
    KIT_LOCKED_SHARD = LockedShard.new("amber_game_kit", "https://github.com/amberframework/amber_game_kit.git",
      "#{KIT_VERSION}+git.commit.#{KIT_COMMIT}", "sha256-v2:d22ab41e15af71b92ad2cb4f18b256ac632dbfef418c51954b924751ed0ce936")
    RELAY_AMBER_LOCKED_SHARD = LockedShard.new("amber", "https://github.com/amberframework/amber.git",
      "#{RELAY_AMBER_VERSION}+git.commit.#{RELAY_AMBER_COMMIT}", "sha256-v2:2968119b18f33f46c19ae337abad4078da27706001a0afd60334394a95647c8f")

    # The root shard.lock pins only the kit; the relay's pins Amber and the kit.
    LIST_OF_ROOT_LOCKED_SHARDS  = [KIT_LOCKED_SHARD]
    LIST_OF_RELAY_LOCKED_SHARDS = [RELAY_AMBER_LOCKED_SHARD, KIT_LOCKED_SHARD]

    # The name the kit's sample game carries, in the spelling of each file.
    TEMPLATE_SNAKE_NAME = "sample_game"

    # Every file of the kit's sample game this generator writes, relative to
    # the sample game's root (in templates/game/sample_game/ each `.cr` file is
    # stored as `.cr.template`).
    LIST_OF_SAMPLE_GAME_PATHS = [
      "config/deploy.json",
      "config/performance_budget.json",
      "config/tooling.json",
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
      "spec/spec_helper.cr",
      "spec/world_spec.cr",
      "src/sample_game.cr",
      "src/sample_game/player_action.cr",
      "src/sample_game/room.cr",
      "src/sample_game/walker.cr",
      "src/sample_game/world.cr",
      "src/sample_game_wasm.cr",
      "tooling/playtest_steps.rb",
      "tooling/soak_bot.rb",
      "web/css/sample_game.css",
      "web/game_config.js",
      "web/index.html",
      "web/js/sample_game.js",
    ]

    # Files amber_cli adds to every game (README, .gitignore, first run script).
    LIST_OF_ADDED_PATHS = [
      ".gitignore",
      "README.md",
      "tooling/first_run.rb",
    ]

    # Relative path => contents, read from templates/game/ at compile time.
    {% begin %}
      SAMPLE_GAME_FILES = {
        {% for relative_path in LIST_OF_SAMPLE_GAME_PATHS %}
          {% stored_path = relative_path.ends_with?(".cr") ? "#{relative_path.id}.template" : relative_path %}
          {{relative_path}} => {{ read_file("#{__DIR__}/../templates/game/sample_game/#{stored_path.id}") }},
        {% end %}
      } of String => String
      ADDED_FILES = {
        {% for relative_path in LIST_OF_ADDED_PATHS %}
          {{relative_path}} => {{ read_file("#{__DIR__}/../templates/game/added/#{relative_path.id}") }},
        {% end %}
      } of String => String
    {% end %}

    # Paths written executable.
    LIST_OF_EXECUTABLE_PATHS = ["tooling/first_run.rb"]

    # Names a game cannot take: they clash with the shards it requires or with
    # the spec framework.
    LIST_OF_RESERVED_NAMES = %w[amber amber_game_kit spec json log]

    # Raised for a project name the game cannot carry.
    class InvalidGameName < Exception
    end

    # The new game's name in each spelling the sample game's files use.
    struct GameIdentity
      getter snake_name : String
      getter pascal_name : String
      getter camel_name : String
      getter kebab_name : String
      getter title : String

      # Answers the identity for a project name such as `my_game`, `my-game` or
      # `MyGame`; raises `InvalidGameName` for one a Crystal module, a shard and
      # a URL path cannot all carry.
      def self.from_project_name(project_name : String) : GameIdentity
        snake_name = project_name.underscore.tr("-", "_")
        unless snake_name.matches?(/\A[a-z][a-z0-9]*(_[a-z0-9]+)*\z/)
          raise InvalidGameName.new("'#{project_name}' cannot name a game: use lowercase letters, digits and " \
                                    "single underscores or dashes, starting with a letter (for example my_game)")
        end
        if LIST_OF_RESERVED_NAMES.includes?(snake_name)
          raise InvalidGameName.new("'#{project_name}' cannot name a game: it clashes with the #{snake_name} " \
                                    "the game requires; pick another name")
        end
        new(snake_name)
      end

      def initialize(@snake_name : String)
        list_of_words = @snake_name.split('_')
        @pascal_name = list_of_words.map(&.capitalize).join
        @camel_name = list_of_words.first + list_of_words.skip(1).map(&.capitalize).join
        @kebab_name = list_of_words.join('-')
        @title = list_of_words.map(&.capitalize).join(' ')
      end

      # Sample-game spelling => this game's spelling. The rules prefix appears
      # only quoted (`prefix: "sample"`), so it is matched with its quotes.
      def replacements : Hash(String, String)
        {
          "SampleGame"   => pascal_name,
          "sampleGame"   => camel_name,
          "sample_game"  => snake_name,
          "sample-game"  => kebab_name,
          "Sample Game"  => title,
          "sample game"  => title,
          "\"sample\""   => "\"#{snake_name}\"",
          "../tooling/"  => "lib/amber_game_kit/tooling/",
          "@kit_commit@" => KIT_COMMIT,
        }
      end

      # Answers *text* with every sample-game spelling replaced in one pass,
      # so a name that contains "sample" is never renamed twice.
      def rename(text : String) : String
        table = replacements
        text.gsub(Regex.union(table.keys)) { |found| table[found] }
      end
    end

    getter path : String
    getter identity : GameIdentity

    def initialize(@path : String, project_name : String)
      @identity = GameIdentity.from_project_name(project_name)
    end

    def generate : Nil
      write_template_files(SAMPLE_GAME_FILES)
      write_template_files(ADDED_FILES)
      create_shard_yml
      create_relay_shard_yml
      write_shard_lock(File.join(path, "shard.lock"), LIST_OF_ROOT_LOCKED_SHARDS)
      write_shard_lock(File.join(path, "relay", "shard.lock"), LIST_OF_RELAY_LOCKED_SHARDS)
      link_relay_public_to_web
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

    # The relay serves the page from relay/public/<game>, a link to web/.
    private def link_relay_public_to_web : Nil
      File.symlink("../../web", File.join(path, "relay", "public", identity.snake_name))
    end
  end
end
