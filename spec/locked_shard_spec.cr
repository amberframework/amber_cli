require "./spec_helper"

private LOCKED_ALPHA = AmberCLI::LockedShard.new("alpha", "https://github.com/example/alpha.git", "1.2.3+git.commit.#{"a" * 40}", "sha256-v2:#{"1" * 64}")
private LOCKED_BETA  = AmberCLI::LockedShard.new("beta", "https://github.com/example/beta.git", "0.4.0", "sha256-v2:#{"2" * 64}")

private ALPHA_ENTRY = "  alpha:\n    git: https://github.com/example/alpha.git\n    version: 1.2.3+git.commit.#{"a" * 40}\n    checksum: sha256-v2:#{"1" * 64}\n\n"
private BETA_ENTRY  = "  beta:\n    git: https://github.com/example/beta.git\n    version: 0.4.0\n    checksum: sha256-v2:#{"2" * 64}\n\n"

describe AmberCLI do
  describe ".shard_lock_content" do
    it "writes the entries by name, each followed by a blank line, as Minecart does" do
      list_of_locked_shards = [LOCKED_BETA, LOCKED_ALPHA]

      AmberCLI.shard_lock_content(list_of_locked_shards).should eq("version: 2.0\nshards:\n#{ALPHA_ENTRY}#{BETA_ENTRY}")
      list_of_locked_shards.should eq([LOCKED_BETA, LOCKED_ALPHA])
    end

    context "at the boundary: one locked shard" do
      it "writes its one entry" do
        AmberCLI.shard_lock_content([LOCKED_BETA]).should eq("version: 2.0\nshards:\n#{BETA_ENTRY}")
      end
    end

    context "just past the boundary: no locked shard" do
      it "raises, since such a lock would hold an app to nothing" do
        error = expect_raises(AmberCLI::EmptyShardLockError) do
          AmberCLI.shard_lock_content([] of AmberCLI::LockedShard)
        end
        error.message.should eq("A shard.lock needs at least one locked shard")
      end
    end
  end
end
