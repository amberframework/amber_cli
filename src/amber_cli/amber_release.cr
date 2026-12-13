module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.22"
    COMMIT  = "2947357b8482715459e4fa9b2889c2cd3bc5171a"
    TREE    = "9b86581d6bfbf96625570ab46fcda86f8a46c652"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:413d9fe43c089eb340393db2bdf4ffa31322aeca4bbc6d8d1809ff6c63916a1e"
  end
end
