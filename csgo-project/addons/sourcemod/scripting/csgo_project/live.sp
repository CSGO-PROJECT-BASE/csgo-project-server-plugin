/**
 * =============================================================================
 * CS:GO Project — live.sp
 *
 * Going live, score announcements, halftime handling, the Section 7
 * regulation + overtime ruleset, map completion and series completion.
 *
 * The round numbers below come from the match's game mode rather than being
 * fixed here (see gamemode.sp), so the same code runs both modes:
 *
 *   Competitive  MR15 — first to 16 of max 30 rounds. 15-15 goes to overtime.
 *                Overtime: repeating 6-round periods (3 per side), $10,000
 *                team start each OT half, a period is won by taking 4 of its
 *                6 rounds; 3-3 repeats with another identical period.
 *   Wingman      MR8 — first to 9 of max 16 rounds. 8-8 goes to overtime.
 *                Overtime: repeating 4-round periods (2 per side), $7,000
 *                team start each OT half, a period is won by taking 3 of its
 *                4 rounds; 2-2 repeats with another identical period.
 *
 * Both are implemented via CS:GO's native OT engine configured to exactly
 * these rules (mp_overtime_enable 1 plus the mode's mp_overtime_maxrounds and
 * mp_overtime_startmoney — see cfg/csgo_project/live.cfg and
 * live_wingman.cfg), with a thin announcement layer here tracking OT period
 * numbers. This replaces get5's configurable OT with the fixed
 * CS:GO Project structure.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Going live
// ---------------------------------------------------------------------------
//
// LIVE waits until that restart has really happened. The game ends a round for
// a restart too, and a round ended while LIVE counts as a played round.
#define LIVE_RESTART_SECONDS 1
#define LIVE_FIRST_CHECK 2.0
#define LIVE_NEXT_CHECK 0.5
#define LIVE_GIVE_UP_CHECKS 20

// One number per time of going live, so a timer left over from a match that was
// cancelled in between can never call the next one live.
int g_GoingLiveRun = 0;
int g_GoingLiveChecks = 0;
float g_GoingLiveAt = 0.0;
bool g_GoingLiveRestarted = false;

// Goes live after the knife round.
void StartGoingLive() {
  ChangeState(ContState_GoingLive);

  char cfg[PLATFORM_MAX_PATH];
  GetModeLiveCfg(cfg, sizeof(cfg));
  ExecuteMatchConfigCfg(cfg);

  // The live match config is now loaded: the per-player abandon countdown is
  // active from here on whenever a roster player is out of the game (abandon.sp).
  StartAbandonTracking();

  // Round backups for !stop / csgop_loadbackup (valve backup system). The
  // engine writes the file synchronously at round start, which can cause
  // var spikes on slow disks — csgop_backup_system_enabled 0 turns it off.
  if (g_BackupSystemEnabledCvar.BoolValue) {
    ServerCommand("mp_backup_round_file backup_match_%s", g_MatchID);
  } else {
    StopRoundBackups();
  }

  // Section 9: GOTV recording starts with the live match, not warmup.
  StartDemoRecording();

  Csgop_MessageToAll("The match is starting — {GREEN}GLHF{NORMAL}!");
  ServerCommand("mp_warmup_end");
  g_GoingLiveRun++;
  g_GoingLiveChecks = 0;
  g_GoingLiveAt = GetGameTime();
  g_GoingLiveRestarted = false;
  ServerCommand("mp_restartgame %d", LIVE_RESTART_SECONDS);
  CreateTimer(LIVE_FIRST_CHECK, Timer_AnnounceLive, g_GoingLiveRun);
}

/** Called from Event_RoundStart: the round the restart made, not the one the end of the warm-up made. */
void GoingLive_OnRoundStart() {
  if (g_GameState == ContState_GoingLive && GetGameTime() - g_GoingLiveAt > LIVE_RESTART_SECONDS * 0.5) {
    g_GoingLiveRestarted = true;
  }
}

