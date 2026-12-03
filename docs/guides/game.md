# A co-op browser game: `amber new --type game`

```sh
amber new my_game --type game
cd my_game
/usr/bin/ruby tooling/first_run.rb
```

The generator writes a whole game on the [Amber Game Kit](https://github.com/amberframework/amber_game_kit) release v0.1.1 (commit `5b03a7382d9ec97afbf90a6eabe683116fa573f2`): one room, a walking player per window or phone, a lamp anyone can switch, the Invite panel with a room code and QR code, saves on each player's device, keyboard, gamepad, tilt and a thumb stick, an Amber V2 relay, a performance budget, playtest steps and a soak bot.
It is the kit's `sample_game/` with every `sample_game`, `SampleGame`, `sampleGame` and `sample-game` renamed to your game's name.

## What you get

| Part | Where |
|---|---|
| Rules (Crystal, compiled to WebAssembly by crystal-alpha) | `src/my_game/`, `src/my_game_wasm.cr` |
| Page (ES modules, no bundler) | `web/index.html`, `web/js/my_game.js`, `web/css/`, `web/game_config.js` |
| Relay (Amber V2) | `relay/`; its message kinds in `relay/config/initializers/game_kit.cr`, its limits in `relay/config/environments/<env>.yml` |
| Budget, tooling and deploy settings | `config/performance_budget.json`, `config/tooling.json`, `config/deploy.json` |
| Playtest steps and soak bot | `tooling/playtest_steps.rb`, `tooling/soak_bot.rb` |
| First run | `tooling/first_run.rb` |

Both `shard.yml` files depend on the kit by `github: amberframework/amber_game_kit` and `commit:`, and both `shard.lock` files pin that same commit with Minecart's checksum, so `minecart install --frozen` works on the first command.
The relay also pins the Amber V2 commit the kit supports.
`shard.yml` stays a package manifest: every game setting lives where the kit's design puts it (the table above).

## Before the first run: the pinned toolchain

The kit builds only with the exact crystal-alpha, minecart and Homebrew libraries in its `toolchain.lock.json`.
Install them once per machine with [step 2 of the kit's guide](https://github.com/amberframework/amber_game_kit/blob/5b03a7382d9ec97afbf90a6eabe683116fa573f2/docs/guide.md#2-install-the-pinned-toolchain).

## The first run

`/usr/bin/ruby tooling/first_run.rb` runs on the Ruby every Mac ships and uses only its standard library. In order, it:

1. runs `minecart install --frozen` at the root and in `relay/`;
2. fetches the pinned WASI toolchain (`lib/amber_game_kit/tooling/fetch_wasm_toolchain.rb`);
3. builds the rules to WebAssembly (`build_wasm.rb`) and copies the kit's page modules into `web/kit/` (`build_web.rb`);
4. builds the relay with crystal-alpha into `relay/bin/relay`;
5. starts the relay and the kit's dev server, and prints the link to open in two browser windows with a QR code of it.

It stops with a plain message and exit status 1 at the first step that fails. `--build-only` stops after step 4.

## Play with a friend

Open http://127.0.0.1:4232/my_game/ in two browser windows. The first opens a room and hosts it; press **Invite** and open the join link in the second.
Phones join by the QR code once the game is deployed (`/usr/bin/ruby lib/amber_game_kit/tooling/deploy.rb`, settings in `config/deploy.json`).
Joining from a phone on your own network during development is tracked in [amber_game_kit#6](https://github.com/amberframework/amber_game_kit/issues/6).

## Check it against the budget

```sh
/usr/bin/ruby lib/amber_game_kit/tooling/fetch_wasm_toolchain.rb --chrome
/usr/bin/ruby lib/amber_game_kit/tooling/playtest.rb --minutes 3 --runner local --serve --run first
/usr/bin/ruby lib/amber_game_kit/tooling/budget_check.rb build/playtest/first.json
```

amber_cli's CI does the same on every pull request: the `Generated game` job builds `amber`, runs `amber new my_game --type game`, installs the kit's pinned toolchain, builds the game and runs the 3-minute playtest and budget check with `--runner hosted` (one rerun on a miss, as the kit's own CI allows).

## Moving to a new kit release

`src/amber_cli/generators/game_app.cr` holds the kit commit, its release tarball sha256 and the recorded checksums in one place; its header comment lists the steps.
