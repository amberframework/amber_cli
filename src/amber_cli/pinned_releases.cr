require "./amber_release"
require "./locked_shard"

module AmberCLI
  # One shard release that `amber new` writes into a new application's
  # `shard.yml`, pinned by commit, with the checksums Minecart must record for
  # it: `checksum` from Minecart 2025.11.25.9 and newer, and `git-tree:<tree>`
  # from an older Minecart. `is_locked_with_commit` is true for a shard the
  # application pins by commit, and false for one that arrives through another
  # shard, which asks for it by version only.
  record PinnedRelease,
    shard_name : String,
    display_name : String,
    version : String,
    commit : String,
    tree : String,
    checksum : String,
    repository_address : String,
    is_locked_with_commit : Bool do
    # The entry a new application's `shard.lock` holds for this release.
    def locked_shard : LockedShard
      locked_version = is_locked_with_commit ? "#{version}+git.commit.#{commit}" : version
      LockedShard.new(shard_name, repository_address, locked_version, checksum)
    end

    # The `version:` line Minecart writes when a dependency pins this release
    # by commit, as `amber new` does for the shards it lists itself.
    def version_line_with_commit : String
      "    version: #{version}+git.commit.#{commit}"
    end

    # The `version:` line Minecart writes when every dependency asks for this
    # release by version only, as Amber and crystal-mysql ask for Beryl, Amber
    # for Mica, and Grant for crystal-db. The line names no commit, so only the
    # checksum holds the entry to this release.
    def version_line_without_commit : String
      "    version: #{version}"
    end
  end

  # The Grant release that `amber new` pins (tag `v0.32.5`).
  module GrantRelease
    VERSION  = "0.32.5"
    COMMIT   = "5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b"
    TREE     = "c2ec349f37a0cdb6bf83f4f5a3aabeb335c5a532"
    CHECKSUM = "sha256-v2:785fdd77cc8b05ba3171326f577379a5acaa6c8caf0d41ed0c28faa84918239b"
  end

  # The asset_pipeline release that `amber new` pins (tag `v0.44.3`).
  module AssetPipelineRelease
    VERSION  = "0.44.3"
    COMMIT   = "8cf6749bfc6df133d0fcc646a37216141e97906d"
    TREE     = "54a57793cb3724e0a3ce2973a28251ccdd824582"
    CHECKSUM = "sha256-v2:b1a8a42f52a0c13ab4dc0b2818be37726a70c1273221f900a851e2c0b121ca0a"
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

  # The crystal-db release Grant depends on (tag `v0.15.0`), and crystal-mysql
  # with it, so every generated app's lock records it.
  module CrystalDbRelease
    VERSION  = "0.15.0"
    COMMIT   = "ec7b045b3e2cf5962c029bf676f238f812f40872"
    TREE     = "947ce919a48fc8faa01d10a6e1fadfffd6dde369"
    CHECKSUM = "sha256-v2:e7bed32e11b4d05384a5f2795808ac86682594a390c3c7b5a12d7e961f7b07f8"
  end

  # The Boehm GC release a generated native app builds for iOS, and the
  # sha256 of its tarball as Homebrew's bdw-gc formula records it. The build
  # script deletes a download that hashes differently and stops.
  module BoehmGcRelease
    VERSION = "8.2.12"
    SHA256  = "42e5194ad06ab6ffb806c83eb99c03462b495d979cda782f3c72c08af833cd4e"
  end

  # The releases every generated application's `shard.lock` must record
  # exactly, whatever its database: Amber, Grant, asset_pipeline, the Beryl and
  # Mica that Amber depends on, and the crystal-db that Grant depends on.
  # `amber new` writes a web app's lock from this list. After the install, each
  # entry is checked for its `version:` line and its checksum, `sha256-v2:`
  # from Minecart 2025.11.25.9 and newer or `git-tree:<tree>` from an older
  # Minecart. Grant carries its own PostgreSQL and SQLite drivers, so a `pg` or
  # `sqlite` app locks no other shard. A MySQL app adds `LIST_OF_MYSQL_PINNED_RELEASES`;
  # `list_of_pinned_releases_for` joins them for the chosen database.
  LIST_OF_PINNED_RELEASES = [
    PinnedRelease.new("amber", "Amber", AmberRelease::VERSION, AmberRelease::COMMIT, AmberRelease::TREE, AmberRelease::CHECKSUM,
      "https://github.com/amberframework/amber.git", is_locked_with_commit: true),
    PinnedRelease.new("grant", "Grant", GrantRelease::VERSION, GrantRelease::COMMIT, GrantRelease::TREE, GrantRelease::CHECKSUM,
      "https://github.com/crimson-knight/grant.git", is_locked_with_commit: true),
    PinnedRelease.new("asset_pipeline", "asset_pipeline", AssetPipelineRelease::VERSION, AssetPipelineRelease::COMMIT, AssetPipelineRelease::TREE, AssetPipelineRelease::CHECKSUM,
      "https://github.com/amberframework/asset_pipeline.git", is_locked_with_commit: true),
    PinnedRelease.new("beryl", "Beryl", BerylRelease::VERSION, BerylRelease::COMMIT, BerylRelease::TREE, BerylRelease::CHECKSUM,
      "https://github.com/amberframework/beryl.git", is_locked_with_commit: false),
    PinnedRelease.new("mica", "Mica", MicaRelease::VERSION, MicaRelease::COMMIT, MicaRelease::TREE, MicaRelease::CHECKSUM,
      "https://github.com/amberframework/mica.git", is_locked_with_commit: false),
    PinnedRelease.new("db", "crystal-db", CrystalDbRelease::VERSION, CrystalDbRelease::COMMIT, CrystalDbRelease::TREE, CrystalDbRelease::CHECKSUM,
      "https://github.com/crystal-lang/crystal-db.git", is_locked_with_commit: false),
  ]

  # The release a MySQL application's `shard.lock` records on top of
  # `LIST_OF_PINNED_RELEASES`: crystal-mysql, which `amber new -d mysql` pins.
  # A native app's lock is held to it whenever it carries an entry for it.
  LIST_OF_MYSQL_PINNED_RELEASES = [
    PinnedRelease.new("mysql", "crystal-mysql", CrystalMysqlRelease::VERSION, CrystalMysqlRelease::COMMIT, CrystalMysqlRelease::TREE, CrystalMysqlRelease::CHECKSUM,
      "https://github.com/crimson-knight/crystal-mysql.git", is_locked_with_commit: true),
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