// Writes LIVE in the chat three times and starts the match.
public Action Timer_AnnounceLive(Handle timer, int run) {
  if (g_GameState != ContState_GoingLive || run != g_GoingLiveRun) {
    return Plugin_Handled;
  }
  if (!g_GoingLiveRestarted) {
    g_GoingLiveChecks++;
    if (g_GoingLiveChecks < LIVE_GIVE_UP_CHECKS) {
      CreateTimer(LIVE_NEXT_CHECK, Timer_AnnounceLive, run);
      return Plugin_Handled;
    }
    LogError("[CS:GO Project] The restart into live was not seen after %d looks. Going live without it.", g_GoingLiveChecks);
  }
  ChangeState(ContState_Live);
  Csgop_MessageToAll("{GREEN}LIVE! LIVE! LIVE!{NORMAL}");
  int halfLength = GetRegulationHalfLength();
  Csgop_MessageToAll("First to {GREEN}%d{NORMAL} rounds wins. %d-%d goes to {GREEN}%d{NORMAL}-round overtime periods ($%d starts).",
                    GetRoundsToWinRegulation(), halfLength, halfLength,
                    GetOvertimeRoundsPerPeriod(), GetOvertimeStartMoney());
  SendRemoteEvent("going_live", "");
  return Plugin_Handled;
}

// ---------------------------------------------------------------------------
// Score handling & OT announcements
// ---------------------------------------------------------------------------
int GetMapScore(int teamIndex) {
  return CS_GetTeamScore(g_TeamSide[teamIndex]);
}

/**
 * Re-derives the team<->side mapping from where the connected roster players
 * actually are. Score attribution (and therefore the Elo winner) depends on
 * g_TeamSide, which is otherwise pure event bookkeeping — if it ever drifts
 * (missed/duplicated announce_phase_end), this self-heals it using the
 * majority of on-side roster players. Keeps the current mapping on a tie.
 */
void RecomputeTeamSidesFromPlayers() {
  int agree = 0;     // players sitting where the current mapping expects
  int disagree = 0;  // players sitting on the opposite side
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsAuthedPlayer(i)) {
      continue;
    }
    ContTeam team = GetClientMatchTeam(i);
    if (team != ContTeam_1 && team != ContTeam_2) {
      continue;
    }
    int side = GetClientTeam(i);
    if (side != CS_TEAM_CT && side != CS_TEAM_T) {
      continue;
    }
    if (side == g_TeamSide[view_as<int>(team)]) {
      agree++;
    } else {
      disagree++;
    }
  }
  if (disagree > agree) {
    LogError("[CS:GO Project] Team/side mapping drifted (%d players on the opposite side, %d matching) — corrected before score attribution.",
             disagree, agree);
    SwapTeamSides();
  }
}

void UpdateAndAnnounceScores() {
  // Continuous self-heal: verify the side mapping every round so score
  // announcements and the eventual winner stay correct even if an engine
  // side-swap event was missed or duplicated.
  RecomputeTeamSidesFromPlayers();
  int score1 = GetMapScore(TEAM1);
  int score2 = GetMapScore(TEAM2);
  int totalRounds = score1 + score2;

  Csgop_MessageToAll("{GREEN}%s{NORMAL} [{GREEN}%d{NORMAL} - {GREEN}%d{NORMAL}] {GREEN}%s{NORMAL}",
                    g_TeamNames[TEAM1], score1, score2, g_TeamNames[TEAM2]);

  char details[128];
  Format(details, sizeof(details), "\"team1_score\": %d, \"team2_score\": %d, \"round\": %d",
         score1, score2, totalRounds);
  SendRemoteEvent("round_end", details);

  // Overtime bookkeeping / announcements.
  int regulationRounds = GetRegulationMaxRounds();
  int halfLength = GetRegulationHalfLength();
  int otPeriodLength = GetOvertimeRoundsPerPeriod();
  if (totalRounds == regulationRounds && score1 == halfLength && score2 == halfLength) {
    Csgop_MessageToAll("{LIGHT_RED}%d-%d{NORMAL} — going to {GREEN}OVERTIME{NORMAL}! %d-round periods, $%d starts, win a period %d rounds to take the map.",
                      halfLength, halfLength, otPeriodLength, GetOvertimeStartMoney(),
                      GetOvertimeRoundsToWinPeriod());
    GrantOvertimeTimeouts();
    SendRemoteEvent("overtime_started", "\"period\": 1");
  } else if (totalRounds > regulationRounds) {
    int otRounds = totalRounds - regulationRounds;
    if (otRounds % otPeriodLength == 0) {
      // A full OT period just completed without the map ending: tied, repeat.
      int nextPeriod = otRounds / otPeriodLength + 1;
      int tiedScore = GetOvertimeTiedPeriodScore();
      Csgop_MessageToAll("Overtime period tied {LIGHT_RED}%d-%d{NORMAL} — starting OT period {GREEN}%d{NORMAL} (same rules).",
                        tiedScore, tiedScore, nextPeriod);
      GrantOvertimeTimeouts();
      char otDetails[32];
      Format(otDetails, sizeof(otDetails), "\"period\": %d", nextPeriod);
      SendRemoteEvent("overtime_started", otDetails);
    }
  }
  // Note: no WriteSeriesStateFile() here. The series state file only holds
  // the config path, map number and series scores, none of which change
  // between rounds — writing it every round was pure redundant disk I/O on
  // the game thread.
}

