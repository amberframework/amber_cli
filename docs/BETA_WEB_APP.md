# Amber V2 Release Candidate Web App

This guide is the release candidate smoke test for Amber CLI `2.0.35` and Amber
`2.0.0-rc.1`. It is expected to pass on Apple Silicon macOS, x86_64 Linux, and
ARM64 Linux. Windows x86-64 runs the generated-app smoke with one multipart form
example pending because of
[Amber #2519](https://github.com/amberframework/amber/issues/2519). A `shard.lock`
written on Windows records different `sha256-v2:` values from one written on
macOS or Linux, so a team on both needs a lock for each.

On Windows the CLI checks Amber, Grant, Gemma, Asset Pipeline and crystal-mysql by version and commit,
and Beryl, Mica and crystal-db by version only, or also by commit when `shard.lock` records one.
A local `path:` dependency may have no checksum, because Minecart can lock a folder without one. Every other entry, and
every release the CLI pins, must contain one well-formed checksum. The CLI compares checksum values only on macOS and Linux.
A Windows build is for trying Amber. Full Windows verification is tracked in
[CLI #267](https://github.com/amberframework/amber_cli/issues/267) for 2.1.0.

## 1. Verify the toolchain

```bash
crystal --version
minecart --version
amber --version
```

Crystal must be at least 1.22.3 and earlier than 2.0.
Amber CLI must be 2.0.35 or newer.

## 2. Generate the web app

```bash
amber new amber_beta_smoke --type web -y
cd amber_beta_smoke
minecart install --frozen
```

The command uses Minecart to install dependencies, write a checksummed
`shard.lock`, and add `.claude/` assistant files unless `--no-deps` is passed. Since 2.0.35,
it also starts a Git repository when Git is installed, unless the app already has one or a
repository above it tracks its `shard.yml` or would let you add it. When Git fails, a warning says what to run,
unless `--skip-git` is given; that option starts no repository. Inspect the contract before
continuing:

```bash
grep -A2 'amber:' shard.yml
grep -A3 '^  grant:$' shard.lock
grep -Fx 'require "grant/adapter/sqlite/grant_engine"' config/database.cr
grep -E '^(template|database|model):' .amber.yml
```

The dependency must be `amberframework/amber` at commit
`a946d294d17d771972dc0da7dd67af58824d6748` (`v2.0.0-rc.1`); the
template must be `ecr`, the database must be `sqlite`, and the model layer must
be `grant`. `shard.lock` must record Grant
`0.32.6+git.commit.2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2`.
`shard.yml` must pin Grant and Asset Pipeline by commit. SQLite uses Grant's
own engine. Only MySQL needs a separate driver shard.

The first page carries a compact version of Amber's V2 visual language: warm
paper colors, a fingerprinted SVG crystal, editorial heading scale, status
chips, and a responsive first-edits panel. It should begin with “Your new idea
starts here” and list the page, route, and controller entry points. Its local
JavaScript entry point is resolved through a browser-native import map. The
starter uses no remote font, image, JavaScript package, Node.js, or external
front-end bundler.

The source and output locations are intentionally different:

```text
app/assets/
├── stylesheets/app.css
├── javascript/app.js
├── images/amber-crystal.svg
├── images/favicon.svg
├── fonts/
└── files/

public/
├── assets/       # generated fingerprints, gzip siblings, and manifest.json
└── robots.txt    # stable root URL; authored directly
```

Never edit `public/assets/`; it is gitignored and regenerated. Put WOFF2 fonts
in `app/assets/fonts/`, images in `app/assets/images/`, and PDFs or other
downloads in `app/assets/files/`.

## 3. Test and build

```bash
amber assets build
amber assets check
crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later
crystal-alpha build src/amber_beta_smoke.cr -o bin/amber_beta_smoke  # or crystal build with Crystal 1.22.3 or later
```

`amber new` already performs the first asset build. Running both commands here
proves a clean rebuild and verifies every emitted byte, SHA-256/SRI value, MIME
type, and expected gzip file against `public/assets/manifest.json`.

No database server is required: the default development and test databases are
local SQLite files under `db/`.

## 4. Start and probe it

```bash
amber watch
```

From another terminal:

```bash
curl --fail http://127.0.0.1:3000/
```

The request validates routing, the controller, ECR rendering, and the manifest
helpers. Confirm the deployed scaffold and find the emitted stylesheet URL with:

```bash
curl --fail http://127.0.0.1:3000/ | grep 'Your new idea'
curl --fail http://127.0.0.1:3000/ | grep -o '/assets/stylesheets/app-[a-f0-9]*\.css'
```

That URL is content-addressed and changes when the compiled CSS changes. The
release smoke follows the URL rendered by the page, then verifies the CSS,
JavaScript, and SVG responses, immutable caching, portable MIME types, SRI, and
gzip negotiation.

To add a font, place it at a concrete source path such as
`app/assets/fonts/brand.woff2`, then reference it from
`app/assets/stylesheets/app.css`:

```css
@font-face {
  font-family: "Brand";
  src: url("../fonts/brand.woff2") format("woff2");
  font-display: swap;
}
```

To add an image, place it under `app/assets/images/` and use a relative URL in
CSS or a logical path in ECR:

```ecr
<%= image_tag("images/product-mark.svg", alt: "Product mark") %>
```

`config/assets.cr` configures the strict runtime manifest lookup. Missing
logical assets fail clearly instead of silently falling back to a stale raw URL.

## 5. Generate and migrate a real resource

```bash
amber generate scaffold Pet name:string:required species:string:required adopted:bool
amber database migrate
AMBER_ENV=test amber database migrate
amber database status
crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later
```

That one scaffold command creates:

- `src/models/pet.cr` — the Grant model
- `src/schemas/pet_schema.cr` — typed request validation
- `src/controllers/pet_controller.cr` — HTML CRUD actions
- `src/views/pet/*.ecr` — index, show, new, edit, and shared form views
- `db/migrations/*_create_pets.sql` — Micrate Up/Down SQL
- `spec/models/pet_spec.cr` and `spec/controllers/pet_controller_spec.cr`
- `resources "/pets", PetController` inside `config/routes.cr`

Restart `amber watch`, open <http://127.0.0.1:3000/pets/new>, and create a
record. The create form posts to `/pets`; the edit form sends `_method=PATCH`
to `/pets/:id`.

## 6. Try the other supported generators

```bash
amber generate controller Posts index show
amber generate schema Post title:string:required body:text
amber generate model Person name:string:required
amber generate job PublishPost --queue=default
amber generate mailer Digest --actions=weekly
amber generate channel Updates --topics=posts
amber generate migration CreatePosts
```

Review generated files before adding them to an application. Run
`amber database migrate`, `crystal-alpha tool format --check src spec`, and
`crystal-alpha spec` after generation. The release smoke test generates, migrates,
compiles, and exercises a Pet create/update flow. See
[Generator support](GENERATOR_SUPPORT.md) for the remaining preview surfaces.
