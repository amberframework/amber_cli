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

  # The Grant release that `amber new` pins (tag `v0.31.0`).
  module GrantRelease
    VERSION  = "0.31.0"
    COMMIT   = "09632db4198bf62cca7a8517f8800600d54bd803"
    TREE     = "4d829767f52ce250d3c5b0c0bebdbc86ac9a962d"
    CHECKSUM = "sha256-v2:aa105dbe0f59d9640669b5280aa2766d8ab3a38d7bcc5506de8d83d734e91ac0"
  end

  # The asset_pipeline release that `amber new` pins (tag `v0.41.0`).
  module AssetPipelineRelease
    VERSION  = "0.41.0"
    COMMIT   = "29afae38c14f82c61084dbf88cd0f2b8db169afd"
    TREE     = "2fc15dbe66266765f8a4c6a4b0dd4a4c1cf75d62"
    CHECKSUM = "sha256-v2:ebb059b9c5878f9368afb36a0936c592e3179a4ce96415726b91065beb1b29d0"
  end

  # The crystal-mysql release `amber new -d mysql` pins (0.21.0, on Beryl
  # 0.2.9); Grant ships its own PostgreSQL and SQLite drivers.
  module CrystalMysqlRelease
    VERSION  = "0.21.0"
    COMMIT   = "e6c287273a1cae8dc36d30d44e0584f9c5838069"
    TREE     = "9d9bc6766ade7522457551d4d693615278b93391"
    CHECKSUM = "sha256-v2:8f7708fcb5cf5658112b462fa169559daf058eea5ce58b4edd645c3999748558"
  end

  # The Beryl release Amber depends on (tag `v0.2.9`), and crystal-mysql with
  # it, so every generated app's lock records it.
  module BerylRelease
    VERSION  = "0.2.9"
    COMMIT   = "edb9f6d20c1df6df7951be5b95028fd1e45fc43e"
    TREE     = "690b1f26fff9a4f25939535e562cdfe9b6bbe22f"
    CHECKSUM = "sha256-v2:8d1b19dcb2bdd20bd17321e684ac9d1bf450eb0f6294ccf53019e11a011ddd60"
  end

  # The Mica release Amber depends on (tag `v0.10.1`), so every generated
  # app's lock records it.
  module MicaRelease
    VERSION  = "0.10.1"
    COMMIT   = "f2d24105fda0bd0cba556884e1c8d4cf433197fd"
    TREE     = "8ab4b363d241eb527710fbcda42bff6b23349579"
    CHECKSUM = "sha256-v2:f283dfc5c5f0886f99641ab9b25b5ea33732b1ef2654b50f6948a8dd23c6e6f8"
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
