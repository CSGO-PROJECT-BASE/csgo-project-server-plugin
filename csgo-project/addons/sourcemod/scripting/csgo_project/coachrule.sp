/**
 * =============================================================================
 * CS:GO Project — coachrule.sp (22 Dec 2026, review round 2)
 *
 * Which side a coach may coach: only their own match team's side. In warm-up
 * the team lock is off, and the game's own "coach ct" / "coach t" lets anyone
 * pick the OTHER team, then hear their voice chat and watch them all match.
 *
 * Pure code (no SourceMod calls), so tools\chatsafe-test\coachrule_test.sp
 * runs it outside the game. Sides are the game's numbers: 2 = T, 3 = CT.
 * =============================================================================
 */

#define COACHRULE_T 2
#define COACHRULE_CT 3
#define COACHRULE_KEEP 0
#define COACHRULE_STOP -1

/**
 * What to do about someone coaching `coaching` whose own team plays
 * `ownSide` (0 if they are not one of the two match teams).
 * Returns COACHRULE_KEEP, COACHRULE_STOP (stop coaching, plain spectate),
 * or the side to put them back on (their own).
 */
stock int CoachRule_Decide(int coaching, int ownSide) {
  if (coaching != COACHRULE_T && coaching != COACHRULE_CT) {
    return COACHRULE_KEEP;  // not coaching
  }
  if (ownSide != COACHRULE_T && ownSide != COACHRULE_CT) {
    return COACHRULE_STOP;  // not on a match team: may not coach anyone
  }
  if (coaching == ownSide) {
    return COACHRULE_KEEP;
  }
  return ownSide;
}

/** The side a typed "coach" asks for: "t" or "ct" (any case), else 0. */
stock int CoachRule_ParseSide(const char[] arg) {
  if (arg[0] == 0) {
    return 0;
  }
  if ((arg[0] == 't' || arg[0] == 'T') && arg[1] == 0) {
    return COACHRULE_T;
  }
  if ((arg[0] == 'c' || arg[0] == 'C') && (arg[1] == 't' || arg[1] == 'T') && arg[2] == 0) {
    return COACHRULE_CT;
  }
  return 0;
}

/** True if a typed "coach <arg>" may go through as it is. */
stock bool CoachRule_CommandAllowed(const char[] arg, int ownSide) {
  int wanted = CoachRule_ParseSide(arg);
  return wanted != 0 && wanted == ownSide;
}

/**
 * Review round 3 (22 Dec 2026): at half time (and each overtime half time)
 * the plugin swaps its side record when the break starts, but the game only
 * moves the players when the break ends, about 15 seconds later. While that
 * swap is waiting, the side a team really stands on is worked out from where
 * the match players actually are:
 *   agree    = match players standing on the side the record gives their team,
 *   disagree = match players standing on the other side.
 * More disagree: the game has not moved them yet, the team is on the other
 * side. More agree: the game has moved them, the wait is over (swapDone).
 * Nobody to count, or a tie: the game's half-time phase decides.
 */
stock int CoachRule_OtherSide(int side) {
  if (side == COACHRULE_T) {
    return COACHRULE_CT;
  }
  if (side == COACHRULE_CT) {
    return COACHRULE_T;
  }
  return side;
}

stock int CoachRule_RealSide(int recordSide, int agree, int disagree, bool halftimePhase, bool &swapDone) {
  swapDone = false;
  if (disagree > agree) {
    return CoachRule_OtherSide(recordSide);
  }
  if (agree > disagree) {
    swapDone = true;
    return recordSide;
  }
  if (halftimePhase) {
    return CoachRule_OtherSide(recordSide);
  }
  swapDone = true;
  return recordSide;
}