void GrantOvertimeTimeouts() {
  ResetTacticalTimeouts();
  int max = g_MaxTimeoutsPerOvertimeCvar.IntValue;
  Csgop_MessageToAll("Each team has {GREEN}%d{NORMAL} tactical timeout%s for this overtime period.",
                    max, max == 1 ? "" : "s");
}

int GetCurrentOvertimePeriod() {
  int totalRounds = GetMapScore(TEAM1) + GetMapScore(TEAM2);
  int regulationRounds = GetRegulationMaxRounds();
  if (totalRounds < regulationRounds) {
    return 0;
  }
  return (totalRounds - regulationRounds) / GetOvertimeRoundsPerPeriod() + 1;
}

void AnnounceOvertimeHalfIfApplicable() {
  int period = GetCurrentOvertimePeriod();
  if (period > 0) {
    Csgop_MessageToAll("Overtime period {GREEN}%d{NORMAL} halftime: sides swapped, both teams start with {GREEN}$%d{NORMAL}.",
                      period, GetOvertimeStartMoney());
  }
}

// ---------------------------------------------------------------------------
// Kill/death/assist stats (used by dumpstats + Elo payload)
// ---------------------------------------------------------------------------
public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast) {
  // 7 Oct 2026: only once the match is really live. The seconds (nine then,
  // about two since 20 Dec 2026) of restarts between warmup ending and LIVE used to count too, so players
  // shooting each other while they waited got those kills and deaths in
  // their match record (and team kills there counted towards removal).
  if (g_GameState != ContState_Live) {
    return;
  }
  int victim = GetClientOfUserId(event.GetInt("userid"));
  int attacker = GetClientOfUserId(event.GetInt("attacker"));
  int assister = GetClientOfUserId(event.GetInt("assister"));

  if (victim > 0 && IsValidClient(victim)) {
    AddPlayerStat(victim, STAT_DEATHS, 1);
  }
  // Team kill limit (teamharm.sp). Does its own team checks.
  TeamHarm_OnKill(attacker, victim);
  if (attacker > 0 && attacker != victim && IsValidClient(attacker) &&
      IsValidClient(victim) && GetClientTeam(attacker) != GetClientTeam(victim)) {
    AddPlayerStat(attacker, STAT_KILLS, 1);
    // Counted only on kills that scored, so headshots can never exceed kills
    // and the derived percentage stays in 0..100.
    if (event.GetBool("headshot")) {
      AddPlayerStat(attacker, STAT_HEADSHOTS, 1);
    }
  }
  if (assister > 0 && IsValidClient(assister)) {
    AddPlayerStat(assister, STAT_ASSISTS, 1);
  }
}

/**
 * Round MVP stars. Gated exactly like kills/deaths: only while the match is
 * live and never during the knife round, so warmup and knife MVPs do not
 * inflate the match record.
 */
public void Event_RoundMvp(Event event, const char[] name, bool dontBroadcast) {
  if (g_GameState != ContState_Live) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client > 0 && IsValidClient(client)) {
    AddPlayerStat(client, STAT_MVPS, 1);
  }
}

