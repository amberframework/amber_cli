# Changelog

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

`amber routes` now lists every route that `config/routes.cr` declares. Through
2.0.33, it left out each `resources` line with `only:` or `except:`, which is
what `amber generate scaffold` writes, and it left the `namespace` out of the
paths. When a part can only be known by the running application, the route has a
note in the JSON output, and standard error names the line. Use
`amber routes --check` for the routes the application really draws.
