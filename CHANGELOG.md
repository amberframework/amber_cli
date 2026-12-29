# Changelog

## 2.0.35

`amber new` starts a Git repository for a new web, native or game app when Git is
installed, unless a repository above the app tracks its `shard.yml` or would let you
add it. It commits nothing. When a call of Git fails or does not finish within 30
seconds, or Git is missing, the app is still made, and a warning says what to run
unless `--skip-git` is given. A `.git` that is already in the app's folder stays as
it is; when Git cannot read it, a warning says so unless `--skip-git` is given. Amber
checks neither history nor objects of a repository; `git fsck` does. Pass
`--skip-git` to start none. An app with no `.git` in its folder or above it gets a
warning on what Codex then needs, unless `--skip-agent-setup` is given.

Its `.gitignore` also covers the lock file that a migration leaves beside a SQLite
database. In an app you already have, add the line `*.db.grant-lock-*`.

`amber setup:agent`, `amber new` and `amber doctor` no longer report an agent settings
file that Git tracks already or that an ignore rule with `!` keeps. A wrong option is
named once: `Error: Invalid option: --skip-gits`.

Codex runs the checks of an app that lies below another Git repository. Through
2.0.34 it looked for them in that repository's folder and failed. Run
`amber setup:agent` in the app, then trust `.codex/hooks.json` in Codex again: the
command in that file is a new one.

The README and guides now name `crystal-alpha` in the commands that build, test or
format an app.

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
