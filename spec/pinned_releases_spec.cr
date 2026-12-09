require "./spec_helper"

# The CLI's own shard.lock, read the way Minecart wrote it.
module CLILockFile
  # Raised when the CLI's shard.lock lacks an entry or its version.
  class MissingEntryError < Exception
  end

  # The shards the CLI may lock at newer releases than the ones apps pin.
  # Amber 2.0.0-beta.20 requires Mica 0.10.2 exactly, so apps stay on Grant
  # 0.31.1 and Mica 0.10.2, while the CLI moves to Grant 0.31.2 and Mica
  # 0.10.3. Mica 0.10.3 builds its CRC32 tables without the
  # CRC32 instructions, so the Homebrew bottle runs on an Armv8.0 core.
  LIST_OF_SHARDS_THE_CLI_MAY_LOCK_AHEAD = ["grant", "mica"]

  def self.entry_lines(shard_name : String, display_name : String) : Array(String)
    list_of_cli_lock_lines = File.read_lines(File.join(__DIR__, "..", "shard.lock"))
    entry_start = list_of_cli_lock_lines.index("  #{shard_name}:")
    raise MissingEntryError.new("the CLI's shard.lock does not lock #{display_name}") unless entry_start

    list_of_cli_lock_lines[(entry_start + 1)..].take_while(&.starts_with?("    "))
  end

  def self.locked_version(shard_name : String) : SemanticVersion
    version_line = entry_lines(shard_name, shard_name).find(&.starts_with?("    version: "))
    raise MissingEntryError.new("the CLI's shard.lock has no version for #{shard_name}") unless version_line

    SemanticVersion.parse(version_line.lchop("    version: ").split("+").first)
  end
end

describe "AmberCLI pinned releases" do
  describe ".list_of_pinned_releases_for" do
    it "holds a SQLite or pg app to Amber, Grant, asset_pipeline, Beryl and Mica" do
      ["sqlite", "pg"].each do |database|
        AmberCLI.list_of_pinned_releases_for(database).map(&.shard_name).should eq(["amber", "grant", "asset_pipeline", "beryl", "mica"])
      end
    end

    it "raises for a database amber new does not generate" do
      expect_raises(AmberCLI::UnknownDatabaseError, "No pinned releases for database 'oracle'") do
        AmberCLI.list_of_pinned_releases_for("oracle")
      end
    end

    it "adds crystal-mysql for a MySQL app" do
      AmberCLI.list_of_pinned_releases_for("mysql").map(&.shard_name)
        .should eq(["amber", "grant", "asset_pipeline", "beryl", "mica", "mysql"])
    end
  end

  # The CLI depends on every pinned release except Amber, and its own
  # shard.lock records each one by its git tree, which Minecart verified when
  # it installed the CLI's dependencies. crystal-mysql asks for Beryl by
  # version, so the CLI does too, and its lock records Beryl at its bare
  # version.
  it "pins each release the CLI also depends on at the release and tree the CLI's shard.lock records" do
    AmberCLI.list_of_pinned_releases_for("mysql").each do |release|
      next if release.shard_name == "amber" || CLILockFile::LIST_OF_SHARDS_THE_CLI_MAY_LOCK_AHEAD.includes?(release.shard_name)

      entry_lines = CLILockFile.entry_lines(release.shard_name, release.display_name)
      locks_the_release = entry_lines.includes?(release.version_line_with_commit) ||
                          entry_lines.includes?(release.version_line_without_commit)
      fail "the CLI's shard.lock locks #{release.display_name} at another release" unless locks_the_release
      entry_lines.should contain("    checksum: git-tree:#{release.tree}")
    end
  end

  it "locks Grant and Mica in the CLI at or above the releases apps pin" do
    AmberCLI.list_of_pinned_releases_for("pg").select { |release| CLILockFile::LIST_OF_SHARDS_THE_CLI_MAY_LOCK_AHEAD.includes?(release.shard_name) }.each do |release|
      (CLILockFile.locked_version(release.shard_name) >= SemanticVersion.parse(release.version)).should be_true
    end
  end

  it "locks Mica 0.10.3 or newer in the CLI, so the bottle runs on an Armv8.0 core" do
    (CLILockFile.locked_version("mica") >= SemanticVersion.parse("0.10.3")).should be_true
  end

  it "records each release by a full commit, tree and sha256-v2 checksum" do
    AmberCLI.list_of_pinned_releases_for("mysql").each do |release|
      release.commit.should match(/\A[0-9a-f]{40}\z/)
      release.tree.should match(/\A[0-9a-f]{40}\z/)
      release.checksum.should match(/\Asha256-v2:[0-9a-f]{64}\z/)
    end
  end
end
