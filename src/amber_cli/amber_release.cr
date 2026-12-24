module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.25"
    COMMIT  = "2ed73c3edef6b22f0e4c5fabeaa21948f5f79c48"
    TREE    = "c5e5d98c59c0d4075a103a41ff029c3f8e754e6f"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:219cd0291af16be935179c02df212d33385abf215cb52f8fc3f20e228e543a54"
  end
end
