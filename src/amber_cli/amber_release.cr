module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.24"
    COMMIT  = "f8f542f406798c284e12acdf111b27d18887844a"
    TREE    = "ff7426cf73dc62d4cdcfd9b5b685b7a12c4c540b"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:5b5e3a25033e103788ab0fdb2f27704d4221248e705c904597b8d2cd1936c27e"
  end
end
