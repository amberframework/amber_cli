# Changelog

Notable changes to Amber CLI, newest first. Earlier releases are described on the
[releases page](https://github.com/amberframework/amber_cli/releases).

## 2.0.29

### Fixed

- `amber new` generates SQLite apps on the system's C SQLite library
  (`require "grant/adapter/sqlite"`), and `amber database` runs on it too. Amber CLI
  2.0.19 through 2.0.28 used Grant's own SQLite engine for both, which can lose a
  parent row ([grant#351](https://github.com/crimson-knight/grant/issues/351)) or
  commit duplicates in a `UNIQUE` column
  ([grant#352](https://github.com/crimson-knight/grant/issues/352)). Both reproduce on
  Grant 0.30.0, 0.31.0, 0.31.1, 0.32.0 and 0.32.1. Treat 0.31.2 and 0.31.3 as affected
  too; they sit between affected versions. Releases before 0.30.0 have not been run.
  Grant's engine stays available to apps as a one-line opt-in.

### Changed

- The `amber` binary and new SQLite apps link the C SQLite library. macOS includes
  it; Debian and Ubuntu need `libsqlite3-dev` to build and `libsqlite3-0` to run.

### Upgrading

- The [2.0.29 release notes](RELEASE_NOTES_V2.0.29.md) show which line to change in an
  existing SQLite app, and
  [Check and repair a SQLite database](docs/sqlite-check-and-repair.md) covers the
  databases those versions wrote. Database files keep their format.
