<a href="#install">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/hero-dark.svg">
  <img src="docs/brand/hero-light.svg" width="100%" alt="Amber CLI: start an app, keep it honest. Amber, the framework's lead, types at a laptop. Beside her a panel types amber new pet_tracker --type web and lists what it writes: exact dependency pins and checksums, hooks for Claude Code and Codex, and an amber doctor summary.">
</picture>
</a>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/badges-dark.svg">
    <img src="docs/brand/badges-light.svg" alt="Amber V2. Crystal 1.20 or newer. macOS and Linux. MIT license.">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/amberframework/amber_cli/releases"><img src="https://img.shields.io/github/release/amberframework/amber_cli.svg" alt="Latest release"></a>
  <a href="https://amberframework.github.io/amber_cli/"><img src="https://img.shields.io/badge/docs-available-brightgreen.svg" alt="Documentation"></a>
</p>

Amber CLI is the standalone command-line companion for Amber V2. CLI `2.0.35`
creates the supported Amber `2.0.0-rc.1` ECR web application and includes
development, generator, database, and LSP tooling. New web apps require Crystal
1.22.3 or later in the 1.x series. Native apps require Crystal 1.22.0 or later
in the 1.x series. Its agent tooling also works in plain Crystal apps and
shards; see [Agent tooling](#agent-tooling-for-any-crystal-project).

Amber V2 is a release candidate. The release-gated path is a web application on
Apple Silicon macOS, x86_64 Linux, or ARM64 Linux. Windows x86-64 passes the
generated-app smoke with one multipart form example pending because of
[Amber #2519](https://github.com/amberframework/amber/issues/2519). Windows has no
release archive yet, and its `shard.lock` checksums differ from those written on
macOS and Linux. See [Generator support](docs/GENERATOR_SUPPORT.md) before
relying on authentication, API-resource, or native output.

**Upgrading an existing SQLite app?** Stop every program that uses the file and
[check your databases before restarting](docs/releases/2.0.31.md).

**New to Amber V2? Start with the [onboarding guide](docs/ONBOARDING.md).** It goes from a bare machine to an app with verified dependencies and the rules active.

## Install

Prerequisites: Homebrew 7 or newer and Git. The formula installs Crystal,
Minecart, and the native libraries used by the default web app.

### Homebrew on macOS or Linux

Add the compiler and Amber taps, trust the three formulae the install loads,
then install the tools. On macOS 15, Homebrew builds them from source. That took
about 15 minutes in our run.

```bash
brew tap crimson-knight/agent-crystal
brew tap amberframework/amber_cli
brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli
brew install amberframework/amber_cli/amber_cli
amber --version
minecart --version
```

The trust line lets Homebrew load the compiler and Minecart formulae that
`amber_cli` depends on. Each formula names one exact release and the SHA-256 of
its source archive and of each prebuilt package, and Homebrew stops when a
download doesn't match.

To update later, run `brew update`, then
`brew upgrade amberframework/amber_cli/amber_cli`. If an earlier version of this
page had you check out a fixed commit of the taps, return both to their released
state first:

```bash
git -C "$(brew --repo crimson-knight/agent-crystal)" checkout main
git -C "$(brew --repo amberframework/amber_cli)" checkout main
brew update
brew upgrade amberframework/amber_cli/amber_cli
```

The single install command brings `amber`, `amber-lsp`, Minecart, the Crystal
compiler with its libraries, and the PostgreSQL client library. Homebrew-core
dependency versions are selected by the installed core catalog, not pinned by
this tap.

### Direct release archive

The CLI `2.0.35` release has `darwin-arm64`, `linux-x86_64`, and
`linux-arm64` binary archives. The CLI archive alone leaves Minecart and the
native dependencies to you, so Homebrew is the beginner path. For a faster start
on macOS 15, follow the
[three-archive instructions](https://amberframework.org/docs/v2/getting-started/installation#release-archives-for-macos-15).
Windows x86-64 has no release archive.

On Windows the CLI checks Amber, Grant, Gemma, Asset Pipeline and crystal-mysql by version and commit,
and Beryl, Mica and crystal-db by version only, or also by commit when `shard.lock` records one.
A local `path:` dependency may have no checksum, because Minecart can lock a folder without one. Every other entry, and
every release the CLI pins, must contain one well-formed checksum. The CLI compares checksum values only on macOS and Linux.
A Windows build is for trying Amber. Full Windows verification is tracked in
[CLI #267](https://github.com/amberframework/amber_cli/issues/267) for 2.1.0.

```bash
version=v2.0.35
platform=darwin-arm64
asset="amber_cli-${platform}.tar.gz"

curl -fLO "https://github.com/amberframework/amber_cli/releases/download/${version}/${asset}"
curl -fLO "https://github.com/amberframework/amber_cli/releases/download/${version}/${asset}.sha256"
shasum -a 256 -c "${asset}.sha256"
tar -xzf "${asset}"
install -m 0755 amber amber-lsp /usr/local/bin/
install -d -m 0755 /usr/local/share/amber_cli/api
install -m 0644 share/amber_cli/api/crystal.yml /usr/local/share/amber_cli/api/
install -m 0644 checksums.txt /usr/local/share/amber_cli/
amber --version
```

On Linux, use `sha256sum -c` for the checksum. Prefix the `install` commands
with `sudo` if `/usr/local` is not writable.

## Create and verify a web app

```bash
amber new my_app --type web -y
cd my_app
minecart install --frozen
amber assets check
crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later
crystal-alpha build src/my_app.cr -o bin/my_app  # or crystal build with Crystal 1.22.3 or later
amber watch
```

The app goes into a new folder, an empty one, or one that holds only `.git`, such as
a clone of an empty repository. `amber new` refuses any other target, also with `-y`,
and leaves it as it is.

`amber new` runs Minecart by default. It writes exact root dependency pins,
a `shard.lock` with SHA-256 checksums, `.minecart-policy.yml`, and `.claude/`
assistant files, plus each dependency's guides, then installs the Claude Code
and Codex hooks and prints an `amber doctor` summary. Pass `--skip-agent-setup`
to leave out Amber's agent files. With `--no-deps`, the first Minecart install and
its assistant files are deliberately deferred; run `minecart install
--strict-pinning` and `minecart assistant init` before frozen installs.

Since 2.0.35, `amber new` also starts a Git repository when Git is installed,
unless the app already has one or a repository above it tracks its `shard.yml` or
would let you add it.
The first commit is yours, from the app's folder:

```bash
git add -- .
git status
git commit -m "New Amber app" -- .
```

Pass `--skip-git` to start none. When Git is missing, fails or cannot read a
repository, the app is still made, and a warning says what to run unless
`--skip-git` is given. Amber checks neither history nor objects of a repository;
`git fsck` does. With no `.git` in the app's folder or above it, Codex runs Amber's
checks only when you start it in the app's own folder, and `codex exec` needs
`--skip-git-repo-check`.

TLS is opt-in: a generated app links no OpenSSL. Pass `--tls` when the app
serves HTTPS itself (`server.ssl`) or sends mail over SMTP STARTTLS; it adds
`require "amber/tls"` to `config/application.cr`.
`amber watch` recompiles assets before the application whenever an ECR template
or a file under `app/assets/` changes. Open `http://127.0.0.1:3000`.

The web template is deliberately small:

- Amber from `amberframework/amber`, pinned to `2.0.0-rc.1` by commit
  (`a946d294d17d771972dc0da7dd67af58824d6748`), with its macOS and Linux checksum (`sha256-v2:b8b2a313696e8dd1c81262dadac9eee9be600aabcec67a7d7ecc11b376499b03`) checked in `shard.lock`
- ECR views (Slang and Kilt are not supported in Amber V2)
- typed development, test, and production YAML
- branded homepage, controller spec, and fingerprinted CSS, JavaScript, SVG,
  font, image, and general static-file support
- a browser-native import map with a local JavaScript module entry point
- Grant `v0.32.6`, Gemma `v0.8.2`, and asset_pipeline `v0.45.0`, pinned by commit and checked
  in `shard.lock` the same way, so the built app links no PCRE2; built with
  `-Dwithout_zlib -Dwithout_openssl`, it also links no libz and no OpenSSL
- `src/<app>.cr` applies `logging.severity` from the environment file to
  `Log` at boot (`Amber.settings.logging.apply_severity_to_log`)
- Grant ORM, Grant-powered migration commands (Micrate `.sql` files and history), and the selected database driver
- SQLite by default, so the first persisted feature needs no database server

The `-d pg|mysql|sqlite` option selects the generated driver, connection, and
development/test URLs. SQLite is the default; PostgreSQL and MySQL expect their
respective local servers or a `DATABASE_URL`.

SQLite apps run on Grant's own SQLite engine, written in Crystal, so the app
links no C SQLite library, and its database files open in the `sqlite3` tool.
To run an app on the system's C SQLite library instead, change one line in
`config/database.cr`:

```crystal
require "grant/adapter/sqlite" # was: require "grant/adapter/sqlite/grant_engine"
```

The database files stay the same, so switching either way keeps your data.

### Static assets: source versus generated output

Write application-owned files in these directories:

```text
app/assets/
├── stylesheets/  # CSS; starter entry: app.css
├── javascript/   # browser modules; starter entry: app.js
├── images/       # SVG, PNG, JPEG, WebP, AVIF, and icons
├── fonts/        # WOFF, WOFF2, TTF, and OTF
└── files/        # PDFs, web manifests, and other downloads
```

Run the compiler after an authored asset changes outside watch mode:

```bash
amber assets build
amber assets check
```

The build fingerprints every file into `public/assets/`, rewrites local CSS and
JavaScript references, writes SRI and response metadata to
`public/assets/manifest.json`, and creates deterministic gzip siblings for
compressible files. `public/assets/` is generated and gitignored; do not edit or
commit it. Keep stable root files such as `public/robots.txt` in `public/`.

In `src/views/layouts/application.ecr`, resolve authored logical names through
`stylesheet_link_tag`, `javascript_importmap_tag`, `image_tag`, and
`favicon_tag`. In CSS, references are relative to that CSS source file; for
example, `app/assets/stylesheets/app.css` uses
`url("../images/amber-crystal.svg")`. The compiler replaces that reference with
the image's fingerprinted URL.

Create the first complete resource and its database table:

```bash
amber generate scaffold Pet name:string:required species:string:required adopted:bool
amber database migrate
AMBER_ENV=test amber database migrate
crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later
amber watch
```

The generator writes the Grant model to `src/models/pet.cr`, the request schema
to `src/schemas/pet_schema.cr`, the controller to
`src/controllers/pet_controller.cr`, ECR views to `src/views/pet/`, a Micrate
SQL migration to `db/migrations/`, and the resource route to `config/routes.cr`.

To include a photo, add `photo:file` to the scaffold command above before
running it. Open `/pets/new`, choose a file, and save. The Pet page shows
PNG, JPEG, GIF, and WebP images and links to PDF downloads. Gemma checks
the file's bytes and accepts up to 10,000,000 bytes. Use `photo:file:required`
to require a photo when creating a pet. On edit, leave the input empty to
keep the file, select a replacement, or check **Remove photo**.

The `file` type also works with `amber generate model`. Keep `uploads/` on
persistent storage outside `public/`. A file scaffold needs exactly one
line `routes :web do` in `config/routes.cr`, for a group without a prefix. To restrict
access, change the controller's `record_for_visitor` method, scope the list in `index`
to the same visitor, and take that list out of the page cache, which all visitors
share; the comment above `index` says how. Every record action
uses that method, including show before it checks the cache, each file read,
edit, update, the form after a refused update, and destroy. Add fields to existing
resources with `amber generate migration` and update their code by hand.

## Build a release binary

`amber build` compiles the first `targets:` entry in `shard.yml` into `bin/`
with crystal-alpha in release mode, after compiling `app/assets/`:

```bash
amber build                          # portable: runs on every supported chip
amber build --target-tier x86-64-v3  # tuned for a known deploy CPU
amber build --list-target-tiers      # every tier and the machines it fits
amber build --dry-run                # print the compiler command only
```

The default tier, `portable`, keeps crystal-alpha's own target, so one binary
runs on every supported chip and picks per-chip kernels at startup. When you
know the machine you deploy to, name its tier and the compiler tunes the whole
program for that CPU:

| Tier | Compiler flag | Machines |
|---|---|---|
| `portable` | (default target) | Every supported chip |
| `x86-64-v2` | `--mcpu x86-64-v2` | x86-64 with SSE4.2 and POPCNT: Intel Nehalem and later, AMD Bulldozer and later |
| `x86-64-v3` | `--mcpu x86-64-v3` | x86-64 with AVX2, BMI2 and FMA: Intel Haswell and later, AMD Zen and later |
| `x86-64-v4` | `--mcpu x86-64-v4` | x86-64 with AVX-512 F/BW/DQ/VL: Intel Xeon Skylake-SP and later, AMD EPYC Zen 4 and later |
| `neoverse-v1` | `--mcpu neoverse-v1` | AWS Graviton3 and Graviton3E |
| `neoverse-n2` | `--mcpu neoverse-n2` | Azure Cobalt 100, GitHub `ubuntu-24.04-arm` runners, Alibaba Yitian 710 |
| `neoverse-v2` | `--mcpu neoverse-v2` | AWS Graviton4, NVIDIA Grace, Google Axion |
| `apple-m1` | `--mcpu apple-m1` | Apple M1 and every later Apple silicon Mac |
| `apple-m4` | `--mcpu apple-m4` | Apple M4 and later only |

A tuned binary runs only on its tier's machines and later ones, so build it on
a machine of the same architecture (your deploy host or CI). `amber build`
stops with an error when the tier's architecture differs from the machine it
runs on, and an unknown tier name prints the valid ones. To set the tier for
every build of an app, add it to `.amber.yml`; `--target-tier` overrides it:

```yaml
build:
  target_tier: neoverse-v2
```

## The loop

```mermaid
flowchart LR
  A["amber new<br/>app, pins, agent hooks"] --> B["amber generate<br/>model, scaffold, migration"]
  B --> C["amber database<br/>migrate, seed"]
  C --> D["amber watch<br/>rebuild and restart"]
  D --> B
  A -.-> E["amber doctor<br/>is it ready?"]
  classDef amber fill:#FFF0D7,stroke:#A93D08,color:#211914
  classDef accent fill:#A93D08,stroke:#A93D08,color:#FFF9EF
  class A,B,C,D amber
  class E accent
```

## Commands

| Command | Status | Purpose |
|---|---|---|
| `amber new APP --type web` | Supported | Create a web application with the Amber V2 release candidate |
| `amber watch` | Supported | Rebuild and restart during development |
| `amber build` | Supported | Build the release binary with crystal-alpha; `--target-tier` tunes it for a known deploy CPU |
| `amber routes` | Supported | `amber routes` lists the routes written in `config/routes.cr` as plain declarations, and names, with its line, each piece of code it could not read. It leaves out by design: pipelines, `plug`, constants, `Amber.env.x?`, conditions of macros, and what a `require` of a shard brings in. Use `amber routes --check` to audit the compiled application's route table. `--check` exits 1 when a route can never be reached and 2 when the audit could not run (needs Amber 2.0.0-beta.18) |
| `amber pipelines` | Supported | Inspect configured pipelines |
| `amber generate` | Mixed | Model, scaffold, migration, and core generators supported; auth and API preview |
| `amber database` | Supported | Apply, roll back, inspect, redo, and seed the generated database |
| `amber assets build` | Supported | Fingerprint `app/assets/` into generated `public/assets/` output |
| `amber assets check` | Supported | Verify manifest, bytes, integrity, MIME, and compressed output without changing it |
| `amber new APP --type native` | Preview | Outside the release candidate’s platform guarantees |
| `amber new APP --type game` | Preview | Co-op browser game on the [Amber Game Kit](https://github.com/amberframework/amber_game_kit); see the [game guide](docs/guides/game.md) |
| `amber setup:lsp` | Available | Register only the project-local Claude `amber-lsp` plugin |
| `amber setup:agent` (`amber agent`) | Available | Set up Claude Code and Codex in any Crystal project |
| `amber doctor` | Available | Check LSP readiness, hook trust, ignore rules, and API lookup status |

Run `amber --help` or `amber COMMAND --help` for command syntax. The detailed
[web-app walkthrough](docs/BETA_WEB_APP.md) and
[generator table](docs/GENERATOR_SUPPORT.md) define what is release-gated.

## Update and troubleshoot

Update as shown under [Homebrew on macOS or Linux](#homebrew-on-macos-or-linux), then
check which `amber` runs:

```bash
type -a amber
amber --version
```

If an older Amber V1 executable appears first, remove or rename it or put the
new installation directory earlier in `PATH`. On macOS, include
`otool -L "$(command -v amber)"` in install bug reports; release binaries must
not require the retired `openssl@1.1` library.

Report CLI, template, or binary problems at
<https://github.com/amberframework/amber_cli/issues>. Include OS/architecture,
`crystal --version`, `amber --version`, install method, command, and complete
output.

## Agent tooling for any Crystal project

`amber-lsp` and `amber setup:agent` help Claude Code and Codex write Crystal
that compiles the first time. They work in Amber V2 apps, plain Crystal apps,
and Crystal shards. From the project root:

```bash
amber setup:agent   # install Claude Code and Codex hooks and the amber-lsp plugin
amber doctor        # confirm the setup, binary checksum, and agent trust
```

The agent then looks up each library method before calling it:

```bash
amber-lsp lookup 'Dir.mkdir_p'      # class method
amber-lsp lookup 'String#split'     # instance method
crystal-alpha build src/my_app.cr 2>&1 | amber-lsp hint
```

Lookup answers from the project's own code, every shard in `lib/`, and the
Crystal standard library. In Amber V2 apps, edits are also checked against the
Amber rules. `amber new` runs `setup:agent` automatically; run it again after
upgrading. Commit the generated `.amber/`, `.claude/settings.json`, and
`.codex/hooks.json` so clones and worktrees share the setup.

The [agent tooling guide](docs/guides/ai-assistants.md) covers trust prompts,
what each hook does, every `amber-lsp` command, API cards for library authors,
and troubleshooting.

## Contributing

```bash
minecart install --frozen
crystal-alpha tool format --check src spec
crystal-alpha spec
```

Linux CI measures line coverage in two parallel jobs. Both build the full debug program. One runs the CLI examples and the other runs the LSP examples. The final job verifies the example and line inventories, combines the hits, and checks both floors. `.coverage-floor` applies outside `src/amber_lsp/` and `.coverage-floor-amber-lsp` applies within it. Run `scripts/coverage.sh` locally for one full run with the same scopes by setting `COVERAGE_PART="src/amber_lsp/ .coverage-floor-amber-lsp"`. If a report is missing, rerun the whole workflow so both reports come from the same attempt. Raise each floor when coverage rises.

Amber CLI follows [Amber's contributor process](https://github.com/amberframework/amber_cli/blob/main/.github/CONTRIBUTING.md). Discuss your plan on the issue and link it from your pull request. [Questions and help](https://github.com/amberframework/amber_cli/blob/main/.github/SUPPORT.md) go to Discord or Discussions, and [security problems](https://github.com/amberframework/amber_cli/blob/main/.github/SECURITY.md) go to private reporting.

[MIT license](https://github.com/amberframework/amber_cli/blob/main/LICENSE)

<p align="center">
<a href="https://amberframework.org">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/amber-lockup-dark.svg">
  <img src="docs/brand/amber-lockup-light.svg" height="64" alt="Amber Framework">
</picture>
</a>
</p>
