# Agent tooling for Crystal projects

Amber CLI ships two tools that help coding agents such as Claude Code and Codex
write Crystal that compiles the first time:

- **`amber-lsp`** answers API questions from your project's real code: its
  own source, every shard in `lib/`, and the Crystal standard library. It also
  runs as a language server for editors.
- **`amber setup:agent`** connects Claude Code and Codex to `amber-lsp` in one
  project. It installs hooks that tell the agent to look methods up before it
  calls them, and that hold back Crystal edits until the tooling is ready.

Both work in any Crystal project. You do not need an Amber app.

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
| `.amber/agent_permissions.json` | What Claude Code may do without asking, once you have [chosen](#choose-what-claude-code-may-do-without-asking) |
| `.amber/amber-agent-hook` | The POSIX shell hook that Claude Code and Codex both call |
| `.amber/claude-marketplace/` | A project-local Claude plugin that registers `amber-lsp` as the Crystal language server |
| `.claude/settings.json` | Claude Code hooks, command permissions and the plugin marketplace entry |
| `.codex/hooks.json` | Codex hooks |
| `CLAUDE.md`, `AGENTS.md` | An "Agent loop" block that tells the agent to look up library methods before calling them |

When `.gitignore` or `.git/info/exclude` hides `.claude` or `.codex`,
`setup:agent` warns you: agent worktrees would run without the hooks.

## Choose what Claude Code may do without asking

```bash
amber setup:permissions
```

This opens a page for your project with seven switches. In its default mode,
Claude Code runs the commands of a switch that is on and asks you first when it
is off. Its other modes, such as auto, may ask less:

| Name | Switch | Command | On at first |
|---|---|---|---|
| `lookup` | Look up how a method works | `amber-lsp lookup *` | Yes |
| `watch` | Build the app while it works | `crystal-alpha watch *` | Yes |
| `format` | Tidy the code | `crystal-alpha tool format *` | Yes |
| `tests` | Run your tests | `crystal-alpha spec *` | Yes |
| `generate` | Create new files with Amber | `amber generate *` | No |
| `migrate` | Change your database | `amber database migrate` | No |
| `install` | Install libraries | `minecart install *` | No |

Nothing changes until you press Save. The page then writes your choices to
`.amber/agent_permissions.json` and to `permissions.allow` in
`.claude/settings.json`. Save manages the exact entries of the seven switches
and the three that `amber setup:agent` adds (`Bash(amber-lsp lookup *)`,
`Bash(crystal-alpha tool format *)` and `Bash(crystal-alpha spec)`), even when a
person typed them. Every other entry stays as it is and still counts: with
`Bash(crystal-alpha *)` of your own, Claude Code runs your tests whatever the
switch says. Building, testing and migrating run your project's own code, so
switch them on for code you trust.

`.amber/agent_permissions.json` is the one that counts, and
`.claude/settings.json` is written from it. `.amber`, `.claude` and these files
must be ordinary folders and files, not links. When a file cannot be read, or a
place cannot be written, the message names it and nothing is saved. When only
the last step fails, your choices are saved. Fix the write error, run
`amber setup:permissions` and press **Save**. The page loads your latest
choices even if the project has no main file.

You can also settle it in the chat. Tell your agent what you want, and it saves
the choices with one command:

```bash
amber setup:permissions --allow lookup,tests   # or all, or none
amber setup:permissions --list                 # the names and what is chosen
```

For your next app, copy `.amber/agent_permissions.json` into it and run
`amber setup:agent` there. After every choice, that command brings the settings
in line with the file.

The page is served by your own computer, at an address that only this run
knows. It saves once, and it closes when you save or after 30 minutes. On a computer without a
browser, use `--allow`. Codex decides by its own settings, which this command
leaves alone.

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

Until you choose with `amber setup:permissions`, `amber setup:agent` lets Claude
Code look up methods, format code and run `crystal-alpha spec` without asking.
Only `amber-lsp lookup` and `crystal-alpha tool format` take variable arguments.
Claude Code asks before `crystal-alpha watch` and `amber setup:agent`. Entries
that an earlier version added for those two stay until you remove them from
`.claude/settings.json`. Existing user rules still apply. Codex keeps command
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
