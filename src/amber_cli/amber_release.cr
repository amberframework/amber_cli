module AmberCLI
  # The Amber release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, and the checksums Minecart must record for
  # it. A release of Amber CLI that moves to a new Amber release changes all of
  # them together.
  module AmberRelease
    VERSION = "2.0.0-beta.20"
    COMMIT  = "2ed335cb3b7eb8c482d367784f95821f6a1bb150"
    TREE    = "2456f786963febb7b5da1b6c2cd7256772d35949"
    # What Minecart 2025.11.25.9 and newer record for this tree in `shard.lock`.
    CHECKSUM = "sha256-v2:103c14923a1613647cb5c2d57b9a2e5014924e025df04596c71be498e379a1ac"
  end
end
