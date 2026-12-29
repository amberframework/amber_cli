require "digest/sha256"
require "../amber_cli_spec"
require "../support/built_amber_program"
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
  # The checksum Minecart 2025.11.25.8 works out for the pinned Mica, its own way.
  # After a Mica release, take it from the "Got:" line that this example prints.
  private OLDER_MICA_CHECKSUM = "sha256:2adbfd31caf47aed60905a0542c82a333dc67110b026d1392856ef41e317c0f6"

  # What Minecart 2025.11.25.8 prints during `amber new`: Mica is the first shard
  # it installs, and the checksum the lock records never matches its own.
  private OLDER_MINECART_REFUSAL = <<-TEXT
    E: Checksum verification failed for mica.
      Expected: #{AmberCLI::MicaRelease::CHECKSUM}
      Got:      #{OLDER_MICA_CHECKSUM}
    TEXT

  # Runs *program* and expects it to succeed.
  private def run_step(program : String, list_of_arguments : Array(String), folder : String) : Nil
    output = IO::Memory.new
    status = Process.run(program, list_of_arguments, chdir: folder, output: output, error: output)
    raise "#{program} #{list_of_arguments.join(' ')} failed:\n#{output}" unless status.success?
  end

  # Puts the published Minecart *version* into *tools* once its archive has the
  # SHA-256 *archive_digest*.
  private def download_minecart(version : String, archive_digest : String, tools : String) : Nil
    archive_path = File.join(tools, "minecart.tar.gz")
    address = "https://github.com/crimson-knight/shards/releases/download/v#{version}/minecart-linux-x86_64.tar.gz"
    run_step("curl", ["-fsSL", "--retry", "3", "-o", archive_path, address], tools)
    Digest::SHA256.new.file(archive_path).hexfinal.should eq(archive_digest)
    run_step("tar", ["-xzf", archive_path, "-C", tools, "minecart"], tools)
  end

  # Builds Minecart in *tools* from the source *commit*. Git checks the commit
  # against its name, which is the hash of all it holds.
  private def build_minecart(commit : String, tools : String) : Nil
    run_step("git", ["init", "-q"], tools)
    run_step("git", ["fetch", "-q", "--depth=1", "https://github.com/crimson-knight/shards.git", commit], tools)
    run_step("git", ["checkout", "-q", "--detach", commit], tools)
    run_step("crystal-alpha", ["build", "-Duse_pcre2", "src/shards.cr", "-o", "minecart"], tools)
  end

  # Runs `amber new` for a SQLite app with an empty cache and the Minecart
  # *version* that the block puts into the folder it gets. Returns the exit code,
  # everything printed, and the app's files by name, or nil for a missing one.
  private def new_app_with_minecart(version : String, & : String ->) : {Int32, String, Hash(String, String?)}
    SpecHelper.within_temp_directory do |temp_dir|
      tools = File.join(temp_dir, "tools")
      Dir.mkdir(tools)
      yield tools

      version_line = IO::Memory.new
      Process.run(File.join(tools, "minecart"), ["--version"], output: version_line)
      version_line.to_s.should start_with("Minecart #{version} ")

      exit_code, printed = BuiltAmberProgram.run(["new", "locked_app", "--type=web", "--skip-agent-setup"],
        {"PATH" => "#{tools}:#{ENV["PATH"]}", "SHARDS_CACHE_PATH" => File.join(temp_dir, "cache")})
      app_files = {} of String => String?
      ["shard.lock", "shard.yml", ".claude/CLAUDE.md"].each do |file_name|
        file_path = File.join(temp_dir, "locked_app", file_name)
        app_files[file_name] = File.exists?(file_path) ? File.read(file_path) : nil
      end
      return {exit_code, printed, app_files}
    end
    raise "the folder for the app was not made"
  end

  describe "The shard.lock amber new writes, installed by another Minecart release" do
    # The oldest release that amber new accepts was published as source only.
    it "is installed as written by 2025.11.25.9, built from its source" do
      exit_code, printed, app_files = new_app_with_minecart("2025.11.25.9") do |tools|
        build_minecart("ec4ec4d4434a92308f99de11ac907fc8a21e7a79", tools)
      end

      {exit_code, printed.includes?("Checksum verification failed")}.should eq({0, false})
      app_files["shard.lock"].should eq(WebAppLocks::SHARED)
      app_files[".claude/CLAUDE.md"].should_not be_nil
    end

    it "is installed as written by 2025.11.25.11, the oldest accepted one published as a program" do
      exit_code, _, app_files = new_app_with_minecart("2025.11.25.11") do |tools|
        download_minecart("2025.11.25.11", "bc35bb9cc4aef720d9eef1971eaf5b601fdaf0b0838ae5ef9cad29edc68f3e89", tools)
      end

      exit_code.should eq(0)
      app_files["shard.lock"].should eq(WebAppLocks::SHARED)
      app_files[".claude/CLAUDE.md"].should_not be_nil
    end

    it "stops amber new with 2025.11.25.8, which hashes a checkout another way, and keeps the project files" do
      exit_code, printed, app_files = new_app_with_minecart("2025.11.25.8") do |tools|
        download_minecart("2025.11.25.8", "60e01c2c0839b158eab3450a7c952cf66658c0dff97e30df63ae1f3bad12882d", tools)
      end

      exit_code.should eq(1)
      printed.should contain(OLDER_MINECART_REFUSAL)
      printed.should contain("Minecart install --frozen failed; the project files were kept.")
      app_files["shard.lock"].should eq(WebAppLocks::SHARED)
      app_files["shard.yml"].to_s.should contain("commit: #{AmberCLI::AmberRelease::COMMIT}")
      app_files[".claude/CLAUDE.md"].should be_nil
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
