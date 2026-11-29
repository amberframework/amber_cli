module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.17"
    COMMIT  = "500af63dc8b3b30d796b8564653b04b6181be813"
    TREE    = "5dad72e6f8486ffb72e4268cd23b73ec7a621269"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:dad3f9d866f61dce2730da48897fcd16589edf30bf7c70e1810b57db9fa60e3a"
  end
end
