module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.19"
    COMMIT  = "c8c3b816c574ae718b7245c3c87d1e020b795daa"
    TREE    = "5d2cd16c654f05bc27d3003d4089032ffd74b86f"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:c7c0caccdbf738626613efeb983ef2856bfad47666e3817c3befec476432784a"
  end
end
