module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.26.1"
    COMMIT  = "8a9f1022daa0e9817807888008afb89eb82d6b3b"
    TREE    = "705bba84b33aa15341a513325312c74f858cafa6"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:e2cbf4423ed530ca82c39fa9708dde60dc2053e907d6e24bffd450c1c904f758"
  end
end
