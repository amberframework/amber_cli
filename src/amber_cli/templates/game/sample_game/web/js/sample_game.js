// The sample game's page: one room, a walker per phone, a lamp switch.
//
// The host phone runs the rules (wasm), keeps its device save and sends the
// world to guests through the relay; a guest walks its own walker with the
// same rules' step and route exports and sends its feet and its "use" taps to
// the host. Every input goes through the kit's ActionInput, which stamps the
// performance probe; the frame loop answers the stamps after it draws.
import { GAME_CONFIG } from "../game_config.js";
import { loadRules, SAVE_LOADED, SAVE_NEWER_THAN_THIS_BUILD, ADOPTION_REFUSED, ADOPTED_FROM_PARTY_COPY } from "../kit/rules_loader.js";
import { installPerformanceProbe } from "../kit/performance_probe.js";
import { ActionInput } from "../kit/input/action_input.js";
import { KeyboardDevice, defaultKeyboardBindings } from "../kit/input/keyboard.js";
import { PointerDevice } from "../kit/input/pointer.js";
import { ThumbStick } from "../kit/input/thumb_stick.js";
import { GamepadDevice, defaultGamepadBindings } from "../kit/input/gamepad.js";
import { TiltDevice } from "../kit/input/tilt.js";
import { InvitePanel, joinCodeFromLocation, joinUrl, rememberLastCode, makeQr } from "../kit/invite.js";
import { DeviceSaves, newSaveId, listOfPlayerIdsToReseat, sha256Hex } from "../kit/device_saves.js";
import { RelayLink, relayRoutes, SEAT_MOVED_STATUS, WAITING_FOR_HOST_STATUS } from "../kit/relay_link.js";
import { chooseGuestSeat, keepGuestSeat, tokenExpiresAtMs } from "../kit/guest_seat.js";
import { CopyExchange, copyReportFor, withQuestion } from "../kit/copy_exchange.js";
import { PartyCopyPacer } from "../kit/party_copy_pacer.js";
import { PLAYER_ID_PATTERN } from "../kit/player_id.js";
import { OwnUseTally } from "./own_use_tally.js";
import { applySendingMoment, MOMENT } from "./party_copy_sending.js";
import { saveNoteWriterCallbacks, markOpenedFromFile, takeOpenedFromFileMark, OPENED_FROM_A_SAVE_FILE } from "./save_notes.js";

const ROOM_ROWS = [
  "############",
  "#..........#",
  "#..........#",
  "#...####...#",
  "#..........#",
  "#.....S....#",
  "#..........#",
  "#..........#",
  "#..........#",
  "############",
];
const TILE = 16;
const WORLD_WIDTH = ROOM_ROWS[0].length * TILE;
const WORLD_HEIGHT = ROOM_ROWS.length * TILE;
// The canvas holds the room at 2 device pixels per world pixel; CSS scales it.
const PIXELS_PER_WORLD_PIXEL = 2;
const PLACE_INDEX = 0;
const ROUTE_ARRIVED_WORLD = 1.5;
const TAP_MARKER_MS = 400;
// The host shares its save with the guests this often (design 5.4), and once
// whenever a phone joins, so a promoted guest continues the same world. The
// kit's PartyCopyPacer keeps every copy inside the relay's allowance for the
// room and one in reserve for the final copy on pagehide.
const PARTY_COPY_EVERY_MS = 30_000;
const partyCopyPacer = new PartyCopyPacer();

// The probe goes in first, so the harness finds it while the rules load.
let rules = null;
const probe = installPerformanceProbe({ memoryBytes: () => (rules ? rules.memoryBytes() : 0) });

const element = (id) => document.getElementById(id);
const canvas = element("room-canvas");
// An opaque, desynchronized canvas: each draw reaches the screen without
// waiting on the page compositor, which keeps input-to-picture time short on
// slow GPUs.
const context = canvas.getContext("2d", { alpha: false, desynchronized: true });
canvas.width = WORLD_WIDTH * PIXELS_PER_WORLD_PIXEL;
canvas.height = WORLD_HEIGHT * PIXELS_PER_WORLD_PIXEL;

// Page point -> world point through the canvas's displayed box.
const view = {
  pageToWorld(pageX, pageY) {
    const box = canvas.getBoundingClientRect();
    return { x: ((pageX - box.left) / box.width) * WORLD_WIDTH, y: ((pageY - box.top) / box.height) * WORLD_HEIGHT };
  },
  worldToPage(worldX, worldY) {
    const box = canvas.getBoundingClientRect();
    return { x: box.left + (worldX / WORLD_WIDTH) * box.width, y: box.top + (worldY / WORLD_HEIGHT) * box.height };
  },
};

function storedValue(key) {
  try { return localStorage.getItem(key); } catch { return null; }
}

function storeValue(key, value) {
  try { localStorage.setItem(key, value); } catch { /* private mode keeps it for this page only */ }
}

function thisPhonesPlayerId() {
  const stored = storedValue(GAME_CONFIG.saveKeys.playerId);
  if (stored && PLAYER_ID_PATTERN.test(stored)) return stored;
  const fresh = `p-${newSaveId().slice(0, 20)}`;
  storeValue(GAME_CONFIG.saveKeys.playerId, fresh);
  return fresh;
}

const state = {
  isReady: false,
  role: null, // "host" | "guest"
  code: "",
  playerId: thisPhonesPlayerId(),
  worldIdentifier: "",
  world: { list_of_walkers: [], lamp_lit: false, use_count: 0 },
  feet: null,
  route: null,
  tapMarker: null,
  isWorldChanged: false,
  isSnapshotOwed: false,
  isWorldDrawPending: true,
  // The canvas is drawn only on a frame where something it shows changed, so a
  // still room costs no raster work and an input finds the next frame free.
  isDrawNeeded: true,
  hasDrawnFirstPlayable: false,
  saveId: null,
  reopenToken: "",
  seatToken: "",
  lastSnapshotAt: -Infinity,
  lastPositionAt: -Infinity,
  isFeetUnsent: false,
  tiltAnswer: "off",
  invite: null,
  welcomeCount: 0,
  // True when the relay's last welcome said this phone proved its seat token.
  isSeatProven: false,
  // The last party_copy envelope of this room's world (guests), and what
  // adopting the room's world answered when this phone was promoted.
  partyCopy: null,
  lastPartyCopyAt: -Infinity,
  adoption: null,
  // True on a page opened from an invite link (?join=CODE): its seat lives in
  // the guest seat store; a plain page keeps its seat with its own save.
  isJoinPage: false,
  // Every player id this phone saw seated in the room (welcome, peer_joined),
  // named in a reopen after a relay restart (R4-m1).
  listOfSeatedPlayerIds: [],
  // True once the relay moved this phone's seat to another tab: the page
  // stops reading input and writing its save, and only shows the notice.
  isStopped: false,
  // On a join page: the world this phone adopted in the invite's room when it
  // was promoted there, with the reopen token it holds ({ record, tokens }),
  // or null. The page reopens the room with it when the relay has no room
  // under the code (review 6, R6-1).
  keptWorldToReopen: null,
  // Host: the questions about guests' copies waiting for a tap (design 5.4).
  listOfCopyQuestions: [],
  // Guest: its save of this world that the room's copy does not descend from.
  newerCopy: null,
  // Host: the save in play was opened from a file and its room has not
  // opened yet; the welcome shows OPENED_FROM_A_SAVE_FILE (kit#26).
  isOpenedFromFile: false,
};

