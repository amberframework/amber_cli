require "./spec_helper"

describe "AmberCLI pinned releases" do
  describe ".list_of_pinned_releases_for" do
    it "holds a SQLite or pg app to Amber, Grant, asset_pipeline, Beryl and Mica" do
      ["sqlite", "pg"].each do |database|
        AmberCLI.list_of_pinned_releases_for(database).map(&.shard_name).should eq(["amber", "grant", "asset_pipeline", "beryl", "mica"])
      end
    end

    it "pins Grant to the same release in every database configuration" do
      %w[sqlite pg mysql].each do |database|
        grant = AmberCLI.list_of_pinned_releases_for(database).find! { |release| release.shard_name == "grant" }
        grant.version.should eq("0.32.5")
        grant.commit.should eq("5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b")
        grant.tree.should eq("c2ec349f37a0cdb6bf83f4f5a3aabeb335c5a532")
        grant.checksum.should eq("sha256-v2:785fdd77cc8b05ba3171326f577379a5acaa6c8caf0d41ed0c28faa84918239b")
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

  # The CLI depends on every pinned release except Amber, with Mica
  # through Grant, at the same release, and its own shard.lock records each
  # one by its git tree, which Minecart verified when it installed the CLI's
  # dependencies. A COMMIT or VERSION moved without its TREE (or the reverse)
  # fails here. crystal-mysql asks for Beryl by version, so the CLI does too,
  # and its lock records Beryl at its bare version.
  it "pins each release the CLI also depends on at the release and tree the CLI's shard.lock records" do
    list_of_cli_lock_lines = File.read_lines(File.join(__DIR__, "..", "shard.lock"))
    AmberCLI.list_of_pinned_releases_for("mysql").reject { |release| release.shard_name == "amber" }.each do |release|
      entry_start = list_of_cli_lock_lines.index("  #{release.shard_name}:")
      fail "the CLI's shard.lock does not lock #{release.display_name}" unless entry_start

      entry_lines = list_of_cli_lock_lines[(entry_start + 1)..].take_while(&.starts_with?("    "))
      locks_the_release = entry_lines.includes?(release.version_line_with_commit) ||
                          entry_lines.includes?(release.version_line_without_commit)
      fail "the CLI's shard.lock locks #{release.display_name} at another release" unless locks_the_release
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
