require "./amber_release"

module AmberCLI
  # Describes how the application or its dependencies request a release.
  enum ReleasePin
    Commit
    Version
  end

  # Records the exact version, source and checkout checksums of one release.
  record PinnedRelease,
    shard_name : String,
    display_name : String,
    version : String,
    commit : String,
    tree : String,
    checksum : String,
    pin : ReleasePin do
    # The `version:` line Minecart writes when a dependency pins this release
    # by commit, as `amber new` does for the shards it lists itself.
    def version_line_with_commit : String
      "    version: #{version}+git.commit.#{commit}"
    end

    # Returns the bare version recorded for a transitive dependency.
    def version_line_without_commit : String
      "    version: #{version}"
    end

    # Lists the exact version lines accepted by both web and native applications.
    def list_of_version_lines : Array(String)
      lines = [version_line_with_commit]
      lines << version_line_without_commit if pin.version?
      lines
    end

    # Checks an entry after the caller has verified exactly one well-formed checksum.
    # Windows requires version and commit for Amber, Grant, Gemma, asset_pipeline
    # and crystal-mysql. Beryl, Mica and crystal-db require the version and any
    # recorded commit must match. Only macOS and Linux compare checksums, because
    # Minecart hashes each file's path, bytes and executable bit: on Windows the
    # path separator, core.autocrlf and the missing bit give another checksum.
    def matches?(entry_lines : Array(String), *, windows : Bool) : Bool
      return false unless list_of_version_lines.any? { |line| entry_lines.includes?(line) }
      windows || entry_lines.includes?("    checksum: #{checksum}") ||
        entry_lines.includes?("    checksum: git-tree:#{tree}")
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
    VERSION  = "0.8.2"
    COMMIT   = "2b79e810e86ada133f79cb689a9eac473e130f32"
    TREE     = "5f60cb16c2983111e912b4fbfb86e2461045fa89"
    CHECKSUM = "sha256-v2:38926cc074766e5ecfe99e3aa9bf1030c5dc3ef5e3e39ed60d36e95573e2591e"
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

  # Grant and crystal-mysql request crystal-db by version.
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

  # Shared releases. Web apps also need Gemma. Native apps and MySQL
  # web apps include crystal-mysql.
  LIST_OF_PINNED_RELEASES = [
    PinnedRelease.new("amber", "Amber", AmberRelease::VERSION, AmberRelease::COMMIT, AmberRelease::TREE, AmberRelease::CHECKSUM, :commit),
    PinnedRelease.new("grant", "Grant", GrantRelease::VERSION, GrantRelease::COMMIT, GrantRelease::TREE, GrantRelease::CHECKSUM, :commit),
    PinnedRelease.new("asset_pipeline", "asset_pipeline", AssetPipelineRelease::VERSION, AssetPipelineRelease::COMMIT, AssetPipelineRelease::TREE, AssetPipelineRelease::CHECKSUM, :commit),
    PinnedRelease.new("beryl", "Beryl", BerylRelease::VERSION, BerylRelease::COMMIT, BerylRelease::TREE, BerylRelease::CHECKSUM, :version),
    PinnedRelease.new("mica", "Mica", MicaRelease::VERSION, MicaRelease::COMMIT, MicaRelease::TREE, MicaRelease::CHECKSUM, :version),
    PinnedRelease.new("db", "crystal-db", CrystalDbRelease::VERSION, CrystalDbRelease::COMMIT, CrystalDbRelease::TREE, CrystalDbRelease::CHECKSUM, :version),
  ]

  LIST_OF_WEB_PINNED_RELEASES = LIST_OF_PINNED_RELEASES + [
    PinnedRelease.new("gemma", "Gemma", GemmaRelease::VERSION, GemmaRelease::COMMIT, GemmaRelease::TREE, GemmaRelease::CHECKSUM, :commit),
  ]

  # The release a MySQL application's `shard.lock` records on top of
  # `LIST_OF_PINNED_RELEASES`: crystal-mysql, which `amber new -d mysql` pins.
  # A native app's lock is held to it whenever it carries an entry for it.
  LIST_OF_MYSQL_PINNED_RELEASES = [
    PinnedRelease.new("mysql", "crystal-mysql", CrystalMysqlRelease::VERSION, CrystalMysqlRelease::COMMIT, CrystalMysqlRelease::TREE, CrystalMysqlRelease::CHECKSUM, :commit),
  ]

  # Raised when a pinned-release list is asked for a database `amber new` does
  # not generate.
  class UnknownDatabaseError < Exception
  end

  # Lists the releases a generated `shard.lock` must record for the chosen
  # `database` (`pg`, `mysql` or `sqlite`). Raises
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