let input = null;
let link = null;
let deviceSaves = null;
let saveWriter = null;
let copyExchange = null;
let lastFrameAt = null;

function setStatus(text) {
  const line = element("status-line");
  if (line.textContent !== text) line.textContent = text;
}

function showRoomStatus() {
  if (!state.code) { setStatus(state.role === "guest" ? "Joining the room" : "Opening a room"); return; }
  setStatus(`Room ${state.code} · ${state.role === "host" ? "hosting" : "guest"} · lamp ${state.world.lamp_lit ? "on" : "off"}`);
}

// --- The world ---

function readWorld() {
  state.isDrawNeeded = true;
  state.world = JSON.parse(rules.worldJson());
  state.isWorldChanged = false;
}

// The world as the rules hold it now. The page copy (state.world) is read
// once per frame, so right after the host applies an action outside the
// frame loop (a playtest check, for one) it is a frame behind. What
// window.sampleGame answers comes from here, so a reading taken right after
// a change matches the world the save writer writes.
function worldNow() {
  return state.isWorldChanged ? JSON.parse(rules.worldJson()) : state.world;
}

function ownWalker() {
  return state.world.list_of_walkers.find((walker) => walker.player_id === state.playerId) || null;
}

// The host applies an action to its own rules and marks the world for the
// save and the guests. isPlayerChange is false only for the page seating its
// own walker as it sets up a world, which is no change a player made, so its
// write shows no "Saved on this device" (kit#26).
function applyOnHost(action, { isPlayerChange = true } = {}) {
  const result = rules.apply(action);
  if (result.accepted) {
    state.isWorldChanged = true;
    if (saveWriter) saveWriter.changed({ isPlayerChange });
  }
  return result;
}

function seatSelfOnHost() {
  applyOnHost({ player_id: state.playerId, act: "stand", feet_x: 0, feet_y: 0 }, { isPlayerChange: false });
  readWorld();
  const walker = ownWalker();
  state.feet = walker ? { x: walker.feet_x, y: walker.feet_y } : { x: 40, y: 42 };
}

function ownWalkerNow() {
  return worldNow().list_of_walkers.find((walker) => walker.player_id === state.playerId) || null;
}

// How many uses this page has sent while seated (issue #5). The soak compares
// it with ownUseCount to know every use it sent has come back from the host
// before it taps.
const ownUseTally = new OwnUseTally();

function useSwitch() {
  const walker = ownWalkerNow();
  const ownUseCountBefore = walker ? (walker.use_count || 0) : null;
  let isDelivered = false;
  if (state.role === "guest") {
    isDelivered = Boolean(link) && link.send("action", { body: JSON.stringify({ act: "use" }) });
    state.world = { ...state.world, lamp_lit: !state.world.lamp_lit, use_count: state.world.use_count + 1 };
    state.isDrawNeeded = true;
  } else {
    isDelivered = applyOnHost({ player_id: state.playerId, act: "use" }).accepted;
  }
  if (walker) ownUseTally.noteUse(ownUseCountBefore, isDelivered);
}

// --- The relay ---

function snapshotNow() {
  if (state.role !== "host" || !link) return;
  link.send("snapshot", { body: rules.worldJson() });
  state.lastSnapshotAt = performance.now();
}

// A copy the relay's allowance has no room for is held and sent by the
// frame loop once there is; the final copy (pagehide) may spend the reserve.
// Answers true when a copy went out.
// isUrgent: a copy the party must hear at once (a new hosting stint) may
// spend the reserve too.
function sendPartyCopy({ isFinal = false, isUrgent = false } = {}) {
  if (state.role !== "host" || !link || !state.code) return false;
  const now = performance.now();
  const isAllowed = isFinal ? partyCopyPacer.pagehideMaySpendReserve(now)
    : (partyCopyPacer.isCopyDue(now) || (isUrgent && partyCopyPacer.isReserveCopyDue(now)));
  if (!isAllowed) return false;
  if (!link.send("party_copy", { body: JSON.stringify(rules.saveEnvelope(state.code)) })) return false;
  partyCopyPacer.copySent(now);
  state.lastPartyCopyAt = now;
  return true;
}

// A host leaving the page (closed, or into the back/forward cache) hands its
// last world to the party. The kit's RelayLink lets go of the room only after
// this has run.
window.addEventListener("pagehide", () => sendPartyCopy({ isFinal: true }));

// A guest keeps the newest party copy of the room's world, in memory and in
// the party_copies store.
function keepPartyCopy(body) {
  let envelope = null;
  try { envelope = JSON.parse(body); } catch { return; }
  if (!envelope || envelope.world_identifier !== state.worldIdentifier) return;
  state.partyCopy = envelope;
  if (deviceSaves) {
    deviceSaves.putPartyCopy({ save_id: `party-${envelope.world_identifier}`, room_code: state.code, list_of_former_room_codes: [], save_envelope: envelope })
      .catch((error) => console.warn("party copy not stored", error));
  }
}

// This phone hosts a world it did not open: take over the room's world (its
// id and history from the party copy when there is one), start a save of it
// on this phone, and write from then on like any host. Answers whether the
// room's world was adopted; when it was not, the phone holds no world it may
// send as the room's.
//
// The adopted world is kept apart from the browser's own hosted world (R5-1):
// the browser's save pointer (saveKeys.saveId) moves only for a new world or
// "Open a save", and the adopted save's tokens name the player id that holds
// this seat, so the save and the seat token that proves it travel together.
// A later promotion of the same player in the same room continues that save
// when the room's world descends from it.
// A seat_moved heard during the IndexedDB awaits stops the tab, and the
// adoption then makes no writer (review 6, R6-n1).
async function adoptTheRoomsWorld(envelope) {
  state.role = "host";
  // The room's world, not the opened file's, is the one hosted.
  state.isOpenedFromFile = false;
  ownUseTally.tookOverAsHost();
  state.adoption = rules.adoptRoomWorld({ worldIdentifier: envelope.world_identifier, worldJson: envelope.body || rules.worldJson(), partyCopy: state.partyCopy });
  // The host before this one may have spent the room's party_copy allowance.
  // A promotion counts it as spent. One that comes through a welcome is then
  // paced from the welcome's party_copy_refill_ms, the relay's own count
  // (connectRelay's welcome handler), as is a host that reopens or rejoins its
  // own room, so the relay drops none of their copies.
  partyCopyPacer.tookOverRoom(performance.now());
  // A refused adoption leaves this phone's own world, not the room's: it
  // sends the room no party copy of it until it holds the room's world again.
  if (state.adoption === ADOPTION_REFUSED) {
    applySendingMoment(partyCopyPacer, MOMENT.ADOPTION_REFUSED);
    return false;
  }
  applySendingMoment(partyCopyPacer, MOMENT.ADOPTED);
  readWorld();
  state.worldIdentifier = envelope.world_identifier;
  // The old writer stops first: no write of the adopted world reaches the old save.
  if (saveWriter) saveWriter.stop();
  saveWriter = null;
  // The save this player kept in the room is continued only when the room's
  // world is the same copy or a descendant of it; a newer save or a branch
  // stays as it was, as an other-branch entry (review 7, R7-1).
  const code = envelope.code || state.code;
  const choice = await deviceSaves.chooseSaveForAdoptedWorld({ code, playerId: state.playerId, envelope: rules.saveEnvelope(code) });
  if (state.isStopped) return false;
  state.saveId = choice.saveId;
  await deviceSaves.putTokens(state.saveId, { playerId: state.playerId });
  if (state.isStopped) return false;
  if (choice.outcome === "kept_apart") renderOtherBranches();
  saveWriter = writerForSave(state.saveId);
  saveWriter.changed();
  element("save-note").textContent = state.adoption === ADOPTED_FROM_PARTY_COPY ? "Continuing from the last shared save" : "";
  return true;
}

