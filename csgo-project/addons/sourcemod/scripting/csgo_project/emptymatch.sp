/**
 * =============================================================================
 * CS:GO Project — emptymatch.sp
 *
 * When players have left the match: the win for the team that stayed longest,
 * clearing the whitelist after a match, and going back to warmup when everybody
 * has gone.
 * =============================================================================
 */

/**
 * Both teams leaving (7 Oct 2026).
 *
 * How it was: when the last player left a live match, the match went back to
 * warmup with no result at all, whoever had left first. A team whose
 * opponents had all walked out lost its win unless somebody typed !ffw and
 * waited for the countdown before leaving.
 *
 * How it is: if the player leaving now is the last one on the server, and
 * the OTHER team has already had nobody here for at least the !ffw countdown
 * (csgop_forfeit_countdown, 60 seconds), the leaver's team wins by forfeit
 * through the same code !ffw uses. That is exactly the wait !ffw would have
 * asked of them; they just no longer have to type it. When both teams go
 * within that time of each other (a crash, everybody giving up together)
 * nothing changes: the match goes back to warmup as before.
 *
 * Called from OnClientDisconnect while the leaver is still in the game.
 * Returns true when the forfeit was given.
 */
bool AwardForfeitIfOtherTeamGone(int client) {
  if (g_GameState != ContState_Live || !IsValidClient(client) || IsFakeClient(client)) {
    return false;
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return false;
  }
  ContTeam team = GetAuthRosterTeam(auth);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return false;
  }
  // Is anybody else from either team still here?
  for (int i = 1; i <= MaxClients; i++) {
    if (i == client || !IsAuthedPlayer(i)) {
      continue;
    }
    ContTeam other = GetClientMatchTeam(i);
    if (other == ContTeam_1 || other == ContTeam_2) {
      return false;
    }
  }
  int enemy = (team == ContTeam_1) ? TEAM2 : TEAM1;
  int since = g_TeamEmptySince[enemy];
  int wait = g_ForfeitCountdownCvar.IntValue;
  if (wait < 30) {
    wait = 30;
  }
  if (since <= 0 || GetTime() - since < wait) {
    return false;
  }
  LogMessage("[CS:GO Project] %s had nobody on the server for %d seconds when the last player of %s left; %s win by forfeit.",
             g_TeamNames[enemy], GetTime() - since, g_TeamNames[view_as<int>(team)], g_TeamNames[view_as<int>(team)]);
  DeleteTimerSafe(g_ForfeitTimer);
  g_ForfeitingTeam = ContTeam_None;
  ForfeitMatch(team);
  return true;
}

// Lets everybody in again when a match server is empty for good.
public Action Timer_CheckWhitelistTeardown(Handle timer) {
  if (!g_PendingWhitelistClear) {
    return Plugin_Handled;
  }
  int nonModerators = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i)) {
      char auth[AUTH_LENGTH];
      if (GetAuth(i, auth, sizeof(auth)) && !IsAuthModerator(auth)) {
        nonModerators++;
      }
    }
  }
  if (nonModerators == 0) {
    ClearMatchWhitelist();
    g_PendingWhitelistClear = false;
    LogMessage("[CS:GO Project] All match players left; whitelist cleared.");
  }
  return Plugin_Handled;
}

public Action Timer_CheckMatchAbandoned(Handle timer) {
  if (!IsPostReadyMatchState() || CountConnectedMatchPlayers() > 0) {
    return Plugin_Handled;
  }
  RevertAbandonedMatchToWarmup();
  return Plugin_Handled;
}

/**
 * All match players left after the match went past ready-up: the plugin
 * state would otherwise stay Live while the (now empty) server drops back to
 * warmup, so reconnecting players would see "LIVE" on a warmup server.
 * Revert to warmup, clear all mid-match state and require a fresh !ready.
 */
void RevertAbandonedMatchToWarmup() {
  LogMessage("[CS:GO Project] All match players disconnected mid-match; reverting to warmup so plugin and server state match.");
  SendRemoteEvent("match_abandoned", "");

  StopDemoRecording();
  StopRoundBackups();
  DeleteTimerSafe(g_KnifeDecisionTimer);
  DeleteTimerSafe(g_ForfeitTimer);
  g_ForfeitingTeam = ContTeam_None;
  DeleteTimerSafe(g_PauseTimer);
  if (g_IsPaused || g_KnifeDecisionPauseOn) {
    ServerCommand("mp_unpause_match");
  }
  g_KnifeDecisionPauseOn = false;
  g_IsPaused = false;
  g_PauseIsTechnical = false;
  g_PauseHolding = false;
  g_PausingTeam = ContTeam_None;
  g_TeamReadyForUnpause[TEAM1] = false;
  g_TeamReadyForUnpause[TEAM2] = false;
  g_TeamWantsStop[TEAM1] = false;
  g_TeamWantsStop[TEAM2] = false;
  g_KnifeWinnerTeam = ContTeam_None;
  ResetSurrenderVotes();
  ResetRoundDamageData();
  ResetAbandonState();

  // SetupWarmupStage forces mp_warmup_start, resets ready flags and restarts
  // the connect countdown, so reconnecting players get the !ready prompt.
  ChangeState(ContState_Warmup);
  SetupWarmupStage();
}
