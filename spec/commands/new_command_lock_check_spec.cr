require "spec"
require "../../src/version"
require "../../src/amber_cli/exceptions"
require "../../src/amber_cli/core/base_command"
require "../../src/amber_cli/commands/new_command"

# The Windows job runs this file as well, because `amber new` chooses what it
# compares in a lock when it is compiled. See `AmberCLI::PinnedRelease#matches?`.
describe AmberCLI::Commands::NewCommand do
  list_of_releases = AmberCLI.list_of_pinned_releases_for("mysql")
  list_of_shards_pinned_by_version = %w[beryl mica db]
  lock_problem = ->(lock : String) { AmberCLI::Commands::NewCommand.minecart_lock_problem(lock, "mysql") }

  # The lock that `minecart install` writes for a new MySQL app.
  lock = String.build do |text|
    text << "version: 2.0\nshards:\n"
    list_of_releases.each do |release|
      by_version = list_of_shards_pinned_by_version.includes?(release.shard_name)
      text << "  #{release.shard_name}:\n    git: https://github.com/example/#{release.shard_name}.git\n"
      text << (by_version ? release.version_line_without_commit : release.version_line_with_commit) << '\n'
      text << "    checksum: #{release.checksum}\n\n"
    end
  end

  it "accepts the lock of a new app" do
    lock_problem.call(lock).should be_nil
  end

  list_of_releases.each do |release|
    refusal = "Minecart locked #{release.display_name} at a revision other than v#{release.version} " \
              "(commit #{release.commit}, checksum #{release.checksum})"
    version = "  #{release.shard_name}:\n    git: https://github.com/example/#{release.shard_name}.git\n    version: #{release.version}"

    if list_of_shards_pinned_by_version.includes?(release.shard_name)
      it "refuses another version of #{release.display_name}" do
        lock_problem.call(lock.sub(version, version.sub(release.version, "9.9.9"))).should eq(refusal)
      end

      it "refuses another commit of #{release.display_name} when the lock records one" do
        lock_problem.call(lock.sub(version, "#{version}+git.commit.#{"0" * 40}")).should eq(refusal)
      end
    else
      it "refuses another commit of #{release.display_name}" do
        lock_problem.call(lock.sub(release.commit, "0" * 40)).should eq(refusal)
      end
    end

    it "compares the checksum value of #{release.display_name} on macOS and Linux only" do
      problem = lock_problem.call(lock.sub(release.checksum, "sha256-v2:#{"0" * 64}"))
      problem.should eq({{ flag?(:win32) }} ? nil : refusal)
    end
  end
end
