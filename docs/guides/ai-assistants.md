# Agent tooling for Crystal projects

Amber CLI ships three tools for coding agents such as Claude Code and Codex:

- **`amber-lsp`** answers API questions from your project's real code: its
  own source, every shard in `lib/`, and the Crystal standard library. It also
  runs as a language server for editors.
- **`amber setup:agent`** connects Claude Code and Codex to `amber-lsp` in one
  project. It installs hooks that tell the agent to look methods up before it
  calls them, and that hold back Crystal edits until the tooling is ready.
- **`amber mcp serve`** lets agents create Amber apps, run the generators, list
  routes and read the bundled documentation over the Model Context Protocol. See
  [Serve Amber's tools over MCP](#serve-ambers-tools-over-mcp).

The first two work in any Crystal project, without an Amber app:

| Project | API lookup and compiler hints | Edit gate and formatting | Amber V2 rule checks |
|---|---|---|---|
| Amber V2 app | Yes | Yes | Yes, plus library rule packs |
| Plain Crystal app (`crystal init app`) | Yes | Yes | Not applicable |
| Crystal shard (`crystal init lib`) | Yes | Yes | Not applicable |

## Install

```bash
brew tap crimson-knight/agent-crystal
brew tap amberframework/amber_cli
brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli
brew install amberframework/amber_cli/amber_cli
amber --version
amber-lsp --version
```

Homebrew installs `amber`, `amber-lsp`, the checksum file that the hooks
verify `amber-lsp` against, the bundled Crystal API card, Crystal, and
Minecart. The trust line lets Homebrew load the compiler and Minecart
formulae that `amber_cli` depends on. See the
[README](../../README.md#install) for updates and direct release archives.

`amber-lsp` uses `crystal-alpha` when it is installed and stock `crystal`
otherwise.

## Set up a project

From the project root (the directory that holds `shard.yml`):

```bash
amber setup:agent
amber doctor
```

`amber new` runs `setup:agent` by default. Run it again after you upgrade Amber
CLI, because it refreshes the generated files. It merges settings and refreshes the marked
Agent loop section of each instruction file. Keep your own instructions outside
those markers.

Then trust the project once in each agent:

- **Claude Code:** open the project and accept the workspace trust prompt.
  Project hooks and the bundled `amber-lsp` plugin load only in trusted
  folders.
- **Codex** loads trusted project hooks. Open the app root and review
  `.codex/hooks.json`. The commands resolve the Git root when available and
  otherwise use the session directory. Review changed hooks again after an upgrade.

`amber doctor` reports both trust states, and it ends with exit 0 when
everything is ready.

### Commit the generated files

Commit these so every clone and every `git worktree` gets the same setup:

| File | Purpose |
|---|---|
| `.amber/agent_setup.json` | The amber_cli version and the minimum `amber-lsp` version this setup expects |
| `.amber/amber-agent-hook` | The POSIX shell hook that Claude Code and Codex both call |
| `.amber/claude-marketplace/` | A project-local Claude plugin that registers `amber-lsp` as the Crystal language server |
| `.claude/settings.json` | Claude Code hooks, command permissions and the plugin marketplace entry |
| `.codex/hooks.json` | Codex hooks |
| `CLAUDE.md`, `AGENTS.md` | An "Agent loop" block that tells the agent to look up library methods before calling them |

When `.gitignore` or `.git/info/exclude` hides `.claude` or `.codex`,
`setup:agent` warns you: agent worktrees would run without the hooks.

## What the agent experiences

| When | What happens |
|---|---|
| Session start | The agent reads whether setup is ready, the `amber-lsp` version, and the instruction to look up methods first. |
| Before a `.cr` edit | The edit is refused if `amber-lsp` is missing, older than the recorded minimum, or fails its checksum. The refusal tells the agent to ask you to run `amber setup:agent`. |
| After a `.cr` edit | The hook formats the file and checks Amber rules where applicable. Formatter and `amber-lsp` warnings reach the agent as context. Errors ask it to repair the edit. |
| When the agent stops | A successful build prints nothing, even when the compiler warns. If the first Stop build fails, the hook sends the agent back once with the compiler's errors. A failed build at a later stop ends the turn. The hook sends the agent program a command to print the current errors. |

`codex exec` omits that message. To repeat the check yourself, run
`sh .amber/amber-agent-hook errors` from the app root. It exits silently
with status 0 on success. On failure it copies the compiler's standard
error byte for byte and exits 1. If the compiler writes only whitespace
or nothing, the hook reports the exit status instead.

Both commands use one private temporary file for compiler diagnostics
and remove it on exit. If the file cannot be created, the hook names the
folder and exits 1 before starting the build.

Stop and `errors` each run one `--no-codegen` build. In a web app (`type: web`
in `.amber.yml`), the build loads the main file and then every Crystal file
under `src/`, including files the app has yet to require. Native, game and
plain Crystal projects can keep files for other platforms or build steps
under `src/`, so the build checks only the main file and what it requires.

Use `crystal-alpha spec` to run tests. For optional continuous builds, run
`crystal-alpha watch src/my_app.cr` with your app's entry file. Stop works
independently of that process.

Claude settings allow those exact commands for the generated target and
`amber setup:agent`. Only `amber-lsp lookup` and `crystal-alpha tool format`
take variable arguments. Existing user rules still apply. Codex keeps command
approval separate from its project hooks.

Both [Claude Code](https://code.claude.com/docs/en/hooks) and
[Codex](https://developers.openai.com/codex/hooks/) read successful
`PostToolUse` feedback from `hookSpecificOutput.additionalContext`.
A repair request uses stderr and exit code 2.

## Use amber-lsp yourself

Run these from the project root, or pass `--root DIR`.

```bash
amber-lsp lookup 'Dir.mkdir_p'           # a class method
amber-lsp lookup 'String#split'          # an instance method
amber-lsp lookup 'MyApp::Invoice'        # a type
amber-lsp lookup 'Array#map' --json     # JSON for scripts
crystal build src/my_app.cr 2>&1 | amber-lsp hint
amber-lsp --help
```

`lookup` prints the signature, the resolved return type, where the method is
defined, its doc comment, and any notes from API cards. In a script, read the
exit code: 0 found, 3 several candidates, 4 unknown, 5 absent, 2 failed.
`--verify` asks the compiler whether the method exists and what it returns.
Starting with 2.0.34, both checks stop before code generation. Crystal still
expands macros. In earlier releases, checking a return type started the app.
See the [2.0.34 release note](../releases/2.0.34.md) for what to check.

`hint` reads compiler output on stdin. When an error matches a known mistake
described in an API card, it prints the fix and an example.

The first lookup in a project builds a docs index for each layer (the project,
each shard, and the standard library) and caches it under
`~/.cache/amber-lsp/index`. Later lookups take milliseconds, and a layer is
rebuilt when its source changes. Lookups that need the same layer share one
build: the first builds it and the others wait, for up to 10 minutes, then read
the result. After an edit to the project, a lookup of a shard or standard
library type skips the project layer, unless the project declares or reopens
that type or one it inherits from. The answer then leaves the project out of
`layers`.

## Serve Amber's tools over MCP

`amber mcp serve` runs a [Model Context Protocol](https://modelcontextprotocol.io)
server, so an agent can inspect Amber apps, read the bundled guides, create an
app and generate components:

```bash
amber mcp serve                                                       # http://127.0.0.1:5757/mcp
claude mcp add --transport http amber http://127.0.0.1:5757/mcp       # in another terminal
```

Six tools only read. `create_new_app` and `generate_component` write files and
carry a destructive hint, so your agent can ask you first. Every project path is
absolute; the server never guesses a project from its own directory. The writing
tools refuse a path with `..` in it and follow symbolic links like any other
program. They can write wherever you can.

`generate_component` answers with the files it wrote, and with the command that
compiles your application, because it does not compile anything itself:

```bash
crystal build --no-codegen src/my_shop.cr
```

It refuses a name or a field that is known to give source that does not compile,
such as a scaffold called `schema`. Those names come from
`scripts/probe_reserved_words.rb`, which ran each generator with 5,302
candidates in a new web application and compiled the result: every identifier in
the generators and in what they write, every method and constant of the generated
classes, every file and class of a new application of each type, Crystal's
keywords, the single letters and 1,100 ordinary words. Candidates were tried as
the name of a component, as a controller or mailer action, and as a `string` or
`reference` field. The probe knows nothing about your own classes, so run the
command after each call.

A generator that would skip its main file and write the files around it is
refused too: a controller, scaffold, api, mailer or auth whose file exists, and a
scaffold or api whose existing model or schema lacks what its controller reads.
The answer names the file, and nothing is written.

The server has no authentication: every program that can reach the port can use
all eight tools as you.

- It listens on 127.0.0.1. Another address needs `--allow-remote`; put an
  authenticating proxy in front of it.
- A request with an `Origin` header must name the server's own address, on the
  same port. Any other origin gets a 403, on every path. When a proxy serves the
  page and the endpoint under one origin, name that origin with
  `--allow-origin https://mcp.example.com`; the option can be repeated.
- Browser pages on another origin than the endpoint are not supported: the server
  answers no preflight, so the browser stops their calls.

The two writing tools run `amber` as a command of their own, with the
environment of the server. A command is ended after 10 minutes, and when you stop
the server. On macOS and Linux the programs it started end with it, except one
that moved to another process group; on Windows only the command itself is ended.

`amber mcp --help` lists the options.

## For library authors

A shard can ship notes and compiler-error hints for its own API in
`.amber-lsp/api/*.yml`. Every project that depends on the shard picks the card
up from `lib/`. See [API cards](../api-cards.md) for the format, and
[rule packs](../rule-packs.md) for edit-time checks a library can add, which
run in Amber V2 apps.

## Troubleshooting

Run `amber doctor`. Each failed item names its fix. The common ones:

| Doctor says | Do this |
|---|---|
| `amber-lsp` was not found | Install Amber CLI, or set `AMBER_LSP_BIN` to the binary. |
| The checksum is missing or does not match | Reinstall from Homebrew or a release archive; keep `amber-lsp.sha256` next to the binary or `checksums.txt` in `share/amber_cli/`. |
| Claude workspace trust is not accepted | Open the project in Claude Code and accept the trust prompt. |
| Codex project hooks are not all trusted | Trust `.codex/hooks.json` in Codex. |
| `[SKIP]` Codex has not opened this project | Nothing, if you use Claude Code only. Codex hook trust is checked once Codex has opened the project or reviewed one of its hooks. |
| Hooks or instructions are out of date | Run `amber setup:agent`. |
| `[WARN]` amber-lsp has no fresh API index for a shard or the app | Lookups of the APIs it names answer unknown, or from an older index, until `crystal-alpha docs` can document that code. Other lookups work, and the doctor still ends with exit 0. The compiler error after each name says what stopped it. |
