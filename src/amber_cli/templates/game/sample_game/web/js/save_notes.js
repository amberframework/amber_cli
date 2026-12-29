// The three save notes the Build a game stories promise (drafting-room#39,
// kit#26), and when each shows in the page's save-note line:
//
// - SAVED_ON_THIS_DEVICE: a write of the host's world, after a player
//   changed it, was stored on this device (FS-261204-9a05).
// - SAVE_NOT_KEPT: the device refused to store a write; play goes on, and the
//   next change tries again (FS-261204-9a05).
// - OPENED_FROM_A_SAVE_FILE: the world from an opened save file is hosted
//   (FS-261204-9a07). Opening a file reloads the page, so the page marks the
//   save in sessionStorage before the reload and takes the mark when it
//   hosts that save.
export const SAVED_ON_THIS_DEVICE = "Saved on this device";
export const SAVE_NOT_KEPT = "This device could not keep the save";
export const OPENED_FROM_A_SAVE_FILE = "Opened from a save file";

const LIST_OF_REPLACEABLE_NOTES = Object.freeze(["", SAVED_ON_THIS_DEVICE, SAVE_NOT_KEPT, OPENED_FROM_A_SAVE_FILE]);

// The save note after a device write, given the note showing now.
// isKept answers whether the device stored the write; isAfterPlayerChange
// whether a player's action changed the world since the last write (the
// writer's changed({ isPlayerChange: true })), rather than the page setting up
// the world it starts with: seating its own walker on a new world or an opened
// file. A refusal always shows. A stored write after a player change replaces
// an empty or save-state note (an opened file's note too) and leaves any other
// note, such as "Invite link copied", showing; any other stored write leaves
// the note as it is.
export function noteAfterDeviceWrite(currentNote, { isKept, isAfterPlayerChange }) {
  if (!isKept) return SAVE_NOT_KEPT;
  if (!isAfterPlayerChange) return currentNote;
  return LIST_OF_REPLACEABLE_NOTES.includes(currentNote) ? SAVED_ON_THIS_DEVICE : currentNote;
}

// The save writer callbacks (DeviceSaves#writerFor's onWritten and
// onWriteRefused) that keep *noteElement*, the page's save-note line, at the
// note each write calls for. *warn* hears a refused write's error.
export function saveNoteWriterCallbacks(noteElement, { warn = () => {} } = {}) {
  const show = (isKept, write) => {
    noteElement.textContent = noteAfterDeviceWrite(noteElement.textContent, { isKept, isAfterPlayerChange: write.isAfterPlayerChange });
  };
  return {
    onWritten: (_record, write) => show(true, write),
    // The device refused the write (a full disk, a private window): play goes
    // on, and the next change writes again.
    onWriteRefused: (error, write) => { warn(error); show(false, write); },
  };
}

// Marks *saveId* as opened from a file, for the page the reload brings up.
// A storage that refuses (a private window) loses only the note.
export function markOpenedFromFile(storage, key, saveId) {
  try { storage.setItem(key, saveId); } catch { /* the note is not shown */ }
}

// True when *saveId* is the save marked as opened from a file. The mark is
// taken either way, so it shows once.
export function takeOpenedFromFileMark(storage, key, saveId) {
  try {
    const marked = storage.getItem(key);
    storage.removeItem(key);
    return Boolean(saveId) && marked === saveId;
  } catch {
    return false;
  }
}
