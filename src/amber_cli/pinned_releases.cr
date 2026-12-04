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

  # The Grant release that `amber new` pins (tag `v0.30.0`).
  module GrantRelease
    VERSION  = "0.30.0"
    COMMIT   = "90b542bc7e20828834ec945941b560a676e5d3ba"
    TREE     = "ed45f0f25ac2c092cf6aba5c85fa90bc2955c863"
    CHECKSUM = "sha256-v2:576362650964f54e2e3876cc265a041fe3c60dfe441fb007275d21466d71f68e"
  end

  # The asset_pipeline release that `amber new` pins (tag `v0.41.0`).
  module AssetPipelineRelease
    VERSION  = "0.41.0"
    COMMIT   = "29afae38c14f82c61084dbf88cd0f2b8db169afd"
    TREE     = "2fc15dbe66266765f8a4c6a4b0dd4a4c1cf75d62"
    CHECKSUM = "sha256-v2:ebb059b9c5878f9368afb36a0936c592e3179a4ce96415726b91065beb1b29d0"
  end

  # The crystal-mysql release `amber new -d mysql` pins (0.20.0, on Beryl
  # 0.2.6); Grant ships its own PostgreSQL and SQLite drivers.
  module CrystalMysqlRelease
    VERSION  = "0.20.0"
    COMMIT   = "df3572c7f37b58a857d78fa5779a7bf46f2f2033"
    TREE     = "72bf6aafeaff2a222bef897a8e1c7e03affeb051"
    CHECKSUM = "sha256-v2:298a526f8ceb430af3f58d190812480edbc938b38c51ec4f7d2705fe9bf16d3a"
  end

  # The Beryl release Amber depends on (tag `v0.2.6`), and crystal-mysql with
  # it, so every generated app's lock records it.
  module BerylRelease
    VERSION  = "0.2.6"
    COMMIT   = "d3c04cfb1764992cbffbda6f6c48fa83e8724464"
    TREE     = "0c3b7992429387318ade654d0122a7e941544846"
    CHECKSUM = "sha256-v2:9c303e4143ce7a76b01f1cc5261e3fc216c09ec9e4f0073699260fb185d4c588"
  end

  # The Mica release Amber depends on (tag `v0.4.0`), so every generated
  # app's lock records it.
  module MicaRelease
    VERSION  = "0.4.0"
    COMMIT   = "36badd67f0ef3ebad632b0a5e53262af9ffe3deb"
    TREE     = "adc62be737336edb2317d1f68ce8ee2cdfced2af"
    CHECKSUM = "sha256-v2:b6720b98dc698d4685b0c7d91b06f639595109fdad7c54364026e84404eea6c4"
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
