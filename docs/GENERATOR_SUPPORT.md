# Generator Support for the Amber V2 Beta

The support label describes whether output can be evaluated in the core web app
without adding an unreleased ecosystem dependency.

| Command | Beta status | Notes |
|---|---|---|
| `generate controller` | Supported | Controller, ECR action views, and specs |
| `generate schema` | Supported | Uses Amber's built-in Schema API |
| `generate job` | Supported | Uses Amber's built-in job system |
| `generate mailer` | Supported | Uses Amber's built-in mailer API |
| `generate channel` | Supported | Uses Amber WebSockets |
| `generate migration` | Supported | Produces Micrate Up/Down SQL in `db/migrations/<YYYYMMDDHHMMSS>_<name>.sql` (a 14-digit version; the next free second when one is taken); apply it with `amber database migrate` |
| `generate model` | Supported | Produces a Grant model, model spec, and migration |
| `generate scaffold` | Supported | Produces a Grant model, request schema, HTML CRUD controller, ECR views, specs, migration, and route |
| `generate api` | Preview | Includes a persistence-backed model |
| `generate auth` | Preview | Requires a compatible persistence/auth stack |
| `new --type native` | Preview | Has a separate multi-platform dependency and validation matrix |
| `new --type game` | Preview | Writes the Amber Game Kit v0.1.5 sample game under the new name, both `shard.lock` files pinned to the kit commit, and `tooling/first_run.rb`; CI generates one, builds it and holds it to the kit's 3-minute playtest and hosted budget on macos-26. See [the game guide](guides/game.md) |

Preview does not mean removed. It means the CLI may generate the files, but the
Amber beta release does not promise production-ready behavior without review.
The CLI prints a warning before generating a preview surface.

Amber V2 supports ECR only. The CLI ignores legacy Slang settings for new
output; migrate old `.slang` files before using V2 generators.

## File fields

`amber generate scaffold Pet name:string photo:file` adds a multipart form,
a nullable `photo_data` TEXT column, and `GET /pets/:id/photo` alongside
`show`. The action streams images inline and sends PDFs as downloads.
Gemma detects PNG, JPEG, GIF, WebP, and PDF from the bytes and accepts
files up to 10,000,000 bytes. `photo:file:required` requires a file on
create. An empty edit keeps the saved file. **Remove photo** clears it.

`generate model` provides the same attachment and migration. Use an HTML
scaffold for uploads. The JSON API and other generators reject `file`
before writing. Web apps configure Gemma in `config/initializers/gemma.cr`.
Keep `uploads/permanent` on persistent storage. At startup and daily the
server removes files older than two days from `uploads/temporary`.