// A welcome makes this phone host of a world it did not open when the phone
// came as a guest (a former guest proving its seat in a hostless room) or the
// room's world is not the one this phone saves.
function isHostingSomeoneElsesWorld(envelope, roleBefore) {
  return envelope.role === "host" && (roleBefore === "guest" || envelope.world_identifier !== state.worldIdentifier);
}

// The relay handed this phone the host role at a handoff.
async function becomeHost(envelope) {
  showNewerCopyNote(null);
  const isAdopted = await adoptTheRoomsWorld(envelope);
  if (state.isStopped) return;
  await keepTokens({ reopenToken: envelope.reopen_token });
  state.isWorldDrawPending = true;
  showRoomStatus();
  if (isAdopted) snapshotNow();
}

function sendHello() {
  if (state.role === "guest") {
    link.send("join", { code: state.code, player_id: state.playerId, seat_token: state.seatToken });
  } else {
    // The players this save holds: on a reopen the relay keeps their seats
    // for the phones that show their seat tokens.
    link.send("open", {
      code: state.code, player_id: state.playerId, world_identifier: state.worldIdentifier,
      reopen_token: state.reopenToken, seat_token: state.seatToken, body: rules.worldJson(),
      list_of_player_ids: listOfPlayerIdsToReseat(state.listOfSeatedPlayerIds, state.world.list_of_walkers.map((walker) => walker.player_id)),
    });
  }
}

// A plain page keeps its tokens with its save, also when it came back as a
// guest (a promoted second window hosts its room meanwhile), so its next open
// proves the seat under the player id the save names. A join page keeps its
// seat in the guest seat store, and with the save it adopted when promoted.
async function keepTokens({ reopenToken, seatToken }) {
  if (reopenToken) state.reopenToken = reopenToken;
  if (seatToken) state.seatToken = seatToken;
  if (deviceSaves && state.saveId && (state.role === "host" || !state.isJoinPage)) {
    await deviceSaves.putTokens(state.saveId, {
      reopenToken: state.reopenToken, seatToken: state.seatToken, playerId: state.playerId, listOfSeatedPlayerIds: state.listOfSeatedPlayerIds,
    });
  }
  if (state.role === "guest" && state.isJoinPage) keepGuestSeat(GAME_CONFIG.game, state.code, { playerId: state.playerId, seatToken: state.seatToken });
}

// The world a join page for room *code* reopens when the room is gone: the
// save this phone adopted there as *playerId* when it was promoted (under
// that code or one the room had before, R7-m2), while it holds that room's
// reopen token. Null otherwise.
async function findKeptWorldToReopen(code, playerId) {
  const record = await deviceSaves.findSaveOfPlayerInRoom(code, playerId);
  if (!record) return null;
  const tokens = await deviceSaves.getTokens(record.save_id);
  return tokens && tokens.reopen_token ? { record, tokens } : null;
}

// The relay has no room under the invite's code, and this phone hosted the
// room's world by promotion before it closed: it loads that save and reopens
// the room as its host, so the world goes on from its newest use count
// (design 5.4 "Opening a save later"; review 6, R6-1). A room the relay holds
// under the code with the same world seats it by the usual rules instead.
function reopenKeptWorld() {
  const kept = state.keptWorldToReopen;
  state.keptWorldToReopen = null;
  if (state.isStopped || rules.loadSave(kept.record.save_envelope) !== SAVE_LOADED) return false;
  state.role = "host";
  applySendingMoment(partyCopyPacer, MOMENT.REOPENED_KEPT_WORLD);
  ownUseTally.tookOverAsHost();
  state.saveId = kept.record.save_id;
  state.reopenToken = kept.tokens.reopen_token;
  if (kept.tokens.seat_token) state.seatToken = kept.tokens.seat_token;
  state.listOfSeatedPlayerIds = listOfPlayerIdsToReseat(kept.tokens.list_of_seated_player_ids || [], state.listOfSeatedPlayerIds);
  state.worldIdentifier = rules.saveEnvelope(state.code).world_identifier;
  if (saveWriter) saveWriter.stop();
  saveWriter = writerForSave(state.saveId);
  seatSelfOnHost();
  saveWriter.changed();
  // An expired token opens a fresh code for the save (R7-n2).
  const expiresAtMs = tokenExpiresAtMs(state.reopenToken);
  setStatus(expiresAtMs !== null && expiresAtMs <= Date.now() ? `Room ${state.code} has expired; opening a new room for your save` : `Reopening room ${state.code}`);
  sendHello();
  return true;
}

function rememberSeatedPlayers(listOfPlayerIds) {
  state.listOfSeatedPlayerIds = listOfPlayerIdsToReseat(state.listOfSeatedPlayerIds, listOfPlayerIds);
}

// The relay moved this phone's seat to another tab (R5-m2): this tab stops its
// save writer and its input and holds no role, so a key press here cannot
// change or save a stale world over the live tab's save.
function stopForSeatMoved() {
  state.isStopped = true;
  state.role = null;
  state.route = null;
  if (saveWriter) saveWriter.stop();
  saveWriter = null;
  dropCopyQuestions();
  setStatus("This game is open in another tab");
}

async function roomCodeArrived(code) {
  const isNewCode = code !== state.code;
  state.code = code;
  rememberLastCode(GAME_CONFIG.game, code);
  if (state.role === "host" && deviceSaves && state.saveId && isNewCode) {
    if (await deviceSaves.getSave(state.saveId)) await deviceSaves.moveToRoomCode(state.saveId, code);
    if (saveWriter) saveWriter.changed();
  }
  // A join page whose room now has another code (a reopen under a fresh code)
  // follows it, so a reload finds the room and this phone's seat (R7-m2).
  if (state.isJoinPage && isNewCode && code) {
    keepGuestSeat(GAME_CONFIG.game, code, { playerId: state.playerId, seatToken: state.role === "guest" ? state.seatToken : "" });
    try { history.replaceState(null, "", `?join=${code}`); } catch { /* the address stays as it was */ }
  }
  renderInvite();
}

