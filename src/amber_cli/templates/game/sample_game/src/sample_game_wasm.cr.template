# The sample game's rules for the page: `../tooling/build_wasm.rb --game-root .`
# builds this into web/wasm/sample_game.wasm.
require "./sample_game"

AmberGameKit::Bridge.export_rules(prefix: "sample", world: SampleGame::World, action: SampleGame::PlayerAction,
  place_lookup: SampleGame::Atlas, input_capacity: 65_536)
