// Whether the sample game's host page may send party copies, at each moment
// the world it hosts can change (kit#14, review of PR #50). A page whose
// adoption of the room's world was refused holds its own world, not the
// room's, so it sends the room no copy until it holds a world it may send
// again: an adoption that succeeds, a kept world it reopens, or a guest's copy
// it plays from ("Play from theirs"). A host welcome for the world it already
// had (a reconnect, a back/forward cache return) changes nothing it holds, so
// it leaves sending as it was.
export const MOMENT = Object.freeze({
  ADOPTED: "adopted",
  ADOPTION_REFUSED: "adoption_refused",
  REOPENED_KEPT_WORLD: "reopened_kept_world",
  PLAYED_FROM_OFFERED_COPY: "played_from_offered_copy",
  HOST_WELCOME_FOR_HELD_WORLD: "host_welcome_for_held_world",
});

const LIST_OF_MOMENTS_THAT_RESUME = Object.freeze([MOMENT.ADOPTED, MOMENT.REOPENED_KEPT_WORLD, MOMENT.PLAYED_FROM_OFFERED_COPY]);

// Whether sending is stopped after *moment*, given whether it was before.
// An unknown moment throws, so a new call site names its rule here.
export function isSendingStoppedAfter(moment, isStoppedBefore) {
  if (moment === MOMENT.ADOPTION_REFUSED) return true;
  if (LIST_OF_MOMENTS_THAT_RESUME.includes(moment)) return false;
  if (moment === MOMENT.HOST_WELCOME_FOR_HELD_WORLD) return isStoppedBefore;
  throw new Error(`unknown party copy sending moment: ${moment}`);
}

// Applies *moment* to *pacer* (a PartyCopyPacer: stopSending, resumeSending,
// isSendingStopped).
export function applySendingMoment(pacer, moment) {
  const isStopped = isSendingStoppedAfter(moment, pacer.isSendingStopped());
  if (isStopped) pacer.stopSending();
  else pacer.resumeSending();
}