function connectRelay() {
  link = new RelayLink(GAME_CONFIG.game, relayRoutes(GAME_CONFIG.game));
  link.onOpen = () => sendHello();
  link.onStatus = (status) => {
    if (status === SEAT_MOVED_STATUS) stopForSeatMoved();
    else if (status === WAITING_FOR_HOST_STATUS) setStatus("Waiting for the host to come back");
    else if (status !== "online") setStatus(`Relay ${status}`);
  };
  // After a relay restart a guest may arrive before its host reopens the room.
  // A join page that keeps the room's world with its reopen token is that
  // host, so it reopens the room at once instead of waiting.
  link.waitForHost({
    isSeatedBefore: () => state.role === "guest" && !state.keptWorldToReopen && (state.welcomeCount > 0 || Boolean(state.seatToken)),
    sendJoin: () => sendHello(),
    waitMs: GAME_CONFIG.waitForHostMs,
  });
  link.on("welcome", async (envelope) => {
    state.welcomeCount += 1;
    // A use in flight across a welcome may never come back (issue #5).
    ownUseTally.welcomeArrived();
    // Seated in a live room: from here on the room's world is the newest, and
    // a later promotion continues the kept save with a fresh reopen token.
    state.keptWorldToReopen = null;
    state.isSeatProven = Boolean(envelope.seat_proven);
    rememberSeatedPlayers([state.playerId, ...(envelope.list_of_player_ids || [])]);
    let isWorldOursToSend = true;
    if (isHostingSomeoneElsesWorld(envelope, state.role)) isWorldOursToSend = await adoptTheRoomsWorld(envelope);
    // A host welcome for the world this page already held (a reconnect)
    // leaves sending as it was: a refused adoption stays refused.
    else if (envelope.role === "host") applySendingMoment(partyCopyPacer, MOMENT.HOST_WELCOME_FOR_HELD_WORLD);
    // The relay's own count of the room's party copies: a reloaded page
    // knows none of the copies its previous page sent.
    if (envelope.role === "host" && typeof envelope.party_copy_refill_ms === "number") {
      partyCopyPacer.roomAllowanceReported(envelope.party_copy_refill_ms, performance.now());
    }
    if (state.isStopped) return;
    // A plain page seated as a guest (another phone hosts its room now) leaves
    // its own save as it was: its writer stops without writing the room's world.
    if (envelope.role !== "host" && saveWriter) { saveWriter.stop(); saveWriter = null; }
    if (envelope.role !== "host") dropCopyQuestions();
    state.role = envelope.role === "host" ? "host" : "guest";
    if (state.role === "guest") state.worldIdentifier = envelope.world_identifier || state.worldIdentifier;
    if (state.role === "guest" && envelope.body) {
      rules.loadWorld(envelope.body);
      readWorld();
      if (!state.feet) sendFeet(true);
    }
    await roomCodeArrived(envelope.code);
    await keepTokens({ reopenToken: envelope.reopen_token, seatToken: envelope.seat_token });
    if (state.role === "guest") await seatedAsGuest(envelope);
    state.isWorldDrawPending = true;
    state.isDrawNeeded = true;
    showRoomStatus();
    // The world from an opened save file is hosted now (kit#26).
    if (state.role === "host" && state.isOpenedFromFile) {
      state.isOpenedFromFile = false;
      element("save-note").textContent = OPENED_FROM_A_SAVE_FILE;
    }
    if (state.role === "host" && isWorldOursToSend) snapshotNow();
  });
  link.on("role", (envelope) => becomeHost(envelope));
  link.on("party_copy", (envelope) => {
    if (state.role !== "guest") return;
    keepPartyCopy(envelope.body);
    if (state.partyCopy && copyExchange) copyExchange.partyCopyArrived(state.partyCopy).catch((error) => console.warn("copy not compared", error));
  });
  link.on("reopen_token", (envelope) => keepTokens({ reopenToken: envelope.reopen_token }));
  link.on("peer_joined", (envelope) => {
    rememberSeatedPlayers([envelope.player_id, ...(envelope.list_of_player_ids || [])]);
    if (state.role === "host" && deviceSaves && state.saveId) {
      deviceSaves.putTokens(state.saveId, { listOfSeatedPlayerIds: state.listOfSeatedPlayerIds }).catch((error) => console.warn("seated players not kept", error));
    }
    snapshotNow();
    sendPartyCopy();
  });
  link.on("peer_left", (envelope) => dropCopyQuestions(envelope.player_id));
  link.on("snapshot", (envelope) => {
    if (state.role !== "guest" || !rules.loadWorld(envelope.body)) return;
    readWorld();
    const walker = ownWalker();
    if (!state.feet && walker) state.feet = { x: walker.feet_x, y: walker.feet_y };
    showRoomStatus();
  });
  link.on("position", (envelope) => {
    if (state.role !== "host") return;
    const feet = JSON.parse(envelope.body || "{}");
    applyOnHost({ player_id: envelope.player_id, act: "stand", feet_x: Number(feet.feet_x) || 0, feet_y: Number(feet.feet_y) || 0 });
  });
  link.on("action", (envelope) => {
    if (state.role !== "host") return;
    const action = JSON.parse(envelope.body || "{}");
    if (action.act === "use") applyOnHost({ player_id: envelope.player_id, act: "use" });
  });
  link.on("no_room", () => {
    if (state.role === "guest" && state.keptWorldToReopen && reopenKeptWorld()) return;
    setStatus(`No room ${state.code}; ask for a new invite`);
  });
  copyExchange = new CopyExchange({
    link, deviceSaves,
    isHost: () => state.role === "host" && !state.isStopped,
    hostEnvelope: () => (state.code ? rules.saveEnvelope(state.code) : null),
    onAsk: askAboutGuestsCopy,
    onOffer: playFromOfferedCopy,
    onRefused: (outcome, { message }) => { element("save-note").textContent = message; },
    onCopyKept: () => { showNewerCopyNote(null); element("save-note").textContent = "Your save is kept under Other branches"; renderOtherBranches(); },
    onNewerCopy: showNewerCopyNote,
    playerLabel: (playerId) => `Player ${playerId}`,
  }).attach();
  link.on("full", () => setStatus("That room is full"));
  link.on("refused", (envelope) => setStatus(`The relay refused: ${envelope.body}`));
  link.connect();
}

function sendFeet(isForced = false) {
  if (!link || state.role !== "guest") return;
  const now = performance.now();
  if (!isForced && now - state.lastPositionAt < GAME_CONFIG.positionEveryMs) { state.isFeetUnsent = true; return; }
  const feet = state.feet || { x: 0, y: 0 };
  link.send("position", { body: JSON.stringify({ feet_x: feet.x, feet_y: feet.y }) });
  state.lastPositionAt = now;
  state.isFeetUnsent = false;
}

