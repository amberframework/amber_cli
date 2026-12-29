// The sample game's page settings (design 3): read by web/js/sample_game.js.
export const GAME_CONFIG = Object.freeze({
  game: "sample_game",
  // The prefix AmberGameKit::Bridge.export_rules was given in src/sample_game_wasm.cr.
  rulesPrefix: "sample",
  wasmPath: "wasm/sample_game.wasm",
  // localStorage keys for this phone's player id and the save it hosts, and
  // the sessionStorage key that marks a save opened from a file across the
  // reload that hosts it.
  saveKeys: Object.freeze({ playerId: "sample_game.player_id", saveId: "sample_game.save_id", openedFromFile: "sample_game.opened_from_file" }),
  // KeyboardEvent.code -> [{ action, value }]; replaces the kit's defaults code by code.
  keyboardBindings: Object.freeze({}),
  // action -> { source }; replaces the kit's gamepad defaults action by action.
  gamepadBindings: Object.freeze({}),
  inviteTitle: "Join my Sample Game room",
  inviteText: "Come walk around my room",
  // World pixels a walker covers per second at full push.
  walkSpeed: 64,
  // The host sends the world at most this often; a guest sends its feet at most this often.
  snapshotEveryMs: 100,
  positionEveryMs: 100,
  // How long a guest that was seated in the room keeps rejoining after the
  // relay answers no_room (a relay restart, until the host reopens the room).
  waitForHostMs: 60_000,
});
