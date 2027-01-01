/**
 * =============================================================================
 * CS:GO Project — startrule.sp (22 Dec 2026)
 *
 * What happens when a matchmaking match's connect window runs out, and the
 * short reason sent to the host and written to the log when it cannot start.
 *
 * Found from the servers' own logs (11 to 22 Dec 2026, 85 real failed
 * starts): at the deadline 1 to 3 players were usually missing, and in more
 * than half of them a player had been on the server and dropped with "timed
 * out" (their game froze or crashed) or was still loading. The host marks
 * such a player as "arrived", which is why the numbers showed lobbies where
 * everyone arrived but the match never started.
 *
 * Pure code (no SourceMod calls), so tools\chatsafe-test\startrule_test.sp
 * runs it outside the game.
 * =============================================================================
 */

#define STARTRULE_START 1
#define STARTRULE_WAIT 2
#define STARTRULE_FAIL 3

/**
 * At the deadline (or at a later check while waiting):
 *   expected  players the match needs (10, or 4 in Wingman)
 *   here      match players in the game now
 *   loading   match players connected but still loading, plus people still
 *             connecting who cannot be named yet
 *   crashed   match players who were in this match and dropped with a time-out
 *   waitsUsed extra waits already given (only one is ever given)
 * START when everyone is here. WAIT (once) when every missing player is
 * loading or coming back from a crash. FAIL otherwise.
 */
stock int StartRule_AtDeadline(int expected, int here, int loading, int crashed, int waitsUsed) {
  if (expected > 0 && here >= expected) {
    return STARTRULE_START;
  }
  int missing = expected - here;
  if (waitsUsed == 0 && missing > 0 && loading + crashed >= missing) {
    return STARTRULE_WAIT;
  }
  return STARTRULE_FAIL;
}

/** Copies text (strcopy is a SourceMod call the offline test host does not have). */
stock void StartRule_Copy(char[] out, int maxlen, const char[] text) {
  int i = 0;
  while (text[i] != 0 && i < maxlen - 1) {
    out[i] = text[i];
    i++;
  }
  if (maxlen > 0) {
    out[i] = 0;
  }
}

/**
 * The reason code: one word the host can store and count.
 *   nobody_came      no match player ever got into the game
 *   still_loading    everyone missing was still loading
 *   crashed          everyone missing had dropped with a time-out
 *   left             everyone missing had left by themselves
 *   kicked           everyone missing was removed by the server (ban, launch check)
 *   never_came       everyone missing never got into the game
 *   mixed            more than one of these
 */
stock void StartRule_ReasonCode(int expected, int here, int loading, int crashed, int left, int kicked,
                                int neverCame, int seenEver, char[] out, int maxlen) {
  if (expected <= 0) {
    StartRule_Copy(out, maxlen, "unknown");
    return;
  }
  if (seenEver == 0 && here == 0) {
    StartRule_Copy(out, maxlen, "nobody_came");
    return;
  }
  int kinds = 0;
  if (loading > 0) kinds++;
  if (crashed > 0) kinds++;
  if (left > 0) kinds++;
  if (kicked > 0) kinds++;
  if (neverCame > 0) kinds++;
  if (kinds != 1) {
    StartRule_Copy(out, maxlen, kinds == 0 ? "unknown" : "mixed");
    return;
  }
  if (loading > 0) {
    StartRule_Copy(out, maxlen, "still_loading");
  } else if (crashed > 0) {
    StartRule_Copy(out, maxlen, "crashed");
  } else if (left > 0) {
    StartRule_Copy(out, maxlen, "left");
  } else if (kicked > 0) {
    StartRule_Copy(out, maxlen, "kicked");
  } else {
    StartRule_Copy(out, maxlen, "never_came");
  }
}

// ---------------------------------------------------------------------------
// Review round 2 (22 Dec 2026)
// ---------------------------------------------------------------------------

/** Longest extra wait: the host's own cut-off is 10 minutes from the load. */
#define STARTRULE_MAX_EXTRA_WAIT 150

stock int StartRule_ExtraWait(int setting) {
  if (setting < 0) {
    return 0;
  }
  return setting > STARTRULE_MAX_EXTRA_WAIT ? STARTRULE_MAX_EXTRA_WAIT : setting;
}

/** Same text, letter for letter (strcmp is a SourceMod call). */
stock bool StartRule_Same(const char[] a, const char[] b) {
  int i = 0;
  while (a[i] != 0 && a[i] == b[i]) {
    i++;
  }
  return a[i] == b[i];
}

/**
 * The 30 second send-off belongs to one match. If the host has since ended
 * it and loaded another (a new lobby), the send-off must do nothing: telling
 * the host that the NEW lobby failed would cost its players rating and a
 * no-show ban for a match that never had a chance.
 */
stock bool StartRule_SendOffStillMine(const char[] timerMatch, const char[] loadedMatch, bool readyStage) {
  return readyStage && timerMatch[0] != 0 && StartRule_Same(timerMatch, loadedMatch);
}

/**
 * The saved series file may be deleted after a failed start only before any
 * map has been played. In a best of 3 (Weekly Cup final, Major) it holds the
 * score so far, and a restart needs it to carry on.
 */
stock bool StartRule_MayForgetSeries(int mapNumber, int score1, int score2) {
  return mapNumber == 0 && score1 == 0 && score2 == 0;
}

/** League, Weekly Cup and Major players are not put back in a queue by the host. */
stock bool StartRule_BackInQueue(const char[] kind) {
  char up[12];
  int i = 0;
  while (kind[i] != 0 && i < sizeof(up) - 1) {
    int c = kind[i];
    up[i] = (c >= 'a' && c <= 'z') ? c - 32 : c;
    i++;
  }
  up[i] = 0;
  return !StartRule_Same(up, "LEAGUE") && !StartRule_Same(up, "CUP") && !StartRule_Same(up, "MAJOR");
}

/**
 * Whether a match may still start. Once a start has failed and the host has
 * been told, the lobby is cancelled: even if all the players come back, the
 * match must not start (no result could count, and the players are already
 * back in the queue).
 */
stock bool StartRule_MayStart(bool failedAlready, bool everyoneHere) {
  return !failedAlready && everyoneHere;
}

// Review round 3: the "start failed" mark lives as long as the match does.
#define STARTRULE_EVENT_COUNTDOWN 1   // the connect countdown starts again (a map change, a restore)
#define STARTRULE_EVENT_MATCH_RESET 2 // the match is cleared or replaced

/**
 * What the "start failed" mark is after an event. Only clearing the match
 * clears it: a map change while a dead match is still loaded starts the
 * countdown again, and that match must still never start.
 */
stock bool StartRule_FailedMarkAfter(bool failed, int event) {
  if (event == STARTRULE_EVENT_MATCH_RESET) {
    return false;
  }
  return failed;
}
