# Changelog

## 2.0.35

A new web app passes `amber-lsp check --all`, and so does the code that the ten
`amber generate` commands add to it.
Generated actions declare `: String | Int32 | Nil`, which still holds after you
add a redirect or `halt!`. Jobs and the three channel hooks declare `: Nil`, and
the generated specs call the job, those hooks and the account's password methods.
A model whose name is vague or a Crystal keyword gets local names with `_record`:
`amber generate scaffold Item` writes `item_record`, and `Case` writes
`case_record`. A model named after a type that Crystal already has, such as
`String` or `Time`, still reopens that type, so give it another name.
`amber generate schema` without fields now writes a spec that compiles.
With a `uuid` field its spec now uses a valid UUID, so it passes.
Files you generated earlier stay as they are. To clear their findings, give them
the same types and add an example under `describe "#perform"`,
`"#handle_joined"`, `"#handle_leave"`, `"#handle_message"`, `"#password="` and
`".authenticate"`, as the generated specs now do.

A generated form also accepts files. Add `enctype="multipart/form-data"` to the
`<form>` tag and a file field; Amber used to answer with status 415. In a
scaffold you generated earlier, let its schema accept both kinds:
`content_type "application/x-www-form-urlencoded", "multipart/form-data"`.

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
