/**
 * =============================================================================
 * CS:GO Project — lastround.sp
 *
 * Leaving a match, at the end of it (16 Dec 2026).
 *
 * Two rules, both settled the moment the match ends:
 *
 *  1. Leaving in the last round is not leaving early, when:
 *       - the player left during the round that ended the match,
 *       - they were dead when they left,
 *       - and their team lost that round (and so the match).
 *     Leaving after the last round was already decided does not count
 *     either, win or lose: the match was over.
 *     These players are reported as having finished the match: "disconnected"
 *     is false in the map result (no rating loss for leaving, the match counts
 *     for XP and missions, and the match page does not say "left early"), and
 *     no matchmaking ban. If the reconnect clock had somehow already run out
 *     (a long pause in that last round), that ban is taken back too.
 *
 *  2. Anyone else from the match who is still gone at the end did not come
 *     back. The host is told with player_abandoned ("at_end": true), the same
 *     event the 5 minute reconnect clock sends when it runs out (abandon.sp),
 *     and the host gives the matchmaking ban for leaving a match.
 *
 * Only a match played to its last round can excuse anybody. A forfeit (a
 * whole team gone, !ffw) or a surrender never does: there, leaving is what
 * ended the match.
 *
 * "The last round" is counted with round_start events since the map went
 * live, so it does not depend on when the game moves its own round counter.
 * =============================================================================
 */

// SteamID64 -> [round number when they left, dead (0/1), round already over (0/1)].
static StringMap s_LeftAt = null;
// Players excused by rule 1 at the end of this match.
static ArrayList s_Excused = null;
static int s_RoundNumber = 0;   // round_start events seen while the match was live
static bool s_RoundOver = false;

void LastRound_OnPluginStart() {
  s_LeftAt = new StringMap();
  s_Excused = new ArrayList(ByteCountToCells(AUTH_LENGTH));
  HookEvent("round_start", LastRound_Event_RoundStart, EventHookMode_PostNoCopy);
  HookEvent("round_end", LastRound_Event_RoundEnd, EventHookMode_PostNoCopy);
}

/** A fresh map (every map of a series starts again) or a new match. */
void LastRound_Reset() {
  if (s_LeftAt != null) {
    s_LeftAt.Clear();
  }
  if (s_Excused != null) {
    s_Excused.Clear();
  }
  s_RoundNumber = 0;
  s_RoundOver = false;
}

public void LastRound_Event_RoundStart(Event event, const char[] name, bool dontBroadcast) {
  if (!IsMatchLive()) {
    return;
  }
  s_RoundNumber++;
  s_RoundOver = false;
}

public void LastRound_Event_RoundEnd(Event event, const char[] name, bool dontBroadcast) {
  if (!IsMatchLive()) {
    return;
  }
  s_RoundOver = true;
}

/**
 * A roster player left a live match (OnClientDisconnect, while they are still
 * in the game, so whether they are alive can still be read).
 */
void LastRound_OnRosterLeave(int client, const char[] auth) {
  if (s_LeftAt == null) {
    return;
  }
  int info[3];
  info[0] = s_RoundNumber;
  info[1] = IsPlayerAlive(client) ? 0 : 1;
  info[2] = s_RoundOver ? 1 : 0;
  s_LeftAt.SetArray(auth, info, sizeof(info));
}

/** They came back: whatever they did before no longer matters. */
void LastRound_OnRejoin(const char[] auth) {
  if (s_LeftAt != null) {
    s_LeftAt.Remove(auth);
  }
}

bool LastRound_IsExcused(const char[] auth) {
  return s_Excused != null && s_Excused.FindString(auth) != -1;
}

static bool LastRound_LeftInLastRound(const char[] auth, ContTeam team, ContTeam mapWinner) {
  int info[3];
  if (s_RoundNumber <= 0 || !s_LeftAt.GetArray(auth, info, sizeof(info))) {
    return false;
  }
  if (info[0] != s_RoundNumber) {
    return false;  // left in an earlier round
  }
  if (info[2] == 1) {
    return true;   // the last round was already over: the match was decided
  }
  bool lost = (mapWinner == ContTeam_1 || mapWinner == ContTeam_2) && mapWinner != team;
  return info[1] == 1 && lost;
}

/**
 * Settles both rules for every roster player who is not here right now.
 * Called once, as the match ends, BEFORE the map result is built (the result's
 * "disconnected" flags read LastRound_IsExcused). `playedToEnd` is false for a
 * forfeit or surrender, where nobody is excused.
 */
void LastRound_SettleAtMatchEnd(ContTeam mapWinner, bool playedToEnd) {
  if (s_LeftAt == null) {
    return;
  }
  s_Excused.Clear();
  for (int t = TEAM1; t <= TEAM2; t++) {
    for (int i = 0; i < g_TeamAuths[t].Length; i++) {
      char auth[AUTH_LENGTH];
      g_TeamAuths[t].GetString(i, auth, sizeof(auth));
      if (IsRosterAuthConnected(auth)) {
        continue;
      }
      // Removed by staff or for team kills: dealt with already, not a leaver.
      if (CommunityBan_IsBanned(auth) || TeamHarm_WasRemoved(auth)) {
        continue;
      }

      char name[MAX_NAME_LENGTH];
      GetAuthName(auth, name, sizeof(name));
      char escName[MAX_NAME_LENGTH * 2];
      JsonEscape(name, escName, sizeof(escName));

      if (playedToEnd && LastRound_LeftInLastRound(auth, view_as<ContTeam>(t), mapWinner)) {
        s_Excused.PushString(auth);
        LogMessage("[CS:GO Project] %s (%s) left in the last round, dead or after it was decided, and lost: counted as finishing the match.",
                   name, auth);
        int banned = g_BannedAuths.FindString(auth);
        if (banned != -1) {
          // The reconnect clock ran out during that last round (a long
          // pause). Taken back, in the same shape as a moderator's unban.
          g_BannedAuths.Erase(banned);
          char details[320];
          Format(details, sizeof(details),
                 "\"steamid64\": \"%s\", \"name\": \"%s\", \"max_loss\": false, \"reversed_by\": \"last round rule\"",
                 auth, escName);
          SendRemoteEvent("player_unabandoned", details);
        }
        continue;
      }

      if (IsAuthBanned(auth)) {
        continue;  // the reconnect clock already ran out and told the host
      }

      // Gone at the end and never came back.
      g_BannedAuths.PushString(auth);
      char details[320];
      Format(details, sizeof(details),
             "\"steamid64\": \"%s\", \"name\": \"%s\", \"team\": \"team%d\", \"max_loss\": true, \"at_end\": true",
             auth, escName, t + 1);
      SendRemoteEvent("player_abandoned", details);
      LogMessage("[CS:GO Project] %s (%s) was still gone when the match ended: reported as leaving the match.",
                 name, auth);
    }
  }
}
