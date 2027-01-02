require "./spec_helper"

describe "AmberCLI pinned releases" do
  describe ".list_of_pinned_releases_for" do
    it "pins Gemma in every web app and keeps the native lock independent" do
      AmberCLI::LIST_OF_PINNED_RELEASES.map(&.shard_name).should_not contain("gemma")
      %w[sqlite pg mysql].each do |database|
        release = AmberCLI.list_of_pinned_releases_for(database).find! { |entry| entry.shard_name == "gemma" }
        release.version.should eq("0.8.2")
        release.commit.should eq("2b79e810e86ada133f79cb689a9eac473e130f32")
        release.tree.should eq("5f60cb16c2983111e912b4fbfb86e2461045fa89")
        release.checksum.should eq("sha256-v2:38926cc074766e5ecfe99e3aa9bf1030c5dc3ef5e3e39ed60d36e95573e2591e")
      end
    end

    context "at the boundary: supported databases" do
      it "holds a SQLite or pg app to Amber, Grant, asset_pipeline, Beryl, Mica, db and Gemma" do
        ["sqlite", "pg"].each do |database|
          AmberCLI.list_of_pinned_releases_for(database).map(&.shard_name).should eq(["amber", "grant", "asset_pipeline", "beryl", "mica", "db", "gemma"])
        end
      end

      it "pins Grant to the same release in every database configuration" do
        %w[sqlite pg mysql].each do |database|
          grant = AmberCLI.list_of_pinned_releases_for(database).find! { |release| release.shard_name == "grant" }
          grant.version.should eq("0.32.6")
          grant.commit.should eq("2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2")
          grant.tree.should eq("8ddccce0bef79cff5b9ac6e200aa0b1e591777c6")
          grant.checksum.should eq("sha256-v2:c29116f168a3e5a4efda8b04d4a27988ac8d15a54de0cf37b5d622a33e706284")
        end
      end

      it "adds crystal-mysql for a MySQL app" do
        AmberCLI.list_of_pinned_releases_for("mysql").map(&.shard_name)
          .should eq(["amber", "grant", "asset_pipeline", "beryl", "mica", "db", "gemma", "mysql"])
      end
    end
    context "just past the boundary: unsupported database" do
      it "raises for a database amber new does not generate" do
        expect_raises(AmberCLI::UnknownDatabaseError, "No pinned releases for database 'oracle'") do
          AmberCLI.list_of_pinned_releases_for("oracle")
        end
      end
    end
  end

  # The CLI depends on every pinned release except Amber and Gemma, with Mica
  # through Grant, at the same release, and its own shard.lock records each
  # one by its git tree, which Minecart verified when it installed the CLI's
  # dependencies. A COMMIT or VERSION moved without its TREE (or the reverse)
  # fails here. crystal-mysql asks for Beryl by version, so the CLI does too,
  # and its lock records Beryl at its bare version.
  it "pins each release the CLI also depends on at the release and tree the CLI's shard.lock records" do
    cli_lock = File.read(File.join(__DIR__, "..", "shard.lock"))
    # Each release is held to its Git tree alone, so its own entry must record it.
    list_of_releases = AmberCLI.list_of_pinned_releases_for("mysql")
      .reject { |release| %w[amber gemma].includes?(release.shard_name) }
      .map { |release| release.for_the_lock.copy_with(checksum: "git-tree:#{release.tree}") }
    message_for = ->(lock : String) { AmberCLI::LockDecision.new(lock, list_of_releases, platform: :linux).perform.try(&.message) }
    message_for.call(cli_lock).should be_nil

    beryl = "git-tree:#{AmberCLI::BerylRelease::TREE}"
    mica = "git-tree:#{AmberCLI::MicaRelease::TREE}"
    swapped = cli_lock.gsub(/#{beryl}|#{mica}/) { |tree| tree == beryl ? mica : beryl }
    message_for.call(swapped).should eq("shard.lock does not record the Beryl checksum #{beryl}")

    tree_elsewhere = cli_lock.sub(mica, AmberCLI::MicaRelease::CHECKSUM) +
                     "\n  zebra:\n    git: https://github.com/example/zebra.git\n    version: 1.0.0\n    checksum: #{mica}\n"
    message_for.call(tree_elsewhere).should eq("shard.lock does not record the Mica checksum #{mica}")
  end

  it "records each release by a full commit, tree and sha256-v2 checksum" do
    AmberCLI.list_of_pinned_releases_for("mysql").each do |release|
      release.commit.should match(/\A[0-9a-f]{40}\z/)
      release.tree.should match(/\A[0-9a-f]{40}\z/)
      release.checksum.should match(/\Asha256-v2:[0-9a-f]{64}\z/)
    end
  end
end