void AddPlayerStat(int client, int field, int amount) {
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return;
  }
  // Name tracking happens on connect and disconnect; doing a GetClientName +
  // StringMap write per stat event was wasted work in hot event paths.
  int stats[STAT_FIELDS];
  g_PlayerStats.GetArray(auth, stats, STAT_FIELDS);
  stats[field] += amount;
  g_PlayerStats.SetArray(auth, stats, STAT_FIELDS);
}

/**
 * Persists a disconnecting client's pending stats: their last known name and
 * any round damage not yet flushed (stats are keyed by SteamID64, so nothing
 * is lost when the client index is reused).
 */
void FlushClientStats(int client) {
  char auth[AUTH_LENGTH];
  if (GetAuth(client, auth, sizeof(auth))) {
    Names_TrackClient(client, auth);
    if (g_RoundDamageStat[client] > 0) {
      AddPlayerStat(client, STAT_DAMAGE, g_RoundDamageStat[client]);
    }
  }
  g_RoundDamageStat[client] = 0;
}

// ---------------------------------------------------------------------------
// Map & series completion
// ---------------------------------------------------------------------------
void HandleMapCompleted() {
  // Winner determination reads scores through g_TeamSide; verify the mapping
  // against real player positions first so a bookkeeping drift can never
  // report the wrong team as the winner.
  RecomputeTeamSidesFromPlayers();
  int score1 = GetMapScore(TEAM1);
  int score2 = GetMapScore(TEAM2);
  ContTeam mapWinner = (score1 > score2) ? ContTeam_1 : ContTeam_2;
  int winnerIndex = view_as<int>(mapWinner);
  g_TeamSeriesScore[winnerIndex]++;

  char mapName[PLATFORM_MAX_PATH];
  GetCurrentMap(mapName, sizeof(mapName));

  Csgop_MessageToAll("{GREEN}%s{NORMAL} wins map %d ({GREEN}%s{NORMAL}) {GREEN}%d-%d{NORMAL}!",
                    g_TeamNames[winnerIndex], g_MapNumber + 1, mapName,
                    (winnerIndex == TEAM1) ? score1 : score2,
                    (winnerIndex == TEAM1) ? score2 : score1);

  StopDemoRecording(true);

  Call_StartForward(g_OnMapResult);
  Call_PushString(mapName);
  Call_PushCell(mapWinner);
  Call_PushCell(score1);
  Call_PushCell(score2);
  Call_PushCell(g_MapNumber);
  Call_Finish();

  char details[256], escapedMap[128];
  JsonEscape(mapName, escapedMap, sizeof(escapedMap));
  Format(details, sizeof(details),
         "\"map\": \"%s\", \"map_number\": %d, \"winner\": \"team%d\", \"team1_score\": %d, \"team2_score\": %d",
         escapedMap, g_MapNumber, winnerIndex + 1, score1, score2);
  SendRemoteEvent("map_result", details);

  // 16 Dec 2026: on the map that ends the match, settle who left in the last
  // round (counted as finishing) and who is still gone (reported as leaving
  // the match). Before the result is built: its "disconnected" flags read it.
  if (g_TeamSeriesScore[winnerIndex] >= g_NumberOfMapsInSeries / 2 + 1) {
    LastRound_SettleAtMatchEnd(mapWinner, true);
  }

  // One Elo update per completed map (before g_MapNumber moves on and the
  // per-map stats are cleared for the next map of the series).
  ReportMapEloResult(score1, score2, mapWinner, false);

  g_MapNumber++;
  int mapsToWinSeries = g_NumberOfMapsInSeries / 2 + 1;

  if (g_TeamSeriesScore[winnerIndex] >= mapsToWinSeries) {
    EndSeries(mapWinner, false);
  } else {
    WriteSeriesStateFile();
    ChangeState(ContState_PostGame);
    Csgop_MessageToAll("Series score: {GREEN}%s %d - %d %s{NORMAL}. Next map in 15 seconds...",
                      g_TeamNames[TEAM1], g_TeamSeriesScore[TEAM1],
                      g_TeamSeriesScore[TEAM2], g_TeamNames[TEAM2]);
    CreateTimer(15.0, Timer_NextMapInSeries);
  }
}

