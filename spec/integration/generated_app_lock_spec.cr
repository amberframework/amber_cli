require "digest/sha256"
require "../amber_cli_spec"
require "../support/stopping_new_command"
require "../support/web_app_locks"

# An earlier Grant release than the pinned one, v0.32.4.
private EARLIER_GRANT_VERSION = "0.32.4"
private EARLIER_GRANT_COMMIT  = "1fddc9ec90276841046c1018e082a76b46e933fc"

# Runs Minecart in *app* with its cache in *cache_path* and returns whether it
# succeeded and what it printed.
private def run_minecart(app : String, cache_path : String, list_of_arguments : Array(String)) : {Bool, String}
  output = IO::Memory.new
  status = Process.run("minecart", list_of_arguments, chdir: app, output: output, error: output,
    env: {"SHARDS_CACHE_PATH" => cache_path})
  {status.success?, output.to_s}
end

# Runs `amber new` for *database* with a cache of its own, empty at the start,
# and yields the app and that cache.
private def with_new_app(database : String, & : String, String ->)
  SpecHelper.within_temp_directory do |temp_dir|
    cache_path = File.join(temp_dir, "cache")
    previous_cache_path = ENV["SHARDS_CACHE_PATH"]?
    ENV["SHARDS_CACHE_PATH"] = cache_path
    begin
      StoppingNewCommand.new("new").parse_and_execute(["locked_app", "--type=web", "--skip-agent-setup", "-d", database])
    ensure
      ENV["SHARDS_CACHE_PATH"] = previous_cache_path
    end
    yield File.join(temp_dir, "locked_app"), cache_path
  end
end

# What Minecart prints for a shard.lock whose Grant is not the one shard.yml pins.
private GRANT_REFUSAL = "E: Outdated shard.lock (grant requirements changed). Please run shards update instead."

{% if flag?(:linux) && flag?(:x86_64) %}
  # What Minecart 2025.11.25.8 prints on the second install: it hashes a checkout
  # its own way, so Beryl's recorded checksum never matches.
  private OLDER_MINECART_REFUSAL = <<-TEXT
    E: Checksum verification failed for beryl.
      Expected: sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad
      Got:      sha256:52b7a26a878c4b8d9f780b96f07c7c4c15b26e409d88fd73666431d2105eb047
    TEXT

  # Puts the published Minecart *version* first on PATH once its archive has
  # the SHA-256 *archive_digest*.
  private def with_published_minecart(version : String, archive_digest : String, &)
    SpecHelper.within_temp_directory do |tools|
      archive_path = File.join(tools, "minecart.tar.gz")
      address = "https://github.com/crimson-knight/shards/releases/download/v#{version}/minecart-linux-x86_64.tar.gz"
      Process.run("curl", ["-fsSL", "--retry", "3", "-o", archive_path, address], error: STDERR).success?.should be_true
      Digest::SHA256.new.file(archive_path).hexfinal.should eq(archive_digest)
      Process.run("tar", ["-xzf", archive_path, "-C", tools, "minecart"], error: STDERR).success?.should be_true

      previous_path = ENV["PATH"]
      ENV["PATH"] = "#{tools}:#{previous_path}"
      begin
        version_line = IO::Memory.new
        Process.run("minecart", ["--version"], output: version_line)
        version_line.to_s.should start_with("Minecart #{version} ")
        yield
      ensure
        ENV["PATH"] = previous_path
      end
    end
  end

  # 2025.11.25.9 and 2025.11.25.10 were published as source only, so the oldest
  # program that knows `sha256-v2:` checksums is 2025.11.25.11's.
  describe "The shard.lock amber new writes, installed by another Minecart release" do
    it "is installed as written by 2025.11.25.11" do
      with_published_minecart("2025.11.25.11", "bc35bb9cc4aef720d9eef1971eaf5b601fdaf0b0838ae5ef9cad29edc68f3e89") do
        with_new_app("sqlite") do |app, _|
          File.read(File.join(app, "shard.lock")).should eq(WebAppLocks::SHARED)
          File.file?(File.join(app, ".claude", "CLAUDE.md")).should be_true
        end
      end
    end

    it "stops 2025.11.25.8, which hashes a checkout another way, and keeps the project files" do
      with_published_minecart("2025.11.25.8", "60e01c2c0839b158eab3450a7c952cf66658c0dff97e30df63ae1f3bad12882d") do
        SpecHelper.within_temp_directory do |temp_dir|
          command = StoppingNewCommand.new("new")
          expect_raises(StoppingNewCommand::Stopped, "exit 1") do
            command.parse_and_execute(["locked_app", "--type=web", "--skip-agent-setup"])
          end
          command.list_of_errors.should eq(["Minecart install --frozen failed; the project files were kept."])

          app = File.join(temp_dir, "locked_app")
          File.read(File.join(app, "shard.lock")).should eq(WebAppLocks::SHARED)
          File.read(File.join(app, "shard.yml")).should contain("commit: #{AmberCLI::AmberRelease::COMMIT}")
          File.exists?(File.join(app, ".claude", "CLAUDE.md")).should be_false

          # `amber new` lets Minecart print its own refusal; the same install shows it.
          succeeded, output = run_minecart(app, File.join(temp_dir, "cache"), ["install", "--frozen", "--no-color"])
          succeeded.should be_false
          output.should contain(OLDER_MINECART_REFUSAL)
        end
      end
    end
  end
{% end %}

{% unless flag?(:win32) %}
  # One install from an empty cache per database, since each fetches every shard.
  describe "The shard.lock amber new writes, installed by Minecart" do
    %w[sqlite mysql].each do |database|
      it "installs a new #{database} app as written, and refuses it once it is one Grant release behind" do
        with_new_app(database) do |app, cache_path|
          lock_path = File.join(app, "shard.lock")
          File.read(lock_path).should eq(WebAppLocks.for(database))
          YAML.parse(WebAppLocks.for(database))["shards"].as_h.each_key do |shard_name|
            File.file?(File.join(app, "lib", shard_name.as_s, "shard.yml")).should be_true
          end

          earlier_lock = WebAppLocks.for(database).sub("#{AmberCLI::GrantRelease::VERSION}+git.commit.#{AmberCLI::GrantRelease::COMMIT}", "#{EARLIER_GRANT_VERSION}+git.commit.#{EARLIER_GRANT_COMMIT}")
          File.write(lock_path, earlier_lock)
          succeeded, output = run_minecart(app, cache_path, ["install", "--frozen", "--no-color"])

          succeeded.should be_false
          output.lines.last.should eq(GRANT_REFUSAL)
          File.read(lock_path).should eq(earlier_lock)

          next unless database == "sqlite"

          # A person who pins another Grant in shard.yml records it with a plain install.
          manifest_path = File.join(app, "shard.yml")
          File.write(lock_path, WebAppLocks::SHARED)
          File.write(manifest_path, File.read(manifest_path).sub(AmberCLI::GrantRelease::COMMIT, EARLIER_GRANT_COMMIT))
          succeeded, output = run_minecart(app, cache_path, ["install", "--frozen", "--no-color"])
          succeeded.should be_false
          output.lines.last.should eq(GRANT_REFUSAL)
          File.read(lock_path).should eq(WebAppLocks::SHARED)

          succeeded, _ = run_minecart(app, cache_path, ["install"])
          succeeded.should be_true
          YAML.parse(File.read(lock_path))["shards"]["grant"]["version"].as_s
            .should eq("#{EARLIER_GRANT_VERSION}+git.commit.#{EARLIER_GRANT_COMMIT}")
        end
      end
    end
  end
{% end %}
