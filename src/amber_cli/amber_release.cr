module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.17"
    COMMIT  = "25465d2fe1f171da9d18811779916843baac7cc8"
    TREE    = "d1f36fe18958f3484f32b19eac64457a6bf9a524"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:512bf8ac0929cbde7c2fde544f546b6bdcd19d53241e5cf03d689fdae5cc6d69"
  end
end
