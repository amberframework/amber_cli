# Changelog

## 2.0.35

A new app and the code from `amber generate` pass `amber-lsp check --all`.
Generated actions declare `: String | Int32 | Nil`, which still holds after you
add a redirect or `halt!`. Jobs and channels declare `: Nil`, and the generated
specs call the job, the three channel hooks and the account's password methods.
The channel spec connects its own clients and disconnects them after each example.
A model named with a vague word gets local names with `_record`: `amber generate
scaffold Item` writes `item_record`. Files you generated earlier stay as they
are; add the same types to them.
`amber/action-return-type` accepts an action whose value is the document from
`Amber::Schema::OpenAPI.generate`, unless the action is declared `: Nil` or
`: Void` and so drops it.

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
