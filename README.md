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

Amber CLI is the standalone command-line companion for Amber V2. CLI `2.0.29`
creates the supported Amber `2.0.0-beta.23` ECR web application and includes
development, generator, database, and LSP tooling. New web and native apps
require Crystal 1.22 or later in the 1.x series. Its agent tooling also
works in plain Crystal apps and shards; see
[Agent tooling](#agent-tooling-for-any-crystal-project).

Amber V2 is a beta. The release-gated path is a web application on Apple
Silicon macOS, x86_64 Linux, or ARM64 Linux. Windows x86-64 passes the complete
generated-app smoke in CI, but has no release archive yet, and its `shard.lock`
checksums differ from those written on macOS and Linux. See
[Generator support](docs/GENERATOR_SUPPORT.md) before relying
on authentication, API-resource, or native output.

**New to Amber V2? Start with the [onboarding guide](docs/ONBOARDING.md).** It goes from a bare machine to an app with verified dependencies and the rules active.

## Install

Prerequisites: Homebrew 7 or newer and Git. The formula installs Crystal and
Minecart. The default web app uses SQLite and links the system's C SQLite
library: macOS includes it, and Linux needs one package, listed in
[SQLite library](#sqlite-library).

### Homebrew on macOS or Linux

Tap the compiler and Amber taps, trust the three formulae the install loads,
pin both taps to their reviewed commits, then install:

```bash
brew tap crimson-knight/agent-crystal
brew tap amberframework/amber_cli
brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli
git -C "$(brew --repo crimson-knight/agent-crystal)" fetch origin &&
  git -C "$(brew --repo crimson-knight/agent-crystal)" checkout --detach bdd8c299845d12081905f70615ce25641568e656 &&
  git -C "$(brew --repo amberframework/amber_cli)" fetch origin &&
  git -C "$(brew --repo amberframework/amber_cli)" checkout --detach 4ce433bb47c855afa7a660e4e5f48b9ff5b4bc4e &&
  HOMEBREW_NO_AUTO_UPDATE=1 brew install amberframework/amber_cli/amber_cli
amber --version
minecart --version
```

The trust line lets Homebrew load the compiler and Minecart formulae that
`amber_cli` depends on. The two checkouts pin each tap to the reviewed formula
commit that the [onboarding guide](docs/ONBOARDING.md) also uses, and
`HOMEBREW_NO_AUTO_UPDATE=1` keeps Homebrew from moving them before the install.
The `&&` chain stops before the install if a fetch or checkout fails. The
reviewed tap commit can trail the newest CLI release; the onboarding guide
lists the versions it installs.

The single install command brings `amber`, `amber-lsp`, Minecart, Crystal, and
libpq, which provides `psql`. The tap commit fixes formula
content and source-archive SHA-256 values. Homebrew-core dependency versions
are selected by the installed core catalog, not pinned by this tap.

### Direct release archive

The CLI `2.0.29` release has `darwin-arm64`, `linux-x86_64`, and
`linux-arm64` binary archives. A direct archive does not install Minecart or
the native dependencies, so Homebrew is the beginner path. The `amber` binary
loads the system's C SQLite library when it starts: macOS includes it, and Linux
needs `libsqlite3-0` on Debian and Ubuntu, or `sqlite-libs` on Fedora. Windows
x86-64 has no release archive.

```bash
version=v2.0.29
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
crystal spec
crystal build src/my_app.cr -o bin/my_app
amber watch
```

`amber new` runs Minecart by default. It writes exact root dependency pins,
a `shard.lock` with SHA-256 checksums, `.minecart-policy.yml`, and `.claude/`
assistant files, plus each dependency's guides, then installs the Claude Code and Codex hooks and prints an
`amber doctor` summary. Commit the generated files. With `--no-deps`, the first
Minecart install and assistant setup are deliberately deferred; run `minecart
install --strict-pinning` and `minecart assistant init` before frozen installs. Pass `--skip-agent-setup` to generate
the app without the agent files.
TLS is opt-in: a generated app links no OpenSSL. Pass `--tls` when the app
serves HTTPS itself (`server.ssl`) or sends mail over SMTP STARTTLS; it adds
`require "amber/tls"` to `config/application.cr`.
`amber watch` recompiles assets before the application whenever an ECR template
or a file under `app/assets/` changes. Open `http://127.0.0.1:3000`.

The web template is deliberately small:

- Amber from `amberframework/amber`, pinned to `2.0.0-beta.23` by commit
  (`b37647a91a07579e1511824c72e21ab250b0aded`), with its checksum (`sha256-v2:2e68a54f6ea1c5f19c04f82d2cf22ba333ac4a92435cc73cfbf3d9a6930fd3b7`) checked in `shard.lock`
- ECR views (Slang and Kilt are not supported in Amber V2)
- typed development, test, and production YAML
- branded homepage, controller spec, and fingerprinted CSS, JavaScript, SVG,
  font, image, and general static-file support
- a browser-native import map with a local JavaScript module entry point
- Grant `v0.32.1` and asset_pipeline `v0.44.2`, pinned by commit and checked
  in `shard.lock` the same way, so the built app links no PCRE2; built with
  `-Dwithout_zlib -Dwithout_openssl`, it also links no libz and no OpenSSL
- `src/<app>.cr` applies `logging.severity` from the environment file to
  `Log` at boot (`Amber.settings.logging.apply_severity_to_log`)
- Grant ORM, Grant-powered migration commands (Micrate `.sql` files and history), and the selected database driver
- SQLite by default, so the first persisted feature needs no database server

The `-d pg|mysql|sqlite` option selects the generated driver, connection, and
development/test URLs. SQLite is the default; PostgreSQL and MySQL expect their
respective local servers or a `DATABASE_URL`.

### SQLite library

A new SQLite app runs on the system's C SQLite library, version 3.24 or newer.
Install its development files on every machine that builds the app:

| System | Command |
|---|---|
| macOS | Included with the Xcode command line tools (`xcode-select --install`) |
| Debian, Ubuntu | `sudo apt-get install libsqlite3-dev` |
| Fedora | `sudo dnf install sqlite-devel` |
| Alpine | `sudo apk add sqlite-dev` |
| Windows | `vcpkg install sqlite3:x64-windows`, with its `lib` folder in `CRYSTAL_LIBRARY_PATH` and its `bin` folder in `PATH` |

A machine that only runs the built app needs `libsqlite3-0` on Debian and Ubuntu,
or `sqlite-libs` on Fedora and Alpine.

Grant also ships its own SQLite engine, written in Crystal, which needs no C
library. To opt in, change one line in `config/database.cr`:

```crystal
require "grant/adapter/sqlite/grant_engine" # was: require "grant/adapter/sqlite"
```

The C library is the default because Grant's engine has open bugs that can lose
or duplicate rows
([grant#351](https://github.com/crimson-knight/grant/issues/351),
[grant#352](https://github.com/crimson-knight/grant/issues/352)).

Apps generated by CLI versions 2.0.19 through 2.0.28 require Grant's engine. To
move one to the C library, install the library above and change the line back to
`require "grant/adapter/sqlite"`. The database files stay the same in both
directions, so your data stays in place.

`amber database` ran on Grant's engine in the same CLI versions, for every SQLite
app. It runs on the C library since 2.0.29, so upgrade the CLI too, then
[check the databases](docs/sqlite-check-and-repair.md) those versions wrote.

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
crystal spec
amber watch
```

The generator writes the Grant model to `src/models/pet.cr`, the request schema
to `src/schemas/pet_schema.cr`, the controller to
`src/controllers/pet_controller.cr`, ECR views to `src/views/pet/`, a Micrate
SQL migration to `db/migrations/`, and the resource route to `config/routes.cr`.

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
| `amber new APP --type web` | Supported | Create the beta web application |
| `amber watch` | Supported | Rebuild and restart during development |
| `amber build` | Supported | Build the release binary with crystal-alpha; `--target-tier` tunes it for a known deploy CPU |
| `amber routes` | Supported | Inspect application routes; `--check` exits 1 when a route can never be reached and 2 when the audit could not run (needs Amber 2.0.0-beta.18) |
| `amber pipelines` | Supported | Inspect configured pipelines |
| `amber generate` | Mixed | Model, scaffold, migration, and core generators supported; auth and API preview |
| `amber database` | Supported | Apply, roll back, inspect, redo, and seed the generated database |
| `amber assets build` | Supported | Fingerprint `app/assets/` into generated `public/assets/` output |
| `amber assets check` | Supported | Verify manifest, bytes, integrity, MIME, and compressed output without changing it |
| `amber new APP --type native` | Preview | Not part of the beta platform guarantee |
| `amber new APP --type game` | Preview | Co-op browser game on the [Amber Game Kit](https://github.com/amberframework/amber_game_kit); see the [game guide](docs/guides/game.md) |
| `amber setup:lsp` | Available | Register only the project-local Claude `amber-lsp` plugin |
| `amber setup:agent` (`amber agent`) | Available | Set up Claude Code and Codex in any Crystal project |
| `amber doctor` | Available | Check LSP readiness, hook trust, ignore rules, and API lookup status |

Run `amber --help` or `amber COMMAND --help` for command syntax. The detailed
[web-app walkthrough](docs/BETA_WEB_APP.md) and
[generator table](docs/GENERATOR_SUPPORT.md) define what is release-gated.

## Update and troubleshoot

```bash
HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade amberframework/amber_cli/amber_cli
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
crystal build src/my_app.cr 2>&1 | amber-lsp hint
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

Line coverage of `src/` is measured with kcov on Linux in CI (`scripts/coverage.sh`), in one run with two floors: `.coverage-floor` holds the CLI's floor (`src/` outside `src/amber_lsp/`) and `.coverage-floor-amber-lsp` holds amber-lsp's (`src/amber_lsp/`). A pull request that drops either below its floor fails; raise a floor when its coverage rises.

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
