module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.23"
    COMMIT  = "b37647a91a07579e1511824c72e21ab250b0aded"
    TREE    = "e1a48a0464eb74f767c5a117be82409ceaa243ef"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:2e68a54f6ea1c5f19c04f82d2cf22ba333ac4a92435cc73cfbf3d9a6930fd3b7"
  end
end
