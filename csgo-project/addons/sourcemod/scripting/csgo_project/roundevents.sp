/**
 * =============================================================================
 * CS:GO Project — roundevents.sp
 *
 * The game's round events: round start, round end, side swap and match over.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Round events
// ---------------------------------------------------------------------------
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast) {
  ResetRoundDamageData();
  GoingLive_OnRoundStart();
  // 7 Oct 2026: a !stop request and a surrender vote now last for the round
  // they were made in. They used to last for the whole map: one team's !stop
  // from round 2 let the other team restore a round they had just lost in
  // round 20 by typing it once, and a surrender vote from round 3 still
  // counted in round 25.
  if (g_TeamWantsStop[TEAM1] || g_TeamWantsStop[TEAM2]) {
    g_TeamWantsStop[TEAM1] = false;
    g_TeamWantsStop[TEAM2] = false;
    if (g_GameState == ContState_Live) {
      Csgop_MessageToAll("The {GREEN}!stop{NORMAL} request from last round has run out. Both teams must type it in the same round.");
    }
  }
  ResetSurrenderVotes();
  // League scoreboard names: cheap re-check every live round (the cvars are
  // only written when they change), so the restart into live and a round
  // restore both end up with the right name on each side.
  if (IsMatchLive()) {
    Branding_ApplySides();
  }

  if (g_GameState == ContState_PendingRestore) {
    ChangeState(ContState_Live);
    Csgop_MessageToAll("Round restored — match is LIVE.");
    // A restore after a server restart comes back live with no demo rolling;
    // a mid-match !stop restore already has one and this does nothing.
    StartDemoRecording();
  }
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast) {
  if (g_GameState == ContState_KnifeRound) {
    int csWinner = event.GetInt("winner");
    HandleKnifeRoundEnd(csWinner);
    return;
  }

  if (g_GameState == ContState_Live) {
    // Who was in the game for this round (match drops need half the rounds).
    Rewards_OnLiveRoundEnd();
    FlushRoundDamageStats();
    if (g_DamageReportEnabledCvar.BoolValue) {
      PrintDamageReports();
    }
    UpdateAndAnnounceScores();
  }
}

public void Event_SideSwap(Event event, const char[] name, bool dontBroadcast) {
  // Before the match is live the engine never swaps sides; only the knife
  // decision or the coin flip does, and those update g_TeamSide themselves.
  // Flipping the mapping here without players moving inverted team1/team2 for
  // the whole match (wrong Elo winner).
  if (!IsMatchLive()) {
    return;
  }

  // announce_phase_end also fires when overtime starts and when a new OT
  // period begins, but teams only actually switch sides at the regulation
  // halftime and at the halftime of each OT period.
  int regulationRounds = GetRegulationMaxRounds();
  int otPeriodLength = GetOvertimeRoundsPerPeriod();
  int totalRounds = GetMapScore(TEAM1) + GetMapScore(TEAM2);
  int otRounds = totalRounds - regulationRounds;
  bool regulationHalftime = (totalRounds == regulationRounds / 2);
  bool overtimeHalftime =
      (otRounds > 0 && otRounds % otPeriodLength == otPeriodLength / 2);
  if (!regulationHalftime && !overtimeHalftime) {
    // No side swap, but the start of an overtime changes which team-name
    // cvar the engine shows on which side (team_league_branding.sp).
    Branding_ApplySides();
    return;
  }
  // The engine can fire announce_phase_end more than once for the same
  // halftime; a second swap would invert the team<->side mapping.
  if (totalRounds == g_LastSideSwapTotalRounds) {
    return;
  }
  g_LastSideSwapTotalRounds = totalRounds;

  SwapTeamSides();
  // The game moves the players only when the break ends: until then people
  // are placed and checked by Sides_Real (whitelist.sp), not g_TeamSide.
  Sides_OnHalftimeSwap();
  // Moving players between CS teams can reset the clan tag on some builds.
  Branding_ApplyAllClanTags();
  if (regulationHalftime) {
    ResetTacticalTimeouts();
  }
  if (g_GameState == ContState_Live) {
    if (regulationHalftime) {
      Csgop_MessageToAll("Sides have been swapped. Tactical timeouts reset (%d per team this half).",
                        g_MaxTimeoutsPerHalfCvar.IntValue);
    } else {
      AnnounceOvertimeHalfIfApplicable();
    }
  }
}

public void Event_MatchOver(Event event, const char[] name, bool dontBroadcast) {
  if (g_GameState == ContState_Live) {
    HandleMapCompleted();
  }
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast) {
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client > 0) {
    g_LastKnownHealth[client] = 100;
  }
}

// player_hurt / player_death are handled in damagereport.sp / live.sp.