// --- Copies of the world (design 5.4) ---

// A phone seated as a guest: a join page's kept save of this room no longer
// reopens it, since the room's world is the one in play now (R7-m1), and the
// phone reports its newest copy of the world to the host.
async function seatedAsGuest(envelope) {
  if (state.isJoinPage) {
    const kept = await deviceSaves.findSaveOfPlayerInRoom(envelope.code, state.playerId);
    if (kept && kept.save_envelope && kept.save_envelope.world_identifier === envelope.world_identifier) {
      await deviceSaves.putTokens(kept.save_id, { reopenToken: "" });
    }
  }
  if (state.isStopped || !state.worldIdentifier) return;
  await copyExchange.reportCopy(state.worldIdentifier);
}

// The host is asked about a guest's copy, one question at a time and one
// per player: a later report replaces that player's waiting question (R8-m1).
function askAboutGuestsCopy(question) {
  state.listOfCopyQuestions = withQuestion(state.listOfCopyQuestions, question);
  showCopyQuestion();
}

// The questions about *playerId* (who left), or every question (this page
// stopped hosting), no longer stand.
function dropCopyQuestions(playerId = null) {
  if (playerId === null) {
    state.listOfCopyQuestions = [];
    if (copyExchange) copyExchange.forgetAll();
  } else {
    state.listOfCopyQuestions = state.listOfCopyQuestions.filter((question) => question.playerId !== playerId);
    if (copyExchange) copyExchange.forgetPlayer(playerId);
  }
  showCopyQuestion();
}

function showCopyQuestion() {
  const question = state.listOfCopyQuestions[0];
  element("copy-prompt").hidden = !question;
  element("copy-question").textContent = question ? question.text : "";
}

function answerCopyQuestion(isAccepted) {
  const question = state.listOfCopyQuestions.shift();
  if (question) {
    if (isAccepted) question.accept(); else question.decline();
    element("save-note").textContent = isAccepted ? "Asking for their save" : "";
  }
  showCopyQuestion();
}

// The host tapped "Play from theirs" and the guest's copy arrived. The rules
// load it first: a copy they refuse leaves the world, the save writer and the
// role exactly as they were, and the host page says why (review 8, R8-1).
// A loaded copy: the host's own copy, as it was a moment before, is written
// one last time and kept as an other-branch entry, and the room goes on from
// the guest's copy in a new hosting stint and a save of its own, which takes
// over the host's tokens (and the browser's save pointer when the host's save
// held it). Answers "loaded" or the refused_ outcome.
async function playFromOfferedCopy(offered, { playerId }) {
  if (state.role !== "host" || state.isStopped) return "refused_not_hosting";
  const ownSnapshot = saveSnapshot();
  const answer = rules.loadSave(offered);
  if (answer !== SAVE_LOADED) return answer === SAVE_NEWER_THAN_THIS_BUILD ? "refused_newer_version" : "refused_unreadable";
  const ownWriter = saveWriter;
  saveWriter = null;
  if (ownWriter) { ownWriter.stop(); await ownWriter.writing; }
  const ownSaveId = state.saveId;
  if (state.isStopped) {
    const written = ownSaveId ? await deviceSaves.writeSnapshot(ownSaveId, ownSnapshot) : null;
    if (written && written.outcome === "kept_apart") await deviceSaves.keepAsOtherBranch(written.record.save_id);
    return "loaded";
  }
  // The host's own copy is written one last time inside the move, after its
  // tokens are read, so the new save keeps the reopen token (R9-m1).
  const record = await deviceSaves.startFromOfferedCopy({ ownSaveId, envelope: rules.saveEnvelope(state.code), roomCode: state.code, ownSnapshot });
  if (ownSaveId && storedValue(GAME_CONFIG.saveKeys.saveId) === ownSaveId) storeValue(GAME_CONFIG.saveKeys.saveId, record.save_id);
  state.saveId = record.save_id;
  if (state.isStopped) return;
  saveWriter = writerForSave(state.saveId);
  seatSelfOnHost();
  saveWriter.changed();
  // The guest's copy is the room's world now, also after a refused adoption.
  applySendingMoment(partyCopyPacer, MOMENT.PLAYED_FROM_OFFERED_COPY);
  state.isWorldDrawPending = true;
  showRoomStatus();
  snapshotNow();
  sendPartyCopy({ isUrgent: true });
  element("save-note").textContent = `Playing from Player ${playerId}'s save; yours is kept under Other branches`;
  renderOtherBranches();
}

// A guest keeps a copy of this world the room's party copy does not descend
// from: the page offers "Save to file" for it meanwhile (record), or hides
// the line (null).
function showNewerCopyNote(record) {
  state.newerCopy = record;
  element("newer-copy-note").hidden = !record;
}

function otherBranchLine(record) {
  const envelope = record.save_envelope;
  const keptAt = new Date(record.kept_at_unix_ms || envelope.written_at_unix_ms).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
  return `Room ${record.room_code} · ${envelope.change_count} changes · kept ${keptAt}`;
}

// Lists the other-branch entries, each with "Save to file" and "Play this".
async function renderOtherBranches() {
  if (!deviceSaves) return;
  const listOfBranches = await deviceSaves.listOfOtherBranches();
  const list = element("other-branch-list");
  list.replaceChildren(...listOfBranches.map((record) => {
    const item = document.createElement("li");
    item.dataset.saveId = record.save_id;
    const label = document.createElement("span");
    label.textContent = otherBranchLine(record);
    const exportButton = document.createElement("button");
    exportButton.type = "button";
    exportButton.className = "small-button";
    exportButton.textContent = "Save to file";
    exportButton.addEventListener("click", () => deviceSaves.exportToFile(record));
    const playButton = document.createElement("button");
    playButton.type = "button";
    playButton.className = "small-button";
    playButton.textContent = "Play this";
    playButton.addEventListener("click", () => playOtherBranch(record.save_id));
    item.append(label, exportButton, playButton);
    return item;
  }));
  element("other-branches").hidden = listOfBranches.length === 0;
}

// "Play this" on an other-branch entry: it becomes the browser's own save and
// the plain page opens it; the save it replaces as the browser's own is kept
// as an other-branch entry, so neither is out of reach.
async function playOtherBranch(saveId) {
  await openAsTheBrowsersSave(saveId);
  location.href = new URL(document.baseURI).pathname;
}

async function openAsTheBrowsersSave(saveId) {
  const formerSaveId = storedValue(GAME_CONFIG.saveKeys.saveId);
  if (saveWriter) await saveWriter.flush();
  if (formerSaveId && formerSaveId !== saveId && await deviceSaves.getSave(formerSaveId)) await deviceSaves.keepAsOtherBranch(formerSaveId);
  await deviceSaves.takeBackFromOtherBranches(saveId);
  storeValue(GAME_CONFIG.saveKeys.saveId, saveId);
}

