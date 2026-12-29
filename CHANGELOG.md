# Changelog

## 2.0.35

`amber new` starts a Git repository for a new web, native or game app, unless a
repository above it already takes the app's files. It commits nothing. When Git is
missing, fails or does not finish within 30 seconds, the app is still made and
`amber new` says what to run. A broken `.git` that is already in the app's folder
stays as it is, with a warning. Pass `--skip-git` to leave Git out. An app with no
repository around it gets a note on what Codex then needs.

Codex runs the checks of an app that lies below another Git repository. Through
2.0.34 it looked for them in that repository's folder and failed. Run
`amber setup:agent` in the app, then trust `.codex/hooks.json` in Codex again: the
command in that file is a new one.

The README and guides now name `crystal-alpha` in every command that needs it.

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
