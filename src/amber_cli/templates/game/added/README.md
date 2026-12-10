# Sample Game

A co-op browser game built on the [Amber Game Kit](https://github.com/amberframework/amber_game_kit) at commit `@kit_commit@`.
You got one room, a walking player per phone or window, a lamp anyone can switch, the Invite panel with a room code and QR code, saves kept on each player's device, keyboard, gamepad, tilt and an on-screen thumb stick, an Amber V2 relay that seats players in rooms, a performance budget, playtest steps and a soak bot.

| Part | Where |
|---|---|
| Rules (Crystal, compiled to WebAssembly) | `src/sample_game/` and `src/sample_game_wasm.cr` |
| Page | `web/index.html`, `web/js/sample_game.js`, `web/css/`, settings in `web/game_config.js` |
| Relay (Amber V2) | `relay/`, its messages in `relay/config/initializers/game_kit.cr` |
| Budget, tooling and deploy settings | `config/performance_budget.json`, `config/tooling.json`, `config/deploy.json`, the relay's systemd unit `deploy/sample-game-relay.service` |
| Playtest steps and soak bot | `tooling/playtest_steps.rb`, `tooling/soak_bot.rb` |

## Install the pinned toolchain

The kit builds only with the exact crystal-alpha, minecart and Homebrew libraries its `toolchain.lock.json` names.
Install them once per machine with step 2 of the kit's guide at the commit this game uses:
https://github.com/amberframework/amber_game_kit/blob/@kit_commit@/docs/guide.md#2-install-the-pinned-toolchain

## First run

```sh
/usr/bin/ruby tooling/first_run.rb
```

It installs the shards with `minecart install --frozen` (both `shard.lock` files pin the same kit commit), fetches the pinned WASI toolchain, builds the rules to WebAssembly, copies the kit's page modules into `web/kit/`, builds the relay with crystal-alpha, starts the relay and the dev server, and prints the link with a QR code.
It stops with a plain message at the first step that fails. `--build-only` builds without starting anything.

## Play with a friend

Open the printed link (http://127.0.0.1:4232/sample_game/) in two browser windows.
The first window opens a room and hosts it; press **Invite** there and open the join link in the second window.
Press **Use** or <kbd>Space</kbd> in either window and both see the lamp change.

Phones join by the QR code once the game is deployed (the steps are below).
Joining from a phone on your own network during development is tracked in [amber_game_kit#6](https://github.com/amberframework/amber_game_kit/issues/6).

## Deploy

1. Fill in `config/deploy.json`: the host, its SSH key, the public URL and the ports.
2. Run `/usr/bin/ruby lib/amber_game_kit/tooling/deploy.rb`. It builds the relay for x86_64 Linux, copies the release to the host and installs the relay as the systemd unit in `deploy/sample-game-relay.service`.
3. The relay's secret: the first deploy writes `/srv/sample_game/app.env` with a new `AMBER_SERVER_SECRET_KEY_BASE` (the output of `openssl rand -hex 32`), beside `AMBER_ENV=production` and the relay's host and port, owned by root and readable by the `sample_game` user. The unit reads that file with `EnvironmentFile=/srv/sample_game/app.env`, so the relay gets the secret in its environment; `relay/config/environments/production.yml` leaves `secret_key_base` blank on purpose. The relay signs seat and reopen tokens with it, and its Amber (2.0.0-beta.21) does not start in production without it. Later deploys keep the file, so the secret stays the same and tokens signed before a deploy stay valid after it.
4. If you start the relay another way, or write `/srv/sample_game/app.env` by hand, set `AMBER_SERVER_SECRET_KEY_BASE` to the output of `openssl rand -hex 32` in the relay's environment, and `AMBER_ENV=production`.

The unit runs the collector with `GC_FREE_SPACE_DIVISOR=1`: on the smallest droplet (1 vCPU, 512 MB) that cut the relay's collections by 60% and its p99 delivery latency by 19 to 61%, for 12 to 25 MiB more memory. The unit also sets `AMBER_SERVER_MAX_CONNECTIONS=1200`, the most players the relay's memory allows at once on that droplet: Round 28 measured about 183 KiB of memory a player and 189 MiB still available at 600 players, so 1,200 keeps the 32 MiB floor, the collector's extra 25 MiB and about 25 MiB more in hand. Players past it wait in the listen backlog until one leaves. Raise it on a bigger droplet; `LimitNOFILE=65536` stays well above it. `AMBER_SERVER_REQUEST_HEAD_TIMEOUT_SECONDS=10` closes a connection that has not sent its whole request head, the WebSocket upgrade included, within 10 seconds, so a phone that drops off mid-handshake gives its slot back; an upgraded WebSocket has no deadline from it. The relay's Amber (2.0.0-beta.21) reads both.

## Make it yours

- Rules: `src/sample_game/world.cr`, `player_action.cr` and `room.cr`. Actions are declared once and the page reads them. Specs: `crystal-alpha spec`.
- Page: `web/js/sample_game.js`, `web/css/sample_game.css`, and `web/game_config.js` for the game id, save keys, key and gamepad bindings and the invite text.
- Relay messages: add your own kinds to `LIST_OF_GAME_KINDS` in `relay/config/initializers/game_kit.cr`; relay limits live in `relay/config/environments/<env>.yml`. Specs: `cd relay && crystal-alpha spec`.
- Budget: lower any number in `config/performance_budget.json` (a game may only tighten the kit's budget).

Rebuild after a change with `/usr/bin/ruby tooling/first_run.rb`.

## Check it: the 3-minute playtest and the budget

```sh
/usr/bin/ruby lib/amber_game_kit/tooling/fetch_wasm_toolchain.rb --chrome
/usr/bin/ruby lib/amber_game_kit/tooling/playtest.rb --minutes 3 --runner local --serve --run first
/usr/bin/ruby lib/amber_game_kit/tooling/budget_check.rb build/playtest/first.json
```

The playtest plays the game in headless Chrome on the kit's reference phone profile: every action kind, a guest joining by the invite link, a reload and a dropped relay link.
The budget check prints each measure, its value and its budget, and exits 1 on a miss.
On a GitHub-hosted runner pass `--runner hosted` to both commands; the kit's hosted ceilings apply there.