public Action Timer_NextMapInSeries(Handle timer) {
  if (g_GameState != ContState_PostGame) {
    return Plugin_Handled;
  }
  // Reset per-map stats for the next map.
  g_PlayerStats.Clear();
  ChangeState(ContState_Warmup);
  // Always a fresh map load, even onto the same map (see g_SeriesMapNeedsReload).
  g_SeriesMapNeedsReload = true;
  GoToMapOrSetupWarmup();
  return Plugin_Handled;
}

/**
 * Ends the series: fires forwards, reports to the Elo backend, schedules the
 * whitelist teardown, and returns the server to a no-match state.
 */
void EndSeries(ContTeam seriesWinner, bool forfeit) {
  ChangeState(ContState_PostGame);

  int winnerIndex = view_as<int>(seriesWinner);
  if (seriesWinner == ContTeam_1 || seriesWinner == ContTeam_2) {
    Csgop_MessageToAll("{GREEN}%s{NORMAL} wins the series {GREEN}%d - %d{NORMAL}%s!",
                      g_TeamNames[winnerIndex], g_TeamSeriesScore[winnerIndex],
                      g_TeamSeriesScore[(winnerIndex == TEAM1) ? TEAM2 : TEAM1],
                      forfeit ? " by forfeit" : "");
  } else {
    Csgop_MessageToAll("The match has ended with no winner.");
  }

  StopDemoRecording();
  StopRoundBackups();
  // Which match's round backups to clear away once the server is idle.
  strcopy(g_RoundBackupsToClear, sizeof(g_RoundBackupsToClear), g_MatchID);

  Call_StartForward(g_OnSeriesResult);
  Call_PushCell(seriesWinner);
  Call_PushCell(g_TeamSeriesScore[TEAM1]);
  Call_PushCell(g_TeamSeriesScore[TEAM2]);
  Call_Finish();

  // Section 8: report the final result to the Elo backend.
  // A forfeit skips HandleMapCompleted, so the in-progress map's Elo report
  // fires here at the score it was abandoned at (disconnect flags included).
  if (forfeit) {
    RecomputeTeamSidesFromPlayers();
    // A forfeit or surrender excuses nobody; anyone gone is reported as
    // leaving the match (lastround.sp).
    LastRound_SettleAtMatchEnd(seriesWinner, false);
    ReportMapEloResult(GetMapScore(TEAM1), GetMapScore(TEAM2), seriesWinner, true);
  }
  ReportMatchToEloBackend(seriesWinner, forfeit);

  // Match reward drops: cases + keys for both teams, donor bonus on top
  // (rewards_grant.sp). Never blocks/fails the end-of-match sequence.
  Rewards_GrantMatchRewards(seriesWinner, forfeit);

  DeleteSeriesStateFile();

  // Section 2: the player whitelist is removed once the match concluded and
  // all match players have left. Moderators remain whitelisted forever.
  g_PendingWhitelistClear = true;
  CreateTimer(1.0, Timer_CheckWhitelistTeardown);

  // Return to no-match state shortly after.
  CreateTimer(30.0, Timer_PostGameCleanup);
}

public Action Timer_PostGameCleanup(Handle timer) {
  if (g_GameState == ContState_PostGame) {
    // Force-disconnect everyone 30 seconds after the match completes (this timer
    // is scheduled from EndSeries). Kicking all clients also triggers the
    // whitelist teardown as the last players leave.
    Csgop_MessageToAll("The match is over. Thanks for playing on CS:GO Project! Disconnecting...");
    KickAllPlayers("The match has ended.");
    ChangeState(ContState_None);
    ServerCommand("mp_warmup_start");
  }
  // 18 Nov 2026: the ended match's round backups, and any other old ones,
  // go now, so the next match's map change does not wade through them.
  CleanUpRoundBackups(g_RoundBackupsToClear);
  g_RoundBackupsToClear[0] = '\0';
  return Plugin_Handled;
}