// --- Invite ---

function renderInvite() {
  if (!state.code) return;
  state.invite = new InvitePanel({
    code: state.code, url: joinUrl(state.code), title: GAME_CONFIG.inviteTitle, text: GAME_CONFIG.inviteText,
    elements: { codeLabel: element("invite-code"), linkLabel: element("invite-link"), sendButton: element("invite-send"), qrCanvas: element("invite-qr") },
  });
  if (!element("invite-panel").hidden) state.invite.render();
}

function wireInvitePanel() {
  element("invite-button").addEventListener("click", () => {
    const panel = element("invite-panel");
    panel.hidden = !panel.hidden;
    if (!panel.hidden && state.invite) state.invite.render();
  });
  element("invite-close").addEventListener("click", () => { element("invite-panel").hidden = true; });
  element("invite-send").addEventListener("click", async () => {
    if (!state.invite) return;
    const answer = await state.invite.send();
    element("save-note").textContent = answer === "copied" ? "Invite link copied" : answer === "copy_failed" ? "Copy the link above" : "";
  });
}

// --- Device saves ---

function saveSnapshot() {
  return { room_code: state.code, save_envelope: rules.saveEnvelope(state.code) };
}

// The host's writer for save *saveId*. A write that is not the same copy as
// the stored one or a descendant of it lands in an other-branch entry of its
// own (DeviceSaves#writeSnapshot); the page follows the writer there, and its
// tokens go with it.
function writerForSave(saveId) {
  return deviceSaves.writerFor(saveId, saveSnapshot, {
    onKeptApart: async (record, formerSaveId) => {
      state.saveId = record.save_id;
      // The copy in play keeps the browser's save pointer (R8-m3).
      if (storedValue(GAME_CONFIG.saveKeys.saveId) === formerSaveId) storeValue(GAME_CONFIG.saveKeys.saveId, record.save_id);
      await keepTokens({});
      renderOtherBranches();
    },
    // "Saved on this device" or "This device could not keep the save" (kit#26).
    ...saveNoteWriterCallbacks(element("save-note"), { warn: (error) => console.warn("device save not kept", error) }),
  });
}

function sessionStorageOrNull() {
  try { return sessionStorage; } catch { return null; }
}

async function openOrStartHostedWorld() {
  const savedId = storedValue(GAME_CONFIG.saveKeys.saveId);
  const record = savedId ? await deviceSaves.getSave(savedId) : null;
  if (record && rules.loadSave(record.save_envelope) === SAVE_LOADED) {
    // The save opened is the copy in play, never an other-branch entry (R8-m3).
    await deviceSaves.takeBackFromOtherBranches(record.save_id);
    state.saveId = record.save_id;
    const session = sessionStorageOrNull();
    state.isOpenedFromFile = Boolean(session) && takeOpenedFromFileMark(session, GAME_CONFIG.saveKeys.openedFromFile, record.save_id);
    state.code = record.room_code || "";
    const tokens = await deviceSaves.getTokens(record.save_id);
    state.reopenToken = (tokens && tokens.reopen_token) || "";
    state.seatToken = (tokens && tokens.seat_token) || "";
    // The seat token proves the player id it was issued to (R5-1).
    if (tokens && typeof tokens.player_id === "string" && PLAYER_ID_PATTERN.test(tokens.player_id)) state.playerId = tokens.player_id;
    state.listOfSeatedPlayerIds = listOfPlayerIdsToReseat((tokens && tokens.list_of_seated_player_ids) || []);
  } else {
    rules.newWorld();
    state.saveId = newSaveId();
    storeValue(GAME_CONFIG.saveKeys.saveId, state.saveId);
    await deviceSaves.putTokens(state.saveId, { playerId: state.playerId });
  }
  state.worldIdentifier = rules.saveEnvelope(state.code).world_identifier;
  saveWriter = writerForSave(state.saveId);
  seatSelfOnHost();
  saveWriter.changed();
}

function wireSaveButtons() {
  element("save-to-file").addEventListener("click", async () => {
    if (!state.saveId || state.role !== "host") { element("save-note").textContent = "Only the host keeps the save"; return; }
    await saveWriter.flush();
    const answer = await deviceSaves.exportToFile(await deviceSaves.getSave(state.saveId));
    element("save-note").textContent = answer === "dismissed" ? "" : "Save written to a file";
  });
  element("open-save").addEventListener("change", async (event) => {
    const file = event.target.files && event.target.files[0];
    if (!file) return;
    const answer = await deviceSaves.importFromFile(file);
    if (!answer.record) { element("save-note").textContent = "That file is not a save this game can read"; return; }
    await openAsTheBrowsersSave(answer.record.save_id);
    const session = sessionStorageOrNull();
    if (session) markOpenedFromFile(session, GAME_CONFIG.saveKeys.openedFromFile, answer.record.save_id);
    location.href = new URL(document.baseURI).pathname;
  });
  element("copy-accept").addEventListener("click", () => answerCopyQuestion(true));
  element("copy-decline").addEventListener("click", () => answerCopyQuestion(false));
  element("newer-copy-save").addEventListener("click", async () => {
    if (state.newerCopy) await deviceSaves.exportToFile(state.newerCopy);
  });
}

// A check for the playtest: the device save holds this world, and the file
// form of it reads back as the same copy.
async function checkSaveRoundTrip() {
  await saveWriter.flush();
  const record = await deviceSaves.getSave(state.saveId);
  if (!record) return { ok: false, detail: "no device save" };
  const savedWorld = JSON.parse(record.save_envelope.world_json);
  if (savedWorld.use_count !== state.world.use_count || savedWorld.lamp_lit !== state.world.lamp_lit) {
    return { ok: false, detail: `saved use_count ${savedWorld.use_count}, world ${state.world.use_count}` };
  }
  const file = new File([JSON.stringify(record.save_envelope)], "round_trip.json", { type: "application/json" });
  const imported = await deviceSaves.importFromFile(file);
  return { ok: imported.outcome === "already_have", detail: `import answered ${imported.outcome}, room ${record.room_code}` };
}

