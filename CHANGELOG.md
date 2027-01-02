# Changelog

## 2.0.35

Web and native apps now reject a lock that omits a required commit and check the
version of crystal-db. They also refuse a `shard.lock` with two entries for one
dependency, a repeated line in an entry, a line in a form that Minecart does not
write, or a value that YAML reads differently. The
[release notes](docs/releases/2.0.35.md#pinned-versions) list the forms that have a rule
of their own.

In a new native app, `make verify-lock` compiles one small checker with the Crystal
compiler and runs it, each time. `make setup`, `make macos` and `make macos-release`
run it first; `make spec` and the mobile build scripts do not. It also checks
crystal-audio, crystal-mysql, crystal-pg and crystal-sqlite3 when `shard.lock` records
them.

If you call `AmberCLI::PinnedRelease.new` with six arguments, add a seventh
`AmberCLI::ReleasePin` argument, `:commit` for a commit pin or `:version` for a version pin.
Three constants moved from `AmberCLI::Generators::NativeApp`: `CRYSTAL_AUDIO_COMMIT` is
`AmberCLI::CrystalAudioRelease::COMMIT`, `PG_COMMIT` is `AmberCLI::PgRelease::COMMIT`, and
`SQLITE3_COMMIT` is `AmberCLI::Sqlite3Release::COMMIT`.

New web apps identify the Amber V2 release candidate on the first page and link to its first-app guide in the README.

New web apps include Gemma. Use `photo:file` with `generate model` or
`generate scaffold` to attach a PNG, JPEG, GIF, WebP, or PDF up to 10 MB.
The scaffold serves files through the record's controller and lets you
replace or remove them on edit. Use `photo:file:required` to require an
upload on create.

On Windows, Amber 2.0.0-rc.1 cannot take a file from a form
([Amber #2519](https://github.com/amberframework/amber/issues/2519)). Run an app that
accepts files on Linux or macOS until the repair. In a scaffold without a
`:file` field, the example that submits a multipart form is pending on Windows.
Scaffolds with a `:file` field retain their separate upload examples.

A generated form that leaves a required amount or currency blank now answers 422 and
names the field. It used to answer 500. A scaffold you generated earlier keeps its
old check.

A Pet scaffold with a file field now stops before writing if
`resources "pets"` or `resources :pets` already draws `/pets`.

New SQLite apps connect with `synchronous=full`, so a power cut does not undo a
save whose old upload is already gone. In an app you already have, add
`"synchronous" => "full"` beside `"cache_size"` in `config/database.cr`.

Earlier web apps lack the Gemma dependency and initializer. Their generators
treated `file` as a string. To upgrade, compare with a fresh web app, copy its
Gemma pin and initializer, load the initializer and start cleanup as in that
app, ignore `uploads/`, and regenerate and verify the lock. Use Crystal 1.22.3
or later, below 2.0. For existing tables use `amber generate migration` to add a nullable
`photo_data` TEXT column and migrate any old values explicitly. Add the model
and form changes by hand. Keep the existing create migration.

`amber routes` lists the routes written in `config/routes.cr` as plain declarations, and names, with its line, each piece of code it could not read. It leaves out by design: pipelines, `plug`, constants, `Amber.env.x?`, conditions of macros, and what a `require` of a shard brings in. Use `amber routes --check` to audit the compiled application's route table.

Previously it left out a `resources "/..."` line, written without parentheses,
whose filter list opens right after the controller and closes on the same line with
something between the brackets, such as `except: [:index, :show]`, which
`amber generate scaffold` writes when the app has a separate group for public reads.
It listed no `resources` call with parentheses or with a path that is not a string. It
ignored a filter in any other form, such as `only: %i[index show]`, and listed all the
actions. It also left the `namespace` out of the paths.

A route with a part that only the running application can know has a note in the JSON
output, and standard error names its line.

A `config/routes.cr` that cannot be read ends `amber routes` with exit code 1 and
the reason on standard error, so `amber routes --json` leaves standard output empty.
So does one with a NUL byte or a `#<loc:...>` directive, which move or end the lines of
Crystal's parser.

Upgrade: code that requires `amber_cli` and used `current_scope`, `current_pipe` or
`build_route` of `AmberCLI::Commands::RoutesCommand` calls `parse_routes` instead and
reads the "Scope" and "Pipeline" of each row in `routes`.

A new web app passes `amber-lsp check --all`, and so does the code that the ten
`amber generate` commands add to it.
Generated page, scaffold CRUD, API and sign-in actions declare `: String | Int32 | Nil`.
Generated attachment-serving actions declare `: Nil`. Jobs and the three channel hooks declare `: Nil`, and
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

`amber new` starts a Git repository for a new web, native or game app when Git is
installed, unless a repository above the app tracks its `shard.yml`, would let you
add it or cannot be read. It commits nothing. When Git is missing, or a call of Git
fails or takes longer than 30 seconds while the repository is set up, the app is still
made, and a warning says what to run unless `--skip-git` is given. A `.git` that is already in the app's folder stays as
it is; when Git cannot read it, a warning says so unless `--skip-git` is given. Amber
checks neither history nor objects of a repository; `git fsck` does. Pass
`--skip-git` to start none. An app with no `.git` in its folder or above it gets a
warning on what Codex then needs, unless `--skip-agent-setup` is given.

Amber allows 30 seconds per Git call and up to 1 MiB per output stream. When the time
limit expires or a stream exceeds 1 MiB, Amber attempts to stop Git.
Amber signals Git alone, so a helper that Git started may keep running.
Amber allows two seconds for the output to end, closes outstanding pipes, then
allows two seconds for Git's final answer. A missing final answer takes precedence
over a reader error, which takes precedence over the warning about outstanding
output. A helper that closes both streams can continue unnoticed.

The `.gitignore` of a new web app also covers the lock file that a migration leaves
beside a SQLite database. In an app you already have, add the line `*.db.grant-lock-*`.

`amber setup:agent`, `amber new` and `amber doctor` no longer report an agent settings
file that Git tracks already or that an ignore rule with `!` keeps. When Git cannot
answer, they go by the project's own ignore files. A wrong option is
named once: `Error: Invalid option: --skip-gits`.

Codex runs the checks of an app that lies below another Git repository. Through
2.0.34 it looked for them in that repository's folder and failed.

The README and guides now name `crystal-alpha` in the commands that build, test or
format an app.

On Linux and macOS, a generated scaffold form also accepts files. Add
`enctype="multipart/form-data"` to the `<form>` tag and a file field; Amber used
to answer with status 415. In an earlier scaffold, let its schema accept both
encodings with this declaration. For decimal or money fields, also update
`submitted_text` to read the submitted encoding, as in a freshly generated controller.
`content_type "application/x-www-form-urlencoded", "multipart/form-data"`.

Run `amber setup:agent` once in each app to pick up the Codex subfolder fix and
the Stop limit. Then trust `.codex/hooks.json` again in Codex because its
command has changed.

If the first Stop build fails, the hook sends the agent back once with the
compiler's errors. A failed build at a later stop ends the turn. The hook
sends the agent program a command to repeat the check. `codex exec` omits
that message, so run `sh .amber/amber-agent-hook errors` from the app root.

Both commands preserve compiler errors in a private temporary file that
the hook removes on exit. Successful builds print nothing, even when the
compiler warns. Formatter and `amber-lsp` warnings still reach the agent
after edits.

`amber new` stops with exit code 1 when its target holds anything besides `.git`,
also with `-y`. Through 2.0.34, web and native apps were written over the files in
that folder, and the command reported success. A game now also starts in a folder
that holds only `.git`. A path that runs through a file gets the same one-line answer
instead of a stack trace. If the install stops partway, delete everything `amber new`
made in the folder and run it again; the message says so.

## 2.0.34

The Apple Silicon download runs on macOS 15.0 and newer. In the 2.0.33 download,
`amber` and `amber-lsp` both declared macOS 26.7 as their minimum.

Run `amber setup:agent` again to refresh both agents' hooks and instructions.
Claude Code and Codex receive warnings after edits and repair requests on errors.
Stop checks every Crystal file under `src/` of a web app in one pass. The guide uses the
installed compiler's spec and watch commands, and Claude settings allow the
recommended commands. Codex hooks also run from the app root before Git setup.

`amber-lsp lookup --verify` now checks return types without starting the app.
Through 2.0.33, that check ran the app's entry file. If you used it, check
your application and worker logs for work that started at lookup time.

New games (`amber new my_game --type game`) use Amber Game Kit 0.1.5. Its toolchain
steps work again after Homebrew moves past a library version the kit locks.
A game cannot be called `own_use_tally`, `party_copy_sending` or `save_notes`:
each is a script of the kit, and the game's main script would need the same path.
`amber new` names the file and proposes another name.

`amber --help`, `amber -h` and `amber help` now print the list of commands.
Through 2.0.33, they answered `Unknown command` with exit code 1.

`amber-lsp` reads a `.amber-lsp.yml` that holds only comments, or a setting
without a value such as an empty `rules:`, like a file without that setting. It
stopped with "Expected Array or Hash, not Nil", so no file was checked.
