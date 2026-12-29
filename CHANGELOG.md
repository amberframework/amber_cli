# Changelog

## 2.0.34

Run `amber setup:agent` again to refresh both agents' hooks and instructions.
Claude Code and Codex receive warnings after edits and repair requests on errors.
Stop checks every Crystal file under `src/` of a web app in one pass. The guide uses the
installed compiler's spec and watch commands, and Claude settings allow the
recommended commands. Codex hooks also run from the app root before Git setup.

`amber setup:permissions` is new. It opens a page where you decide once what
Claude Code may do in your project without asking: seven switches, from looking
up a method to installing libraries. The choices are saved in
`.amber/agent_permissions.json`, which you can bring to your next app.
`.claude/settings.json` is written from that file. Save manages the exact
entries of the switches and of `amber setup:agent` there, even when a person
typed them, and every other entry stays. `--allow lookup,tests` saves without
the page, so your agent can fill it in with you. After you have chosen,
`amber setup:agent` follows your choices.

Until you choose, `amber setup:agent` lets Claude Code look up methods, format
code and run `crystal-alpha spec` without asking. It no longer adds entries for
`crystal-alpha watch` and for itself; ones that are there stay. `setup:agent`
and `setup:lsp` now check every file they will change first, so a file that
they cannot use is named before anything is written.

`amber-lsp lookup --verify` now checks return types without starting the app.
Through 2.0.33, that check ran the app's entry file. If you used it, check
your application and worker logs for work that started at lookup time.

`amber --help`, `amber -h` and `amber help` now print the list of commands.
Through 2.0.33, they answered `Unknown command` with exit code 1.

`amber-lsp` reads a `.amber-lsp.yml` that holds only comments, or a setting
without a value such as an empty `rules:`, like a file without that setting. It
stopped with "Expected Array or Hash, not Nil", so no file was checked.
