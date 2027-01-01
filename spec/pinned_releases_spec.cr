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

  describe "Each entry needs one well-formed checksum. Only macOS and Linux compare its value" do
    AmberCLI.list_of_pinned_releases_for("mysql").each do |release|
      version = release.version_line_without_commit
      checksum = "    checksum: #{release.checksum}"
      if %w[beryl mica db].includes?(release.shard_name)
        it "accepts #{release.display_name} by version alone on Windows" do
          release.matches?([version, checksum], windows: true).should be_true
        end
      else
        it "requires the commit for #{release.display_name} and refuses a bare version on Windows" do
          release.matches?([version, checksum], windows: true).should be_false
        end
      end

      it "refuses a wrong commit for #{release.display_name} on Windows" do
        release.matches?(["#{version}+git.commit.#{"0" * 40}", checksum], windows: true).should be_false
      end
    end
  end

  it "checks every recorded commit on all platforms and compares checksums on macOS and Linux" do
    consumers = %w[pg sqlite mysql].map { |database| {database, AmberCLI.list_of_pinned_releases_for(database)} }
    consumers << {"native", AmberCLI::LIST_OF_PINNED_RELEASES + AmberCLI::LIST_OF_MYSQL_PINNED_RELEASES}
    change_digit = ->(text : String) { text[0...-1] + (text.ends_with?('0') ? "1" : "0") }
    consumers.each do |consumer, releases|
      releases.each do |release|
        version = "    version: #{release.version}"
        pinned = "#{version}+git.commit.#{release.commit}"
        checksum = "    checksum: #{release.checksum}"
        by_version = %w[beryl mica db].includes?(release.shard_name)
        {"macOS", "Linux", "Windows"}.each do |system|
          windows = system == "Windows"
          {
            {"exact commit", pinned, checksum, true},
            {"bare version", version, checksum, by_version},
            {"other version", pinned.sub(release.version, "9.9.9"), checksum, false},
            {"other commit", change_digit.call(pinned), checksum, false},
            {"other checksum", pinned, change_digit.call(checksum), windows},
            {"bare with other checksum", version, change_digit.call(checksum), windows && by_version},
            {"legacy tree", pinned, "    checksum: git-tree:#{release.tree}", true},
          }.each do |rule, line, digest, expected|
            release.matches?([line, digest], windows: windows).should eq(expected), "#{consumer} #{system} #{release.shard_name}: #{rule}"
          end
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
    list_of_cli_lock_lines = File.read_lines(File.join(__DIR__, "..", "shard.lock"))
    AmberCLI.list_of_pinned_releases_for("mysql").reject { |release| %w[amber gemma].includes?(release.shard_name) }.each do |release|
      entry_start = list_of_cli_lock_lines.index("  #{release.shard_name}:")
      fail "the CLI's shard.lock does not lock #{release.display_name}" unless entry_start

      entry_lines = list_of_cli_lock_lines[(entry_start + 1)..].take_while(&.starts_with?("    "))
      locks_the_release = release.matches?(entry_lines, windows: false)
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
