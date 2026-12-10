# Start here: the Amber V2 toolchain

This page takes a new developer from a bare machine to an Amber V2 app with
checksum-verified dependencies, and with editor and coding-assistant rules active
from the first edit, on Apple Silicon macOS and Linux. The tap commits below install
Amber CLI 2.0.25 with Minecart 2025.11.25.10 and Crystal Alpha 1.22.3-incremental-10;
apps it creates start on Amber 2.0.0-beta.21. [Upgrade an existing app](#upgrade-an-existing-app)
moves an older app to the same releases.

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

You need [Homebrew](https://brew.sh) 7 or newer and Git. This pins both taps, the
compiler's and the CLI's, to reviewed formula commits, so everyone on the team gets
the same versions. Homebrew checks each download against the SHA-256 in its formula:

```bash
brew tap crimson-knight/agent-crystal
brew trust --tap crimson-knight/agent-crystal
compiler_tap_path="$(brew --repo crimson-knight/agent-crystal)"
git -C "$compiler_tap_path" fetch origin
git -C "$compiler_tap_path" checkout --detach 0f9253ae5b38c046ae06eebb09461812cb59d69a

brew tap amberframework/amber_cli
brew trust --tap amberframework/amber_cli
tap_path="$(brew --repo amberframework/amber_cli)"
git -C "$tap_path" fetch origin
git -C "$tap_path" checkout --detach 3514efee814ac622976c8e722f364cc6566f9760
HOMEBREW_NO_AUTO_UPDATE=1 brew install amberframework/amber_cli/amber_cli
```

Check the result:

```bash
amber --version          # Amber CLI v2.0.25
amber-lsp --version      # amber-lsp 1.0.0 (amber_cli 2.0.25, commit c79da832e4b0)
minecart --version       # Minecart 2025.11.25.10
brew list --versions agent-crystal   # agent-crystal 1.22.3-incremental-10
```

## 2. Create an app

```bash
amber new my_app --type web -y
cd my_app
amber doctor
```

`amber new` pins every dependency, writes a `shard.lock` with SHA-256 checksums,
installs the assistant guides and connects Claude Code and Codex to `amber-lsp`.
SQLite is the default database, and it needs no server. Pass `-d pg` or `-d mysql`
to choose another.

Commit everything it generated, including `shard.lock`, `.minecart-policy.yml`,
`.amber/`, `.claude/` and `.codex/`, so every clone gets the same setup.

`amber doctor` ends with exit 0 when the project is ready. It names the fix for
each item it reports. On a new project it asks you to open it once in Claude Code
and accept the trust prompt. For Codex, trust `.codex/hooks.json`.

It also prints one `[WARN]` line: Crystal Alpha 1.22.3-incremental-10 cannot yet document
Mica 0.10.3, so `amber-lsp lookup` has no index for Mica, Amber and the app itself.
Lookups of the standard library and the other shards work. The warning does not
change the doctor exit code.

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

Everyone on the team uses Minecart 2025.11.25.9 or newer; the tap commit above
installs 2025.11.25.10. An older Minecart reports a checksum mismatch on this `shard.lock`.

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

The generated hooks do this for you. Each session starts with the rules, each
Crystal edit is formatted and checked, and the project builds when the assistant
stops. Each dependency's guides are in `.claude/skills/`.

### In another editor

Point your editor's language server client at the `amber-lsp` command for `.cr`
files; it speaks LSP over standard input and output. It provides diagnostics, hover,
go-to-definition and workspace symbols. It has no autocomplete yet.

## 5. Accept XML with Mica

Amber links no XML library and answers XML requests with `415` until an app opts in.
Mica comes with Amber 2.0.0-beta.20 and newer, so `shard.yml` needs no entry for it;
the app from steps 2 to 4 starts on Amber 2.0.0-beta.21. Register Mica's XML reader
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
- Amber V2 is a beta. See [Generator support](GENERATOR_SUPPORT.md) for which
  generators are release-gated and which are previews.

## Upgrade an existing app

Pin the release commits and move the lock. If `shard.yml` lists `mica` or `beryl`, pin
them by commit too: `mica` to `commit: 2bda8a6de14afd9f390928a2a117d8fa136f529c # v0.10.3`
and `beryl` to `commit: 9a21a4b6ec97c81e07bc89ec1089742b19578eb5 # v0.2.10`. The update line
always moves `mica`, which Amber depends on; add `beryl` to it if `shard.yml` lists it. A MySQL app also moves `mysql`
(`github: crimson-knight/crystal-mysql`) to
`commit: a7f8bf8ca865783a8a8faa7c207ab5a13a2d09ee # v0.21.1` and adds `mysql` to the
`minecart update` line:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    commit: 19ee27724652306fc28453f621a4110aaa3c56d1 # v2.0.0-beta.21
  grant:
    github: crimson-knight/grant
    commit: 4f8363ecfa22504dafa618554ec7b0a61ce9a5a3 # v0.31.2
  asset_pipeline:
    github: amberframework/asset_pipeline
    commit: 86e3170302421fbb0d9f91a0f570f6940079cb49 # v0.42.1
```

```bash
minecart update amber grant asset_pipeline mica
grep -A3 '^  amber:' shard.lock   # checksum: sha256-v2:953a523467bd9427ef1cb2545c6d2cc60b2cb5ddb6e12cf8ea4585af7f3203d2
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
[beta.21](https://github.com/amberframework/amber/releases/tag/v2.0.0-beta.21).
