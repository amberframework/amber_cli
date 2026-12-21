# Amber CLI 2.0.29

SQLite now runs on the system's C SQLite library in both places Amber CLI uses it:

- **New SQLite apps** require `grant/adapter/sqlite`.
- **`amber database`** commands (create, drop, migrate, rollback, redo, status and
  version) run on it for every SQLite app.

Amber CLI 2.0.19 (2026-11-29) through 2.0.28 used Grant's own SQLite engine in both
places. That engine has two open bugs, which reproduce on Grant 0.30.0, 0.31.0,
0.31.1, 0.32.0 and 0.32.1:

- [grant#351](https://github.com/crimson-knight/grant/issues/351): a `DELETE`
  refused inside a transaction still loses the parent row at `COMMIT`.
- [grant#352](https://github.com/crimson-knight/grant/issues/352):
  `INSERT OR REPLACE` with a delete trigger or cascade can commit duplicates in a
  `UNIQUE` column and damage the index.

Treat 0.31.2 and 0.31.3 as affected too; they sit between affected versions. Releases
before 0.30.0 have not been run. Each CLI release pinned one Grant release:

| Amber CLI | Grant |
|---|---|
| 2.0.19 to 2.0.21 | 0.30.0 |
| 2.0.22 | 0.31.0 |
| 2.0.23 | 0.31.1 |
| 2.0.24 to 2.0.26 | 0.31.2 |
| 2.0.27 | 0.31.3 |
| 2.0.28 | 0.32.1 |

PostgreSQL and MySQL databases are unaffected.

## What to do with an existing SQLite app

1. **Upgrade Amber CLI to 2.0.29**, even if the app already uses the C library:
   the older CLI ran its migrations on Grant's engine.

   The `amber` binary now loads the C SQLite library when it starts. macOS includes
   it. On Linux, install the package in the next step.
2. **Install the library** on every machine that builds the app:

   | System | Command |
   |---|---|
   | macOS | Included with the Xcode command line tools (`xcode-select --install`) |
   | Debian, Ubuntu | `sudo apt-get install libsqlite3-dev` |
   | Fedora | `sudo dnf install sqlite-devel` |
   | Alpine | `sudo apk add sqlite-dev` |
   | Windows | `vcpkg install sqlite3:x64-windows`, with its `lib` folder in `CRYSTAL_LIBRARY_PATH` and its `bin` folder in `PATH` |

   A machine that only runs the built app or the `amber` binary needs
   `libsqlite3-0` on Debian and Ubuntu, or `sqlite-libs` on Fedora and Alpine.
3. **Change one line** in `config/database.cr`, from

   ```crystal
   require "grant/adapter/sqlite/grant_engine"
   ```

   to

   ```crystal
   require "grant/adapter/sqlite"
   ```

4. **Rebuild** the app.
5. **Check the database** before you start the app again, as the next section shows.

Your database files stay the same: both engines read and write the same format.
`shard.yml` and `shard.lock` stay as they are.

## Check an existing database

Check every SQLite database that an app wrote on Grant's engine, or that Amber CLI
2.0.19 through 2.0.28 created or migrated. That includes the databases of apps that
already use the C library.

Stop the app. Copy the database with any `-wal` and `-journal` files beside it, and
work on the copy with the standard `sqlite3` program, not with the app or
`amber database`:

```bash
sqlite3 copy.db "PRAGMA integrity_check; PRAGMA foreign_key_check;"
```

Run both checks, because each finds a different bug:

| Command | Healthy | Damaged |
|---|---|---|
| `PRAGMA integrity_check;` | `ok` | `non-unique entry in index ...`, `row not in PRIMARY KEY order for ...` (`WITHOUT ROWID` tables) or `wrong # of entries in index ...`: signs of grant#352 |
| `PRAGMA foreign_key_check;` | No output | A line such as `settings\|20\|teams\|0` (child table, child row ID, parent table, foreign key number): a child row whose parent is missing, the sign of grant#351 |

`integrity_check` says `ok` on a file where grant#351 lost a row.

**Clean results from both commands do not prove that nothing was lost.**
`foreign_key_check` sees a lost row only while a child row still points to it. The
reproduced cases need a `DELETE` refused inside a transaction (grant#351), or
`INSERT OR REPLACE` with a delete trigger or cascade (grant#352).

## Repair a damaged database

[Check and repair a SQLite database](docs/sqlite-check-and-repair.md) gives the tested
steps for each result. Before you use them:

- Stop the app and work on a copy that includes any `-wal` and `-journal` files.
- Use the `sqlite3` program for every step.
- Run both checks first. **Do not run `REINDEX` first:** it can erase the last trace
  of a lost row.
- Rows lost through grant#351 can only be restored from a backup, and some losses
  leave nothing for a check to find.

## Keep Grant's engine

Grant's engine stays available to apps as a one-line opt-in: change
`require "grant/adapter/sqlite"` to `require "grant/adapter/sqlite/grant_engine"` in
`config/database.cr`.
