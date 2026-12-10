module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.21"
    COMMIT  = "19ee27724652306fc28453f621a4110aaa3c56d1"
    TREE    = "5692dd937e4f7fd0906fae08ab22f8b8af40cc1a"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:953a523467bd9427ef1cb2545c6d2cc60b2cb5ddb6e12cf8ea4585af7f3203d2"
  end
end
