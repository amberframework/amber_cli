require "../amber_cli_spec"
require "../support/stopping_new_command"
require "../support/web_app_locks"

private GRANT_COMMIT = "5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b" # v0.32.5
# The Grant release before the pinned one, v0.32.4.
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

{% unless flag?(:win32) %}
  describe "The shard.lock amber new writes, installed by Minecart" do
    %w[sqlite mysql].each do |database|
      it "installs a new #{database} app from an empty cache and leaves the lock as written" do
        with_new_app(database) do |app, _|
          File.read(File.join(app, "shard.lock")).should eq(WebAppLocks.for(database))
          YAML.parse(WebAppLocks.for(database))["shards"].as_h.each_key do |shard_name|
            File.file?(File.join(app, "lib", shard_name.as_s, "shard.yml")).should be_true
          end
        end
      end

      it "refuses a #{database} lock that is one Grant release behind shard.yml, and names Grant" do
        with_new_app(database) do |app, cache_path|
          lock_path = File.join(app, "shard.lock")
          earlier_lock = WebAppLocks.for(database).sub("0.32.5+git.commit.#{GRANT_COMMIT}", "#{EARLIER_GRANT_VERSION}+git.commit.#{EARLIER_GRANT_COMMIT}")
          File.write(lock_path, earlier_lock)

          succeeded, output = run_minecart(app, cache_path, ["install", "--frozen", "--no-color"])

          succeeded.should be_false
          output.should contain("grant")
          File.read(lock_path).should eq(earlier_lock)
        end
      end
    end

    it "refuses a changed shard.yml with --frozen, and records the change with a plain install" do
      with_new_app("sqlite") do |app, cache_path|
        manifest_path = File.join(app, "shard.yml")
        lock_path = File.join(app, "shard.lock")
        File.write(manifest_path, File.read(manifest_path).sub(GRANT_COMMIT, EARLIER_GRANT_COMMIT))

        succeeded, output = run_minecart(app, cache_path, ["install", "--frozen", "--no-color"])
        succeeded.should be_false
        output.should contain("grant")
        File.read(lock_path).should eq(WebAppLocks::SHARED)

        succeeded, _ = run_minecart(app, cache_path, ["install"])
        succeeded.should be_true
        YAML.parse(File.read(lock_path))["shards"]["grant"]["version"].as_s
          .should eq("#{EARLIER_GRANT_VERSION}+git.commit.#{EARLIER_GRANT_COMMIT}")
      end
    end
  end
{% end %}
