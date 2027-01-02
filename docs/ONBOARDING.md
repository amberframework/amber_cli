# Start here: the Amber V2 toolchain

This page takes a new developer from a bare machine to an Amber V2 app with
checksum-verified dependencies, and with editor and coding-assistant rules active
from the first edit, on Apple Silicon macOS and Linux. New web and native apps use
the Amber V2 release candidate pinned by the CLI. To move an app you already have, follow
[Upgrade an existing app](#upgrade-an-existing-app).

## What you get

| Tool | What it does | How it arrives |
|---|---|---|
| `amber` | Generates, runs and migrates apps | Homebrew formula |
| `amber-lsp` | Language server, API lookup and rule checks | Same formula |
| `minecart` | Installs dependencies and verifies their checksums | Dependency of the formula |
| Crystal Alpha (`crystal-alpha`) | Compiles the app, with incremental builds | Dependency of the formula |
| Amber V2 | The framework, its rule pack and its guides | Pinned in each new app |
| Grant | The ORM and its tenancy rule pack; also runs migrations for `amber database` | Pinned in each new app |
| Asset Pipeline | CSS, JavaScript and image assets | Pinned in each new app |
| Mica | XML request bodies, when an app turns them on | Comes with Amber 2.0.0-beta.20 and newer |

## 1. Install the tools

You need [Homebrew](https://brew.sh) 7 or newer and Git. These lines install the
released tools. On macOS 15, Homebrew builds Crystal Alpha, Minecart and Amber CLI
first, which took about 15 minutes in our run. Homebrew checks each download against
the SHA-256 in its formula:

```bash
brew tap crimson-knight/agent-crystal
brew tap amberframework/amber_cli
brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli
brew install amberframework/amber_cli/amber_cli
```

Check the result:

```bash
amber --version          # Amber CLI v2
amber-lsp --version      # amber_cli 2
minecart --version       # Minecart 2025
brew list --versions agent-crystal   # agent-crystal 1.22
```

Your numbers go on from there: the newest ones are on the
[releases page](https://github.com/amberframework/amber_cli/releases). Installed the
tools earlier? The [README](../README.md#homebrew-on-macos-or-linux) shows how to update.

## 2. Create an app

```bash
amber new my_app --type web -y
cd my_app
amber doctor
```

`amber new` pins every dependency, writes a `shard.lock` with SHA-256 checksums,
installs the assistant guides and connects Claude Code and Codex to `amber-lsp`.
Since 2.0.35, it also starts a Git repository when Git is installed, unless the app
already has one or a repository above it tracks its `shard.yml` or would let you add it. When Git
fails, a warning says what to run, unless `--skip-git` is given; that option starts
no repository.
SQLite is the default database, and it needs no server. Pass `-d pg` or `-d mysql`
to choose another.

Nothing is committed yet. Commit everything it generated, including
`shard.lock`, `.minecart-policy.yml`, `.amber/`, `.claude/` and `.codex/`, so
every clone gets the same setup.

`amber doctor` ends with exit 0 when the project is ready. It names the fix for
each item it reports. On a new project it asks you to open it once in Claude Code
and accept the trust prompt. Open the app root in Codex and trust
`.codex/hooks.json`. With no `.git` in the app's folder or above it, start Codex in
the app's own folder: from a subfolder it finds Amber's checks only in a Git
repository.

`amber-lsp lookup` indexes Mica, Amber and the app itself along with the
standard library.

## 3. Run it

```bash
amber generate scaffold Pet name:string:required species:string:required adopted:bool
amber database migrate
AMBER_ENV=test amber database migrate
crystal-alpha spec
amber watch
```

Open <http://127.0.0.1:3000/pets/new>.

Teammates who clone the app run one command to install exactly what the lock says:

```bash
minecart install --frozen
```

Everyone on the team uses Minecart 2025.11.25.9 or newer, which the install above
brings. An older Minecart reports a checksum mismatch on this `shard.lock`.

## 4. See the rules work

Amber ships its rules with the framework, and they apply with no setup. Print the
rules for your project:

```bash
amber-lsp context
```

Check a file by hand:

```bash
amber-lsp --check src/controllers/pet_controller.cr
```

| Rule | Severity | What it asks for |
|---|---|---|
| `amber/models-inherit-grant` | Error | Models inherit from `Grant::Base` |
| `amber/security-headers-pipe` | Error | `Amber::Pipe::SecurityHeaders` |
| `amber/views-are-ecr` | Error | ECR views |
| `amber/json-perimeter` | Warning | Payloads parsed into `JSON::Serializable` types |
| `amber/narrow-nil` | Warning | `if value = maybe`, or a named error |
| `amber/output-through-log` | Warning | `Log.info { "message" }` |
| `grant/*` | Error or warning | Tenant-scoped queries, when the app uses tenancy |

These sit alongside the built-in checks for controllers, routes, schemas, jobs,
mailers, sockets, file names and type signatures. Turn off a rule or change its
severity in `.amber-lsp.yml`.

Before calling a library method, look it up. The answer comes from the source your
project actually compiles against:

```bash
amber-lsp lookup 'Grant::Base.where'
amber-lsp lookup 'String#split'
```

### In Claude Code and Codex

After a Crystal edit, the assistant receives warnings from the formatter
and `amber-lsp`. Errors ask for a repair. At Stop, one compiler pass checks
the entry file. In a web app it also checks every Crystal file under `src/`,
including new files the app has yet to require. A successful Stop build
prints nothing, even when the compiler warns.

If the first Stop build fails, the hook sends the assistant back once with
the compiler's errors. A failed build at a later stop ends the turn. The
hook sends the agent program a command to print the current errors.
`codex exec` omits that message, so run
`sh .amber/amber-agent-hook errors` from the app root.

Run `crystal-alpha spec` for tests. See the
[agent guide](guides/ai-assistants.md) for command permissions and optional
continuous builds. Each dependency's guides are in `.claude/skills/`.

### In another editor

Point your editor's language server client at the `amber-lsp` command for `.cr`
files; it speaks LSP over standard input and output. It provides diagnostics, hover,
go-to-definition and workspace symbols. It has no autocomplete yet.

## 5. Accept XML with Mica

Amber links no XML library and answers XML requests with `415` until an app opts in.
Mica comes with Amber 2.0.0-beta.20 and newer, so `shard.yml` needs no entry for it.
Register Mica's XML reader
in `config/initializers/request_body_parsers.cr`:

```crystal
require "mica/xml/fields"

{"application/xml", "text/xml"}.each do |media_type|
  Amber::Schema::Parser::ParserRegistry.register_body_parser(media_type) do |body|
    Mica::XML::Fields.read(body)
  end
end
```

## 6. Before production

- Build with `mkdir -p bin && crystal-alpha build src/my_app.cr --release -o bin/my_app`.
- Behind a load balancer or reverse proxy, list it in `server.trusted_proxies`.
  Amber reads the client address and scheme only from listed proxies.
- New apps plug `Amber::Pipe::SecurityHeaders` into the web, static and API
  pipelines. Tune it in the `security_headers` settings section.
- Run `openssl rand -hex 32` once and set the result as
  `AMBER_SERVER_SECRET_KEY_BASE`, the same value for every process and host.
  Amber signs login cookies with it.
- Set `AMBER_ENV=production` and run `amber database migrate` as a release step.
- Amber V2 is a release candidate. See [Generator support](GENERATOR_SUPPORT.md) for which
  generators are release-gated and which are previews.

## Upgrade an existing app

If your app keeps its data in SQLite, follow the
[SQLite upgrade steps](releases/2.0.31.md) before running migrations or starting the app.

Set `crystal: ">= 1.22.0, < 2.0"` in `shard.yml`. Keep `config/environments/production.yml`
or its encrypted counterpart in production. Pin the release commits and move the lock.
If `shard.yml` lists `mica` or `beryl`, pin
them by commit too: `mica` to `commit: 6ca707ab9a78413087b37b6c9863f72c37ccea9c # v0.10.6`
and `beryl` to `commit: af2e750604e45348df12811db25b1655908d11b4 # v0.2.14`. The update line
always moves `mica`, which Amber depends on; add `beryl` to it if `shard.yml` lists it. A MySQL app also moves `mysql`
(`github: crimson-knight/crystal-mysql`) to
`commit: afe68eb535ab65347aaf4ad1b46409a05f6214d5 # v0.22.2` and adds `mysql` to the
`minecart update` line:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    commit: a946d294d17d771972dc0da7dd67af58824d6748 # v2.0.0-rc.1
  grant:
    github: crimson-knight/grant
    commit: 2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2 # v0.32.6
  asset_pipeline:
    github: amberframework/asset_pipeline
    commit: f585e791b462632c8d71d28c6afc1273b2b0d1ba # v0.45.0
```

```bash
minecart update amber grant asset_pipeline mica
grep -A3 '^  amber:' shard.lock   # checksum: sha256-v2:b8b2a313696e8dd1c81262dadac9eee9be600aabcec67a7d7ecc11b376499b03
amber setup:agent
```

An app that serves HTTPS itself (`server.ssl`) or sends mail with mailer
`use_tls` adds `require "amber/tls"` right after `require "amber"` in
`config/application.cr`. TLS is opt-in from Amber 2.0.0-beta.15; without that
line such an app stops at start with `Amber::Exceptions::TLSNotCompiledIn`.

`git-tree:` entries already in your lock keep verifying, and Minecart prints a
notice about them. Since 2025.11.25.9, Minecart stops on a folder in `lib/` that
`shard.lock` does not pin, and names it. Remove that folder and install again.

Then read the release notes of each release you pass, such as
[Amber 2.0.0-rc.1](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1).
