# Check and repair a SQLite database

Amber CLI versions since 2.0.19 and before 2.0.29 generated SQLite apps on Grant's own
SQLite engine and ran `amber database` on it. That engine can lose a parent row
([grant#351](https://github.com/crimson-knight/grant/issues/351)) or commit
duplicates in a `UNIQUE` column
([grant#352](https://github.com/crimson-knight/grant/issues/352)). This page shows how
to check a database it wrote, and how to repair one.

These steps were tested on 2026-12-21 on copies of files damaged by Grant 0.32.1,
with C SQLite 3.51.0. Every section was also run with Apple's `/usr/bin/sqlite3`,
with the same results.

The examples use these tables. Use your own table, column and index names:

```sql
CREATE TABLE teams (code UNIQUE, name TEXT);
CREATE TABLE settings (team INTEGER PRIMARY KEY REFERENCES teams(code) ON DELETE SET NULL, theme TEXT);
CREATE TABLE labels (label TEXT PRIMARY KEY, color TEXT) WITHOUT ROWID;
```

**Before you start:** stop the app and move it off the affected engine, as the
[2.0.29 release notes](../RELEASE_NOTES_V2.0.29.md) show. Copy the database with any
`-wal` and `-journal` files beside it, and work on the copy.
**Do not run `REINDEX` first:** it can erase the last trace of a lost row.
**Use the `sqlite3` program for every step.** In Grant 0.30.0 to 0.32.1 the engine
accepts `REINDEX` but does nothing, so running it from the app repairs nothing.

## 1. Check the file

```bash
sqlite3 copy.db "PRAGMA integrity_check; PRAGMA foreign_key_check;"
```

| Result | Meaning | Go to |
|---|---|---|
| `non-unique entry in index ...` | Duplicate values in a `UNIQUE` column (grant#352) | [Section 2](#2-duplicates-in-a-unique-column) |
| `row not in PRIMARY KEY order for ...` | Duplicate keys in a `WITHOUT ROWID` table (grant#352) | [Section 3](#3-duplicate-keys-in-a-without-rowid-table) |
| `wrong # of entries in index ...` | A row may have been overwritten (grant#352) | [Section 4](#4-an-overwritten-row) |
| A line such as `settings\|20\|teams\|0` | Row 20 of `settings` points to a missing `teams` row (grant#351) | [Section 5](#5-rows-lost-through-grant351) |
| `ok` and nothing else | No damage these checks can see; section 5 has the exception | |

## 2. Duplicates in a UNIQUE column

Find them:

```sql
SELECT code, count(*), group_concat(rowid) FROM teams NOT INDEXED
WHERE code IS NOT NULL GROUP BY code HAVING count(*) > 1;
```

Decide which row to keep, then delete the others (rowid 1 here; use
`rowid IN (7, 250)` for several) in the `sqlite3` shell:

```text
.bail on
.dbconfig enable_trigger off
PRAGMA foreign_keys = OFF;
DELETE FROM teams WHERE rowid = 1;
REINDEX;
PRAGMA integrity_check;
```

Triggers must be off, or the delete trigger puts the row back and the `DELETE` fails.
`REINDEX` fails until the duplicates are gone.

## 3. Duplicate keys in a WITHOUT ROWID table

A plain `DELETE` misses the duplicate, so copy the rows out and back:

```text
.bail on
.dbconfig enable_trigger off
PRAGMA foreign_keys = OFF;
BEGIN IMMEDIATE;
CREATE TEMP TABLE keep AS SELECT * FROM labels;
DELETE FROM temp.keep WHERE label = 'b' AND color = 'two';
DELETE FROM labels;
INSERT INTO labels SELECT * FROM temp.keep;
COMMIT;
REINDEX;
PRAGMA integrity_check;
```

## 4. An overwritten row

Before `REINDEX`, list the values that only the index still holds:

```sql
SELECT code FROM teams INDEXED BY sqlite_autoindex_teams_1 WHERE code IS NOT NULL
EXCEPT SELECT code FROM teams NOT INDEXED;
```

Write them down, then run `REINDEX;`. The file is then sound, but the row is still
missing. Only its indexed value can be recovered. Child rows deleted by the cascade
are also gone.

## 5. Rows lost through grant#351

- No SQL command brings them back. Restore them from a backup.
- An orphan's foreign key column holds the missing parent's key. Re-create the parent
  by hand with that key (tested: both checks then come back clean), or remove the
  orphan.
- Some losses leave no orphan, so a clean check does not prove that no row was lost.
- Compare with a backup if a table has an `ON DELETE SET NULL` key on an
  `INTEGER PRIMARY KEY` column and the app logged "datatype mismatch" on a delete
  inside a transaction. That is the only trigger tested so far.

## Versions

Both bugs give the same results on Grant 0.30.0, 0.31.0, 0.31.1, 0.32.0 and 0.32.1.
Earlier releases were not run. The repairs were run on files written by Grant 0.32.1.
