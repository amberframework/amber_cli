# Changelog

## 2.0.34

`amber-lsp lookup --verify` now checks return types without starting the app.
Through 2.0.33, that check ran the app's entry file. If you used it, check
your application and worker logs for work that started at lookup time.

A new game (`amber new --type game`) gets a soak bot that no longer fails a
healthy game when its walker stands beside a wall. It walks where the floor
is open. In an earlier game, copy `tooling/soak_bot.rb` and
`tooling/room_floor.rb` from a new one with the same name (#177).
