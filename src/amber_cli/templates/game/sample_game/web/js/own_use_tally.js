// How many uses this page has sent while seated, so the soak knows every use
// it sent has come back from the host before it taps (issue #5).
//
// The tally starts at the page's own walker's use count at its first sent use
// and counts a use only once it left the page: link.send answered true on a
// guest, or the host's own rules accepted it. A welcome and a takeover as host
// start the tally over, because a use in flight across either may never come
// back; the next sent use starts it again from the walker's count then. So the
// promise "settled means every sent use came back" covers the uses sent since
// the last reset: a use in flight across a reset is forgotten, and if it lands
// late it only pushes the count past the tally, which still reads as settled.
export class OwnUseTally {
  constructor() {
    this.sentCount = null;
  }

  // ownUseCountBefore is the walker's use count just before this use;
  // isDelivered answers whether the use left the page.
  noteUse(ownUseCountBefore, isDelivered) {
    if (!isDelivered) return;
    if (this.sentCount === null) this.sentCount = ownUseCountBefore || 0;
    this.sentCount += 1;
  }

  welcomeArrived() {
    this.sentCount = null;
  }

  tookOverAsHost() {
    this.sentCount = null;
  }

  // True when every use counted here is in the host's count of this player's
  // own uses (ownUseCount, null while the page has no walker). Between resets
  // the count never passes the tally, so >= equals === there; across a reset a
  // late use from before it lands one past the tally and the page stays settled.
  areUsesAnswered(ownUseCount) {
    if (ownUseCount === null || ownUseCount === undefined) return false;
    return this.sentCount === null || ownUseCount >= this.sentCount;
  }
}