// A check for the playtest (review 8, R8-1): accepted offers the host's rules
// refuse (a newer game format, another game, a world they cannot read) leave
// the world, the role and the save writer as they were, the page says why,
// and the host's next change is still written to its device save.
async function checkRefusedOffers() {
  const own = rules.saveEnvelope(state.code);
  const ahead = {
    ...own, change_count: own.change_count + 1,
    list_of_hosting_stints: [...own.list_of_hosting_stints, { stint_identifier: "refused-offer-check", first_change_count: own.change_count }],
  };
  const unreadableWorld = JSON.stringify("not a world");
  const listOfCases = [
    ["newer game format", { ...ahead, game_format_version: own.game_format_version + 1 }, "That save is from a newer version; refresh to update"],
    ["other game", { ...ahead, game_identifier: `${own.game_identifier}-other` }, "That save is for a different game"],
    ["unreadable world", { ...ahead, world_json: unreadableWorld, world_sha256: await sha256Hex(unreadableWorld) }, "That save could not be read"],
  ];
  const listOfLines = [];
  let isOk = true;
  for (const [label, offered, message] of listOfCases) {
    const writerBefore = saveWriter;
    const worldBefore = rules.worldJson();
    copyExchange.answerByPlayerId.set("p-refused-check", { state: "accepted", report: copyReportFor(offered) });
    const outcome = await copyExchange.offerArrived({ player_id: "p-refused-check", body: JSON.stringify(offered) });
    const note = element("save-note").textContent;
    const isKept = outcome.startsWith("refused_") && Boolean(saveWriter) && saveWriter === writerBefore && rules.worldJson() === worldBefore &&
      state.role === "host" && note === message;
    isOk = isOk && isKept;
    listOfLines.push(`${label}: ${outcome}, "${note}", writer ${saveWriter === writerBefore ? "kept" : "replaced"}`);
  }
  if (!saveWriter) return { ok: false, detail: `${listOfLines.join("; ")}; no save writer` };
  const isUsed = applyOnHost({ player_id: state.playerId, act: "use" }).accepted;
  await saveWriter.flush();
  const saved = (await deviceSaves.getSave(state.saveId)).save_envelope;
  const isWritten = isUsed && saved.change_count > own.change_count && JSON.parse(saved.world_json).use_count === JSON.parse(rules.worldJson()).use_count;
  listOfLines.push(`next change written: change count ${own.change_count} -> ${saved.change_count}, use count ${JSON.parse(saved.world_json).use_count}`);
  return { ok: isOk && isWritten, detail: listOfLines.join("; "), savedUseCount: JSON.parse(saved.world_json).use_count };
}

// A check for the playtest after a handoff: this promoted phone saves the
// room's world (same world id) with the earlier hosting stints plus its own.
async function checkPromotedSave() {
  if (!saveWriter) return { ok: false, detail: "no save writer" };
  await saveWriter.flush();
  const record = await deviceSaves.getSave(state.saveId);
  if (!record) return { ok: false, detail: "no device save" };
  const envelope = record.save_envelope;
  const stintCount = envelope.list_of_hosting_stints.length;
  return {
    ok: envelope.world_identifier === state.worldIdentifier && stintCount >= 2 && state.adoption === ADOPTED_FROM_PARTY_COPY,
    detail: `adoption ${state.adoption}, world ${envelope.world_identifier} (room ${state.worldIdentifier}), ${stintCount} stints, ${envelope.change_count} changes`,
  };
}

// --- Input ---

function wireInput(manifest) {
  input = new ActionInput({ manifest, probe });
  input.addDevice(new KeyboardDevice({ bindings: defaultKeyboardBindings(manifest, GAME_CONFIG.keyboardBindings) }));
  input.addDevice(new PointerDevice({
    canvas, renderer: view, playerFeet: () => state.feet || { x: 0, y: 0 }, actionButton: element("use-button"), buttonAction: "use",
  }));
  input.addDevice(new ThumbStick({ base: element("stick-base"), knob: element("stick-knob"), axis2Action: "move" }));
  input.addDevice(new GamepadDevice({ bindings: defaultGamepadBindings(manifest, GAME_CONFIG.gamepadBindings) }));
  const tilt = input.addDevice(new TiltDevice({
    action: "steer",
    onFallback: (message) => { if (message) element("save-note").textContent = message; },
    onStarted: () => { element("tilt-button").textContent = "Steering by tilting"; },
  }));
  element("tilt-button").addEventListener("click", async () => { state.tiltAnswer = await tilt.requestTilt(); });
}

// --- The frame loop ---

function walkDirection(values) {
  const move = values.move || { x: 0, y: 0 };
  const steer = values.steer || 0;
  let x = move.x + steer;
  let y = move.y;
  if (x !== 0 || y !== 0) { state.route = null; }
  else if (state.route && state.route.length && state.feet) {
    const next = state.route[0];
    x = next.x - state.feet.x;
    y = next.y - state.feet.y;
    if (Math.hypot(x, y) < ROUTE_ARRIVED_WORLD) { state.route.shift(); return walkDirection(values); }
  }
  const length = Math.hypot(x, y);
  return length > 1 ? { x: x / length, y: y / length } : { x, y };
}

function takeTaps(values, now) {
  const listOfTaps = values.walk_to || [];
  if (!listOfTaps.length || !state.feet) return;
  const tap = listOfTaps[listOfTaps.length - 1];
  const column = Math.floor(tap.x / TILE);
  const row = Math.floor(tap.y / TILE);
  state.tapMarker = { x: tap.x, y: tap.y, until: now + TAP_MARKER_MS };
  state.isDrawNeeded = true;
  state.route = rules.route(PLACE_INDEX, state.feet.x, state.feet.y, column, row);
}

function walk(values, elapsedMs) {
  if (!state.feet) return;
  const direction = walkDirection(values);
  if (direction.x === 0 && direction.y === 0) return;
  const stride = (GAME_CONFIG.walkSpeed * elapsedMs) / 1000;
  const step = rules.step(PLACE_INDEX, state.feet.x, state.feet.y, direction.x * stride, direction.y * stride);
  if (step.x === state.feet.x && step.y === state.feet.y) { state.route = null; return; }
  state.feet = { x: step.x, y: step.y };
  state.isDrawNeeded = true;
  if (state.role === "guest") sendFeet();
  else applyOnHost({ player_id: state.playerId, act: "stand", feet_x: step.x, feet_y: step.y });
}

function draw(now) {
  const scale = PIXELS_PER_WORLD_PIXEL;
  const lit = state.world.lamp_lit;
  for (let row = 0; row < ROOM_ROWS.length; row += 1) {
    for (let column = 0; column < ROOM_ROWS[row].length; column += 1) {
      const tile = ROOM_ROWS[row][column];
      context.fillStyle = tile === "#" ? "#3b4256" : tile === "S" ? (lit ? "#7ccf6a" : "#c95a5a") : (lit ? "#f2dc9b" : "#56607a");
      context.fillRect(column * TILE * scale, row * TILE * scale, TILE * scale, TILE * scale);
    }
  }
  for (const walker of state.world.list_of_walkers) {
    const isOwn = walker.player_id === state.playerId;
    const feet = isOwn && state.feet ? state.feet : { x: walker.feet_x, y: walker.feet_y };
    context.fillStyle = isOwn ? "#f3b33d" : "#6fb3e6";
    context.beginPath();
    context.arc(feet.x * scale, (feet.y - 4) * scale, 5 * scale, 0, Math.PI * 2);
    context.fill();
  }
  if (state.feet && !ownWalker()) {
    context.fillStyle = "#f3b33d";
    context.beginPath();
    context.arc(state.feet.x * scale, (state.feet.y - 4) * scale, 5 * scale, 0, Math.PI * 2);
    context.fill();
  }
  if (state.tapMarker && state.tapMarker.until > now) {
    context.strokeStyle = "#ffffff";
    context.lineWidth = scale;
    context.strokeRect((state.tapMarker.x - 4) * scale, (state.tapMarker.y - 4) * scale, 8 * scale, 8 * scale);
  }
}

