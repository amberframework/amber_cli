require "./amber_release"

module AmberCLI
  # One shard release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, with the checksums Minecart must record for
  # it: `checksum` from Minecart 2025.11.25.9 and newer, and `git-tree:<tree>`
  # from an older Minecart.
  record PinnedRelease,
    shard_name : String,
    display_name : String,
    version : String,
    commit : String,
    tree : String,
    checksum : String do
    # The `version:` line Minecart writes when a dependency pins this release
    # by commit, as `amber new` does for the shards it lists itself.
    def version_line_with_commit : String
      "    version: #{version}+git.commit.#{commit}"
    end

    # The `version:` line Minecart writes when every dependency asks for this
    # release by version only, as Amber and crystal-mysql ask for Beryl and
    # Amber asks for Mica. The line names no commit, so only the checksum
    # holds the entry to this release.
    def version_line_without_commit : String
      "    version: #{version}"
    end
  end

  # The Grant release that `amber new` pins (tag `v0.32.1`).
  module GrantRelease
    VERSION  = "0.32.1"
    COMMIT   = "e21c0f83aceda9734ce3b99479f42d94ca881454"
    TREE     = "23fc712bdb1478e0829fc71794cad1623d6362e4"
    CHECKSUM = "sha256-v2:d23e6fb1514ab3637ca0230b2cf652b2388fddc91b179e8620c6e74b2760637d"
  end

  # The asset_pipeline release that `amber new` pins (tag `v0.44.2`).
  module AssetPipelineRelease
    VERSION  = "0.44.2"
    COMMIT   = "40e1f534c3dbc9eb98d4afc86b6e839d5513b8ea"
    TREE     = "85ac6ff2dca9e3bf757cc10542a6265603dc955e"
    CHECKSUM = "sha256-v2:981f05dec2fc76ac4c7b7d5270c34d13d2cfbe13d19319c2ed7dbadc5913f16f"
  end

  # The crystal-mysql release `amber new -d mysql` pins (0.22.0, on Beryl
  # 0.2.10); Grant ships its own PostgreSQL and SQLite drivers.
  module CrystalMysqlRelease
    VERSION  = "0.22.0"
    COMMIT   = "ab5128bfe473618e9c86d6303fbf486d61430e8a"
    TREE     = "dbf6d7d5897af44652f4454627861e87ff94d596"
    CHECKSUM = "sha256-v2:c539936370710e91293f99442be2e5f0f8ed9370c4a998de683de0e44d20d35b"
  end

  # The Beryl release Amber depends on (tag `v0.2.10`), and crystal-mysql with
  # it, so every generated app's lock records it.
  module BerylRelease
    VERSION  = "0.2.10"
    COMMIT   = "9a21a4b6ec97c81e07bc89ec1089742b19578eb5"
    TREE     = "95187b723dab7cd67823a5ddb38dd6919933370c"
    CHECKSUM = "sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad"
  end

  # The Mica release Amber depends on (tag `v0.10.6`), so every generated
  # app's lock records it.
  module MicaRelease
    VERSION  = "0.10.6"
    COMMIT   = "6ca707ab9a78413087b37b6c9863f72c37ccea9c"
    TREE     = "22bacb5f899d9ba095c6fdd5f0a56bec6594ba7c"
    CHECKSUM = "sha256-v2:a4d4122ca665db1ee2a15699b2aba8134ac1e8b1e15720e0940b8bbb81d4e58d"
  end

  # The Boehm GC release a generated native app builds for iOS, and the
  # sha256 of its tarball as Homebrew's bdw-gc formula records it. The build
  # script deletes a download that hashes differently and stops.
  module BoehmGcRelease
    VERSION = "8.2.12"
    SHA256  = "42e5194ad06ab6ffb806c83eb99c03462b495d979cda782f3c72c08af833cd4e"
  end

  # The releases every generated application's `shard.lock` must record
  # exactly, whatever its database: Amber, Grant, asset_pipeline, and the
  # Beryl and Mica that Amber depends on. Each entry is checked for its
  # `version:` line and its checksum, `sha256-v2:` from Minecart 2025.11.25.9
  # and newer or `git-tree:<tree>` from an older Minecart. Grant carries its
  # own PostgreSQL and SQLite drivers, so a `pg` or `sqlite` app locks no
  # other pinned shard. A MySQL app adds `LIST_OF_MYSQL_PINNED_RELEASES`;
  # `list_of_pinned_releases_for` joins them for the chosen database.
  LIST_OF_PINNED_RELEASES = [
    PinnedRelease.new("amber", "Amber", AmberRelease::VERSION, AmberRelease::COMMIT, AmberRelease::TREE, AmberRelease::CHECKSUM),
    PinnedRelease.new("grant", "Grant", GrantRelease::VERSION, GrantRelease::COMMIT, GrantRelease::TREE, GrantRelease::CHECKSUM),
    PinnedRelease.new("asset_pipeline", "asset_pipeline", AssetPipelineRelease::VERSION, AssetPipelineRelease::COMMIT, AssetPipelineRelease::TREE, AssetPipelineRelease::CHECKSUM),
    PinnedRelease.new("beryl", "Beryl", BerylRelease::VERSION, BerylRelease::COMMIT, BerylRelease::TREE, BerylRelease::CHECKSUM),
    PinnedRelease.new("mica", "Mica", MicaRelease::VERSION, MicaRelease::COMMIT, MicaRelease::TREE, MicaRelease::CHECKSUM),
  ]

  # The release a MySQL application's `shard.lock` records on top of
  # `LIST_OF_PINNED_RELEASES`: crystal-mysql, which `amber new -d mysql` pins.
  # A native app's lock is held to it whenever it carries an entry for it.
  LIST_OF_MYSQL_PINNED_RELEASES = [
    PinnedRelease.new("mysql", "crystal-mysql", CrystalMysqlRelease::VERSION, CrystalMysqlRelease::COMMIT, CrystalMysqlRelease::TREE, CrystalMysqlRelease::CHECKSUM),
  ]

  # Raised when a pinned-release list is asked for a database `amber new` does
  # not generate.
  class UnknownDatabaseError < Exception
  end

  # Every pinned release the `shard.lock` of an application generated for
  # `database` (`pg`, `mysql` or `sqlite`) must record exactly. Raises
  # `UnknownDatabaseError` for any other database.
  def self.list_of_pinned_releases_for(database : String) : Array(PinnedRelease)
    case database
    when "mysql"        then LIST_OF_PINNED_RELEASES + LIST_OF_MYSQL_PINNED_RELEASES
    when "pg", "sqlite" then LIST_OF_PINNED_RELEASES
    else
      raise UnknownDatabaseError.new("No pinned releases for database '#{database}' (expected pg, mysql or sqlite)")
    end
  end
end
