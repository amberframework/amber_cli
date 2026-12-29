# Changelog

## 2.0.35

`amber routes` now lists every route that `config/routes.cr` declares. Through
2.0.34, it left out each `resources` line with a filter in brackets right after the
controller, such as `only: [:index]` or `except: [:destroy]`, which is what
`amber generate scaffold` writes. It ignored a filter in any other form, such as
`only: %i[index show]` or an `only:` that follows `constraints:`, and listed all
the actions. It also left the `namespace` out of the paths.

When a part can only be known by the running application, the route has a note in the
JSON output. Standard error names the line of each such route, and each line with a
call or other code that is neither a route nor a setting, since it may draw routes of
its own. Use `amber routes --check` for the routes the application really draws.

A `config/routes.cr` that cannot be read ends `amber routes` with exit code 1 and
the reason on standard error, so `amber routes --json` leaves standard output empty.

Upgrade: code that requires `amber_cli` and used `current_scope`, `current_pipe` or
`build_route` of `AmberCLI::Commands::RoutesCommand` calls `parse_routes` instead and
reads the "Scope" and "Pipeline" of each row in `routes`.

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