function frame(now) {
  probe.frameStarted();
  const elapsedMs = lastFrameAt === null ? 0 : Math.min(100, now - lastFrameAt);
  lastFrameAt = now;
  // A tab whose seat moved to another tab only draws (R5-m2).
  const values = state.isStopped ? {} : input.poll().values;
  takeTaps(values, now);
  walk(values, elapsedMs);
  if (values.use && values.use.wasPressed) useSwitch();
  if (state.role !== "guest" && !state.isStopped) rules.advance(elapsedMs);
  if (state.isWorldChanged) {
    readWorld();
    showRoomStatus();
    state.isSnapshotOwed = state.role === "host";
  }
  if (state.isSnapshotOwed && now - state.lastSnapshotAt >= GAME_CONFIG.snapshotEveryMs) { snapshotNow(); state.isSnapshotOwed = false; }
  if (state.role === "host" && state.world.list_of_walkers.length > 1 &&
    (partyCopyPacer.isCopyWaiting() || now - state.lastPartyCopyAt >= PARTY_COPY_EVERY_MS)) sendPartyCopy();
  if (state.isFeetUnsent) sendFeet();
  if (state.tapMarker && state.tapMarker.until <= now) { state.tapMarker = null; state.isDrawNeeded = true; }
  if (state.isDrawNeeded) { draw(now); state.isDrawNeeded = false; }
  input.frameDrawn();
  if (!state.hasDrawnFirstPlayable && state.feet) { probe.firstPlayable(); state.hasDrawnFirstPlayable = true; }
  if (state.isWorldDrawPending && (state.feet || state.role === "guest")) { probe.worldDrawn(); state.isWorldDrawPending = false; }
  probe.frameEnded();
  requestAnimationFrame(frame);
}

// --- Start ---

async function start() {
  rules = await loadRules(GAME_CONFIG.wasmPath, GAME_CONFIG.rulesPrefix);
  wireInput(rules.actionManifest());
  wireInvitePanel();
  wireSaveButtons();
  deviceSaves = await DeviceSaves.open({ game: GAME_CONFIG.game, rules });
  const joinCode = joinCodeFromLocation();
  if (joinCode) {
    state.role = "guest";
    state.isJoinPage = true;
    state.code = joinCode;
    // Every tab of this browser sits in the same seat; a browser that hosts
    // this code joins under a guest id of its own.
    const hostedSaveId = storedValue(GAME_CONFIG.saveKeys.saveId);
    const hostedRecord = hostedSaveId ? await deviceSaves.getSave(hostedSaveId) : null;
    const seat = chooseGuestSeat({
      game: GAME_CONFIG.game, code: joinCode, playerId: state.playerId,
      isHostingCode: Boolean(hostedRecord && hostedRecord.room_code === joinCode), newPlayerId: () => `p-${newSaveId().slice(0, 20)}`,
    });
    state.playerId = seat.playerId;
    state.seatToken = seat.seatToken;
    state.keptWorldToReopen = await findKeptWorldToReopen(joinCode, state.playerId);
    const keptCode = state.keptWorldToReopen && state.keptWorldToReopen.record.room_code;
    if (keptCode && keptCode !== joinCode) {
      // The room was reopened under a new code since this link was sent: go there (R7-m2).
      state.code = keptCode;
      if (state.keptWorldToReopen.tokens.seat_token) state.seatToken = state.keptWorldToReopen.tokens.seat_token;
      keepGuestSeat(GAME_CONFIG.game, keptCode, { playerId: state.playerId, seatToken: state.seatToken });
      try { history.replaceState(null, "", `?join=${keptCode}`); } catch { /* the address stays as it was */ }
    }
  } else {
    state.role = "host";
    await openOrStartHostedWorld();
  }
  renderOtherBranches();
  state.isReady = true;
  showRoomStatus();
  connectRelay();
  requestAnimationFrame(frame);
}

// What the playtest and the soak read and call; the game never depends on it.
window.sampleGame = {
  get isReady() { return state.isReady; },
  get role() { return state.role; },
  get code() { return state.code; },
  get playerId() { return state.playerId; },
  get feet() { return state.feet && { ...state.feet }; },
  get useCount() { return worldNow().use_count; },
  // This player's own uses as the host's rules counted them; a guest's own
  // guess never changes it, so it rises only once the host's world comes back.
  get ownUseCount() {
    const walker = ownWalkerNow();
    return walker ? (walker.use_count || 0) : null;
  },
  // How many of this player's uses the page counts as sent (null until the
  // first sent use after a welcome or a takeover as host).
  get ownUsesSent() { return ownUseTally.sentCount; },
  // True when every use this page sent is in the host's count of its own uses.
  get areOwnUsesAnswered() {
    const walker = ownWalkerNow();
    return ownUseTally.areUsesAnswered(walker ? (walker.use_count || 0) : null);
  },
  get isLampLit() { return worldNow().lamp_lit; },
  get walkerCount() { return worldNow().list_of_walkers.length; },
  get isLinkOpen() { return Boolean(link && link.isOpen()); },
  get welcomeCount() { return state.welcomeCount; },
  get isSeatProven() { return state.isSeatProven; },
  get statusText() { return element("status-line").textContent; },
  get tiltAnswer() { return state.tiltAnswer; },
  get saveId() { return state.saveId; },
  get worldIdentifier() { return state.worldIdentifier; },
  get hasPartyCopy() { return Boolean(state.partyCopy); },
  get adoption() { return state.adoption; },
  get isStopped() { return state.isStopped; },
  get isSaveWriting() { return Boolean(saveWriter); },
  get listOfSeatedPlayerIds() { return [...state.listOfSeatedPlayerIds]; },
  get copyQuestion() { return state.listOfCopyQuestions.length ? state.listOfCopyQuestions[0].text : null; },
  get hasNewerCopyNote() { return !element("newer-copy-note").hidden; },
  // The use count of each other-branch entry, newest kept first.
  async otherBranchUseCounts() {
    return (await deviceSaves.listOfOtherBranches()).map((record) => JSON.parse(record.save_envelope.world_json).use_count);
  },
  async otherBranchesShown() { return Array.from(document.querySelectorAll("#other-branch-list li"), (item) => item.textContent); },
  get inviteUrl() { return state.invite ? state.invite.url : null; },
  inviteQrModules() { return state.invite ? makeQr(state.invite.url).length : 0; },
  worldToPage(x, y) { return view.worldToPage(x, y); },
  flushSave() { return saveWriter ? saveWriter.flush().then(() => true) : Promise.resolve(false); },
  checkSaveRoundTrip,
  checkPromotedSave,
  checkRefusedOffers,
};

start().catch((error) => {
  setStatus("The room could not load");
  console.error(error);
});
