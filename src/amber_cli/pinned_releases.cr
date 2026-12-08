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

  # The Grant release that `amber new` pins (tag `v0.31.1`).
  module GrantRelease
    VERSION  = "0.31.1"
    COMMIT   = "702e1c5b59ae18a11d4d0a853c274eab8baa758c"
    TREE     = "d8342ec91961027c82d1a5f089b5ebf9533a6d01"
    CHECKSUM = "sha256-v2:99e965561a434027c1ab9b7d4847d450b36bcb6d677bf16ad7f7997828b69a5f"
  end

  # The asset_pipeline release that `amber new` pins (tag `v0.41.0`).
  module AssetPipelineRelease
    VERSION  = "0.41.0"
    COMMIT   = "29afae38c14f82c61084dbf88cd0f2b8db169afd"
    TREE     = "2fc15dbe66266765f8a4c6a4b0dd4a4c1cf75d62"
    CHECKSUM = "sha256-v2:ebb059b9c5878f9368afb36a0936c592e3179a4ce96415726b91065beb1b29d0"
  end

  # The crystal-mysql release `amber new -d mysql` pins (0.21.1, on Beryl
  # 0.2.10); Grant ships its own PostgreSQL and SQLite drivers.
  module CrystalMysqlRelease
    VERSION  = "0.21.1"
    COMMIT   = "a7f8bf8ca865783a8a8faa7c207ab5a13a2d09ee"
    TREE     = "437096c9f9328271ab1a1f6046fa97c66e0f6140"
    CHECKSUM = "sha256-v2:4179737803b56492a8416b1d890eee308929e38895ccbbae83b41e43d2c66e6d"
  end

  # The Beryl release Amber depends on (tag `v0.2.10`), and crystal-mysql with
  # it, so every generated app's lock records it.
  module BerylRelease
    VERSION  = "0.2.10"
    COMMIT   = "9a21a4b6ec97c81e07bc89ec1089742b19578eb5"
    TREE     = "95187b723dab7cd67823a5ddb38dd6919933370c"
    CHECKSUM = "sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad"
  end

  # The Mica release Amber depends on (tag `v0.10.2`), so every generated
  # app's lock records it.
  module MicaRelease
    VERSION  = "0.10.2"
    COMMIT   = "7c8c23aa75060b5c88e17ac24a225475422b5d08"
    TREE     = "73974fb54f637ef3afae9a8a3b15bb782f397ea4"
    CHECKSUM = "sha256-v2:113e9cc6ea0b29fd2ac1b394c863858b596824319ddb5016416548a1868373f9"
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
