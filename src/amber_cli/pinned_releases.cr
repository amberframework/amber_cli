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

  # The Grant release that `amber new` pins (tag `v0.32.6`).
  module GrantRelease
    VERSION  = "0.32.6"
    COMMIT   = "2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2"
    TREE     = "8ddccce0bef79cff5b9ac6e200aa0b1e591777c6"
    CHECKSUM = "sha256-v2:c29116f168a3e5a4efda8b04d4a27988ac8d15a54de0cf37b5d622a33e706284"
  end

  # Only web applications use Gemma.
  module GemmaRelease
    VERSION  = "0.8.0"
    COMMIT   = "351b45fd6d10249a66e43c07400b50b1404f9502"
    TREE     = "50d625ecae6abca00b6e2cf89fe1a3d023e4f628"
    CHECKSUM = "sha256-v2:d8ce1bf451d981f75708d0895f049c6bfc6529014b4e7e722ef3e5f879d024a2"
  end

  # The asset_pipeline release that `amber new` pins (tag `v0.45.0`).
  module AssetPipelineRelease
    VERSION  = "0.45.0"
    COMMIT   = "f585e791b462632c8d71d28c6afc1273b2b0d1ba"
    TREE     = "f55fd65a0c28c667daca538950cef872a74e4414"
    CHECKSUM = "sha256-v2:4eeca3dc5c99a2094f5f33b1d4545c87a847401f0b9994932f03f547d6a876f0"
  end

  # The crystal-mysql release `amber new -d mysql` pins (0.22.2, on Beryl
  # 0.2.14); Grant ships its own PostgreSQL and SQLite drivers.
  module CrystalMysqlRelease
    VERSION  = "0.22.2"
    COMMIT   = "afe68eb535ab65347aaf4ad1b46409a05f6214d5"
    TREE     = "d4e22cc8b0ff9e23157f3a58355f508c8ed97bee"
    CHECKSUM = "sha256-v2:0e45be4225673089b5674125d4025aed59c69c8394aebcf411ca8b50dca74ab0"
  end

  # The Beryl release Amber depends on (tag `v0.2.14`), and crystal-mysql with
  # it, so every generated app's lock records it.
  module BerylRelease
    VERSION  = "0.2.14"
    COMMIT   = "af2e750604e45348df12811db25b1655908d11b4"
    TREE     = "bc8ff748aaefb2223edb96c7e114de9433172de2"
    CHECKSUM = "sha256-v2:3a8f5e5f371e3b407eb89e41dea8ebdc6aeeae0c48af4a550aa4fcc85e2492e2"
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

  LIST_OF_WEB_PINNED_RELEASES = LIST_OF_PINNED_RELEASES + [
    PinnedRelease.new("gemma", "Gemma", GemmaRelease::VERSION, GemmaRelease::COMMIT, GemmaRelease::TREE, GemmaRelease::CHECKSUM),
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
    when "mysql"        then LIST_OF_WEB_PINNED_RELEASES + LIST_OF_MYSQL_PINNED_RELEASES
    when "pg", "sqlite" then LIST_OF_WEB_PINNED_RELEASES
    else
      raise UnknownDatabaseError.new("No pinned releases for database '#{database}' (expected pg, mysql or sqlite)")
    end
  end
end
