# The shard.lock texts `amber new --type web` ships with, typed out in full.
# scripts/pinned_releases.rb moves the releases in them.
module WebAppLocks
  # The whole lock a SQLite or PostgreSQL app ships with.
  SHARED = <<-LOCK
    version: 2.0
    shards:
      amber:
        git: https://github.com/amberframework/amber.git
        version: 2.0.0-beta.26+git.commit.0ebea9c8314bcfc6a166840e43715888d6c68099
        checksum: sha256-v2:03479f99679d7ba717e1ddedea386fdc7b82f8fe870c7aec8621b63caed0a4b4

      asset_pipeline:
        git: https://github.com/amberframework/asset_pipeline.git
        version: 0.44.3+git.commit.8cf6749bfc6df133d0fcc646a37216141e97906d
        checksum: sha256-v2:b1a8a42f52a0c13ab4dc0b2818be37726a70c1273221f900a851e2c0b121ca0a

      beryl:
        git: https://github.com/amberframework/beryl.git
        version: 0.2.10
        checksum: sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad

      db:
        git: https://github.com/crystal-lang/crystal-db.git
        version: 0.15.0
        checksum: sha256-v2:e7bed32e11b4d05384a5f2795808ac86682594a390c3c7b5a12d7e961f7b07f8

      grant:
        git: https://github.com/crimson-knight/grant.git
        version: 0.32.5+git.commit.5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b
        checksum: sha256-v2:785fdd77cc8b05ba3171326f577379a5acaa6c8caf0d41ed0c28faa84918239b

      mica:
        git: https://github.com/amberframework/mica.git
        version: 0.10.6
        checksum: sha256-v2:a4d4122ca665db1ee2a15699b2aba8134ac1e8b1e15720e0940b8bbb81d4e58d


    LOCK

  # The whole lock a MySQL app ships with.
  MYSQL = <<-LOCK
    version: 2.0
    shards:
      amber:
        git: https://github.com/amberframework/amber.git
        version: 2.0.0-beta.26+git.commit.0ebea9c8314bcfc6a166840e43715888d6c68099
        checksum: sha256-v2:03479f99679d7ba717e1ddedea386fdc7b82f8fe870c7aec8621b63caed0a4b4

      asset_pipeline:
        git: https://github.com/amberframework/asset_pipeline.git
        version: 0.44.3+git.commit.8cf6749bfc6df133d0fcc646a37216141e97906d
        checksum: sha256-v2:b1a8a42f52a0c13ab4dc0b2818be37726a70c1273221f900a851e2c0b121ca0a

      beryl:
        git: https://github.com/amberframework/beryl.git
        version: 0.2.10
        checksum: sha256-v2:f7edf663b1b7dc537e60662ff7aa039b1186d636ae974696dd90523a435b11ad

      db:
        git: https://github.com/crystal-lang/crystal-db.git
        version: 0.15.0
        checksum: sha256-v2:e7bed32e11b4d05384a5f2795808ac86682594a390c3c7b5a12d7e961f7b07f8

      grant:
        git: https://github.com/crimson-knight/grant.git
        version: 0.32.5+git.commit.5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b
        checksum: sha256-v2:785fdd77cc8b05ba3171326f577379a5acaa6c8caf0d41ed0c28faa84918239b

      mica:
        git: https://github.com/amberframework/mica.git
        version: 0.10.6
        checksum: sha256-v2:a4d4122ca665db1ee2a15699b2aba8134ac1e8b1e15720e0940b8bbb81d4e58d

      mysql:
        git: https://github.com/crimson-knight/crystal-mysql.git
        version: 0.22.0+git.commit.ab5128bfe473618e9c86d6303fbf486d61430e8a
        checksum: sha256-v2:c539936370710e91293f99442be2e5f0f8ed9370c4a998de683de0e44d20d35b


    LOCK

  # The lock of an app made for *database*.
  def self.for(database : String) : String
    database == "mysql" ? MYSQL : SHARED
  end
end
