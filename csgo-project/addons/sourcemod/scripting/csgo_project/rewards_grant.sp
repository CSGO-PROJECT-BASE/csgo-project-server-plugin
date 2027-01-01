/**
 * =============================================================================
 * CS:GO Project — rewards_grant.sp
 *
 * Giving the drops at the end of a match: who played enough rounds to get them,
 * and the claim key that stops a match ever paying twice. The host works out the
 * items and gives them (rewards_send.sp, 23 Dec 2026).
 * =============================================================================
 */

/**
 * Builds a claim key for the series that just ended: match id + server port +
 * map number, with anything outside [A-Za-z0-9:._-] replaced.
 *
 * 26 Oct 2026: the key no longer has the time in it. It used to end with the
 * moment the series ended, so the same series paid out a second time if its
 * end was ever run twice (an admin's csgop_endmatch in the gap after the
 * end, say). Now the same match always makes the same key, and the host answers
 * a repeat with its first answer. Only a match with no id of its own ("manual") keeps
 * the time, because every such match would otherwise share one key.
 */
static void BuildClaimKey() {
  char matchId[64];
  strcopy(matchId, sizeof(matchId), g_MatchID);
  for (int i = 0; matchId[i] != '\0'; i++) {
    int c = matchId[i];
    bool fine = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
                c == ':' || c == '.' || c == '_' || c == '-';
    if (!fine) {
      matchId[i] = '_';
    }
  }
  ConVar hostport = FindConVar("hostport");
  if (!StrEqual(g_MatchID, CONFIG_MATCHID_DEFAULT) && g_MatchID[0] != '\0') {
    Format(s_ClaimKey, sizeof(s_ClaimKey), "%s:%d:m%d", matchId, hostport != null ? hostport.IntValue : 0, g_MapNumber);
  } else {
    Format(s_ClaimKey, sizeof(s_ClaimKey), "%s:%d:%d", matchId, hostport != null ? hostport.IntValue : 0, GetTime());
  }
}

// ---------------------------------------------------------------------------
// Who counts as having played the match (25 Sep 2026)
// ---------------------------------------------------------------------------

/** Called from Event_RoundEnd for every live round. */
void Rewards_OnLiveRoundEnd() {
  g_RewardRoundsTotal++;
  char auth[AUTH_LENGTH];
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsAuthedPlayer(i)) {
      continue;
    }
    int side = GetClientTeam(i);
    if (side != CS_TEAM_T && side != CS_TEAM_CT) {
      continue;
    }
    if (!GetAuth(i, auth, sizeof(auth))) {
      continue;
    }
    ContTeam team = GetAuthMatchTeam(auth);
    if (team != ContTeam_1 && team != ContTeam_2) {
      continue;
    }
    // A round they were marked AFK in does not count as played (afk.sp).
    if (Afk_MarkedThisRound(i)) {
      continue;
    }
    int rounds = 0;
    g_RewardRoundsPresent.GetValue(auth, rounds);
    g_RewardRoundsPresent.SetValue(auth, rounds + 1);
  }
}

/** Called from ResetMatchData: a new series starts counting from zero. */
void Rewards_OnMatchReset() {
  if (g_RewardRoundsPresent != null) {
    g_RewardRoundsPresent.Clear();
  }
  g_RewardRoundsTotal = 0;
}

/**
 * True when this roster player was in the game for enough of the series to
 * get match drops: at least csgop_rewards_min_round_share of the rounds played
 * (counted at the end of each live round). Someone who joined at round 14, or
 * left early and never came back, gets nothing, and is told why if they are
 * still on the server.
 */
static bool Rewards_PlayedEnough(const char[] auth) {
  float share = g_RewardsMinRoundShareCvar.FloatValue;
  if (share <= 0.0 || g_RewardRoundsTotal <= 0) {
    return true;
  }
  int present = 0;
  g_RewardRoundsPresent.GetValue(auth, present);
  int needed = RoundToCeil(float(g_RewardRoundsTotal) * share);
  if (present >= needed) {
    return true;
  }
  LogMessage("[CS:GO Project] Rewards: %s was in the game for %d of %d rounds (needs %d) - no match drops.",
             auth, present, g_RewardRoundsTotal, needed);
  int client = FindClientByAuth(auth);
  if (client != -1) {
    Csgop_Message(client, "No match drops: you played {LIGHT_RED}%d{NORMAL} of %d rounds, and drops need at least %d.",
                 present, g_RewardRoundsTotal, needed);
  }
  return false;
}

// ---------------------------------------------------------------------------
// Reward generation & granting
// ---------------------------------------------------------------------------
/**
 * Entry point, called from EndSeries(). Tells the host who of both teams
 * earned drops, in one report.
 */
void Rewards_GrantMatchRewards(ContTeam seriesWinner, bool forfeit) {
  if (!g_RewardsEnabledCvar.BoolValue) {
    return;
  }
  if (seriesWinner != ContTeam_1 && seriesWinner != ContTeam_2) {
    return;
  }
  // Ended early (surrender / forfeit): the winners get their drops, the team
  // that gave up gets none unless csgop_rewards_on_forfeit is 1.
  bool losersPaid = !forfeit || g_RewardsOnForfeitCvar.BoolValue;
  if (!losersPaid) {
    LogMessage("[CS:GO Project] Rewards: the match ended early (forfeit/surrender) - drops for the winning team only (csgop_rewards_on_forfeit 0).");
    Csgop_MessageToAll("The match ended early: {GREEN}%s{NORMAL} get their match drops, {LIGHT_RED}%s{NORMAL} get none.",
                      g_TeamNames[view_as<int>(seriesWinner)],
                      g_TeamNames[seriesWinner == ContTeam_1 ? TEAM2 : TEAM1]);
  }

  char url[512];
  g_RewardsUrlCvar.GetString(url, sizeof(url));
  if (strlen(url) == 0) {
    LogMessage("[CS:GO Project] Rewards: csgop_rewards_url is empty — skipping match drops.");
    return;
  }

  BuildClaimKey();
  char body[DROPS_REPORT_LENGTH];
  Rewards_StartReport(body, sizeof(body), s_ClaimKey);
  int players = 0;
  int winnerIndex = view_as<int>(seriesWinner);
  for (int teamIndex = TEAM1; teamIndex <= TEAM2; teamIndex++) {
    bool won = (teamIndex == winnerIndex);
    if (!won && !losersPaid) {
      continue;  // the team that surrendered / forfeited
    }
    char auth[AUTH_LENGTH];
    for (int i = 0; i < g_TeamAuths[teamIndex].Length && players < DROPS_REPORT_PLAYERS; i++) {
      g_TeamAuths[teamIndex].GetString(i, auth, sizeof(auth));
      // The half-the-rounds rule is for matches played to the end. A match
      // won by forfeit or surrender pays the winners whatever they played.
      if (!forfeit && !Rewards_PlayedEnough(auth)) {
        continue;
      }
      Rewards_AddPlayer(body, sizeof(body), auth, won);
      players++;
    }
  }
  if (players > 0) {
    Rewards_SendReport("match", body);
  }
}
