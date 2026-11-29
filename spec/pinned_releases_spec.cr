require "./spec_helper"

describe "AmberCLI pinned releases" do
  describe ".list_of_pinned_releases_for" do
    it "holds a SQLite or pg app to Amber, Grant and asset_pipeline" do
      ["sqlite", "pg"].each do |database|
        AmberCLI.list_of_pinned_releases_for(database).map(&.shard_name).should eq(["amber", "grant", "asset_pipeline"])
      end
    end

    it "raises for a database amber new does not generate" do
      expect_raises(AmberCLI::UnknownDatabaseError, "No pinned releases for database 'oracle'") do
        AmberCLI.list_of_pinned_releases_for("oracle")
      end
    end

    it "adds crystal-mysql and Beryl for a MySQL app" do
      AmberCLI.list_of_pinned_releases_for("mysql").map(&.shard_name)
        .should eq(["amber", "grant", "asset_pipeline", "mysql", "beryl"])
    end
  end

  # The CLI depends on every pinned release except Amber, at the same commit,
  # and its own shard.lock records each one by its git tree, which Minecart
  # verified when it installed the CLI's dependencies. A COMMIT moved without
  # its TREE (or the reverse) fails here.
  it "pins each release the CLI also depends on at the commit and tree the CLI's shard.lock records" do
    list_of_cli_lock_lines = File.read_lines(File.join(__DIR__, "..", "shard.lock"))
    AmberCLI.list_of_pinned_releases_for("mysql").reject { |release| release.shard_name == "amber" }.each do |release|
      entry_start = list_of_cli_lock_lines.index("  #{release.shard_name}:")
      fail "the CLI's shard.lock does not lock #{release.display_name}" unless entry_start

      entry_lines = list_of_cli_lock_lines[(entry_start + 1)..].take_while(&.starts_with?("    "))
      entry_lines.should contain("    version: #{release.version}+git.commit.#{release.commit}")
      entry_lines.should contain("    checksum: git-tree:#{release.tree}")
    end
  end

  it "records each release by a full commit, tree and sha256-v2 checksum" do
    AmberCLI.list_of_pinned_releases_for("mysql").each do |release|
      release.commit.should match(/\A[0-9a-f]{40}\z/)
      release.tree.should match(/\A[0-9a-f]{40}\z/)
      release.checksum.should match(/\Asha256-v2:[0-9a-f]{64}\z/)
    end
  end
end
