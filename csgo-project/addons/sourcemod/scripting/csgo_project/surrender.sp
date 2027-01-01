/**
 * =============================================================================
 * CS:GO Project — surrender.sp
 *
 * Surrender (!surrender / !gg) and forfeit-win (!ffw / !cancelffw), modeled
 * on get5's surrender/forfeit system.
 *
 *  - Surrender: every connected player on the surrendering team must vote
 *    (unanimous team vote) while the match is live. The opposing team is then
 *    awarded the map/series.
 *  - !ffw: if the entire enemy team has disconnected, the remaining team may
 *    start a forfeit countdown (csgop_forfeit_countdown seconds). If nobody
 *    from the enemy team reconnects in time, the match is forfeited.
 * =============================================================================
 */

void ResetSurrenderVotes() {
  for (int i = 0; i <= MAXPLAYERS; i++) {
    g_ClientVotedSurrender[i] = false;
  }
}

int CountTeamHumans(ContTeam team) {
  int count = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i) && GetClientMatchTeam(i) == team) {
      count++;
    }
  }
  return count;
}

int CountTeamSurrenderVotes(ContTeam team) {
  int count = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i) && g_ClientVotedSurrender[i] && GetClientMatchTeam(i) == team) {
      count++;
    }
  }
  return count;
}

// Command !ff: votes to give up.
public Action Command_Surrender(int client, int args) {
  if (!g_SurrenderEnabledCvar.BoolValue || g_GameState != ContState_Live ||
      !IsValidClient(client)) {
    return Plugin_Handled;
  }
  ContTeam team = GetClientMatchTeam(client);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return Plugin_Handled;
  }
  if (g_ClientVotedSurrender[client]) {
    return Plugin_Handled;
  }
  g_ClientVotedSurrender[client] = true;

  int votes = CountTeamSurrenderVotes(team);
  int needed = CountTeamHumans(team);
  int t = view_as<int>(team);
  Csgop_MessageToTeam(team, "{LIGHT_RED}%N{NORMAL} voted to surrender ({LIGHT_RED}%d{NORMAL}/%d needed).",
                     client, votes, needed);

  if (votes >= needed) {
    ContTeam winner = (team == ContTeam_1) ? ContTeam_2 : ContTeam_1;
    Csgop_MessageToAll("{LIGHT_RED}%s{NORMAL} has surrendered.", g_TeamNames[t]);
    ForfeitMatch(winner);
  }
  return Plugin_Handled;
}

// Command !ffw: asks for the win when the other team is gone.
public Action Command_Ffw(int client, int args) {
  if (g_GameState != ContState_Live || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  ContTeam team = GetClientMatchTeam(client);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return Plugin_Handled;
  }
  ContTeam enemy = (team == ContTeam_1) ? ContTeam_2 : ContTeam_1;
  if (CountTeamHumans(enemy) > 0) {
    Csgop_Message(client, "You can only claim a forfeit win when the entire enemy team has left.");
    return Plugin_Handled;
  }
  if (g_ForfeitTimer != null) {
    Csgop_Message(client, "A forfeit countdown is already running.");
    return Plugin_Handled;
  }

  g_ForfeitingTeam = enemy;
  int seconds = g_ForfeitCountdownCvar.IntValue;
  Csgop_MessageToAll("{GREEN}%s{NORMAL} claims a forfeit win. {LIGHT_RED}%s{NORMAL} has {GREEN}%d{NORMAL} seconds to reconnect. (!cancelffw to cancel)",
                    g_TeamNames[view_as<int>(team)], g_TeamNames[view_as<int>(enemy)], seconds);
  g_ForfeitTimer = CreateTimer(float(seconds), Timer_ForfeitCountdown);
  return Plugin_Handled;
}

public Action Command_CancelFfw(int client, int args) {
  if (g_ForfeitTimer == null || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  DeleteTimerSafe(g_ForfeitTimer);
  g_ForfeitingTeam = ContTeam_None;
  Csgop_MessageToAll("The forfeit countdown has been {GREEN}cancelled{NORMAL}.");
  return Plugin_Handled;
}

public Action Timer_ForfeitCountdown(Handle timer) {
  g_ForfeitTimer = null;
  if (g_GameState != ContState_Live || g_ForfeitingTeam == ContTeam_None) {
    return Plugin_Handled;
  }
  if (CountTeamHumans(g_ForfeitingTeam) > 0) {
    Csgop_MessageToAll("{GREEN}%s{NORMAL} reconnected in time — the forfeit is cancelled.",
                      g_TeamNames[view_as<int>(g_ForfeitingTeam)]);
    g_ForfeitingTeam = ContTeam_None;
    return Plugin_Handled;
  }
  ContTeam winner = (g_ForfeitingTeam == ContTeam_1) ? ContTeam_2 : ContTeam_1;
  Csgop_MessageToAll("{LIGHT_RED}%s{NORMAL} did not return — match forfeited.",
                    g_TeamNames[view_as<int>(g_ForfeitingTeam)]);
  g_ForfeitingTeam = ContTeam_None;
  ForfeitMatch(winner);
  return Plugin_Handled;
}

/**
 * Awards the series to `winner` by forfeit/surrender: they receive enough map
 * wins to clinch, then the normal series-end path runs (Elo report includes
 * a forfeit flag).
 */
void ForfeitMatch(ContTeam winner) {
  int winnerIndex = view_as<int>(winner);
  int mapsToWinSeries = g_NumberOfMapsInSeries / 2 + 1;
  g_TeamSeriesScore[winnerIndex] = mapsToWinSeries;
  ResetSurrenderVotes();
  EndSeries(winner, true);
}
