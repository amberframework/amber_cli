# Changelog

## 2.0.35

On macOS and Linux, `amber new` now writes a finished `shard.lock` for a new web
app, and Minecart installs exactly what it records. The entries that `shard.yml`
lists name their commit; every entry has a version and a checksum. Through 2.0.34,
Minecart first worked out the versions on your machine and wrote the lock itself.

An app made with `--no-deps` ships the lock too. Run `minecart install --frozen`
in it, then `minecart assistant init`. After you change `shard.yml`, run
`minecart install` to record the change.

On Windows, Minecart still writes the lock during the first install, with
`minecart install --strict-pinning`. An app made with `--no-deps` has no lock until
you run that command, and its README names it.

`amber new .` in a folder that already has a `shard.lock` replaces the lock along
with `shard.yml`. On Windows it removes the old lock, and the first install writes
the new one.

`amber new` needs Minecart 2025.11.25.9 or newer on macOS and Linux. An older
Minecart stops with a checksum mismatch on the new lock.

## 2.0.34

Run `amber setup:agent` again to refresh both agents' hooks and instructions.
Claude Code and Codex receive warnings after edits and repair requests on errors.
Stop checks every Crystal file under `src/` of a web app in one pass. The guide uses the
installed compiler's spec and watch commands, and Claude settings allow the
recommended commands. Codex hooks also run from the app root before Git setup.

`amber-lsp lookup --verify` now checks return types without starting the app.
Through 2.0.33, that check ran the app's entry file. If you used it, check
your application and worker logs for work that started at lookup time.

`amber --help`, `amber -h` and `amber help` now print the list of commands.
Through 2.0.33, they answered `Unknown command` with exit code 1.

`amber-lsp` reads a `.amber-lsp.yml` that holds only comments, or a setting
without a value such as an empty `rules:`, like a file without that setting. It
stopped with "Expected Array or Hash, not Nil", so no file was checked.
