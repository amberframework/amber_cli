module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.18"
    COMMIT  = "7e99952cc5c3643c0c40e947824df8856bb6ec1a"
    TREE    = "d048c5710b70a87d15e541ab4d9454f74eb95b67"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:60abb0e19283fd4c1d86257ceea0f0d35160c152ee9cf7a3ad97b78770266aec"
  end
end
