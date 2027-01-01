/**
 * =============================================================================
 * CS:GO Project — kniferound.sp
 *
 * Knife round and side decision. Key customization vs. get5 (Section 5):
 * ONLY the winning team's CAPTAIN may use !stay / !swap / !ct / !t. Other
 * players on the winning team get a rejection message. If the captain does
 * not decide within csgop_knife_decision_time seconds, the fallback is to
 * STAY on current sides (documented fallback, equivalent to get5's default).
 * =============================================================================
 */

void StartKnifeRound() {
  ChangeState(ContState_KnifeRound);
  g_KnifeWinnerTeam = ContTeam_None;

  char cfg[PLATFORM_MAX_PATH];
  g_KnifeCfgCvar.GetString(cfg, sizeof(cfg));
  ExecuteMatchConfigCfg(cfg);

  ServerCommand("mp_warmup_end");
  ServerCommand("mp_restartgame 3");
  Csgop_MessageToAll("{GREEN}KNIFE ROUND{NORMAL} — knives only! Winner chooses their starting side.");
  SendRemoteEvent("knife_round_started", "");
}

/**
 * Called from Event_RoundEnd while in ContState_KnifeRound.
 */
void HandleKnifeRoundEnd(int csWinnerTeam) {
  ContTeam winner = CSTeamToMatchTeam(csWinnerTeam);
  if (winner != ContTeam_1 && winner != ContTeam_2) {
    // Draw or invalid result: decide by alive players, then total HP
    // (mirrors get5's knife tiebreaker).
    winner = KnifeTiebreaker();
  }
  g_KnifeWinnerTeam = winner;
  ChangeState(ContState_WaitingForKnifeRoundDecision);

  // Freeze everyone while the decision is made, exactly as get5 does.
  ServerCommand("mp_pause_match");
  g_KnifeDecisionPauseOn = true;

  int t = view_as<int>(winner);
  char captainName[MAX_NAME_LENGTH] = "the captain";
  int captain = GetCaptainClient(winner);
  if (captain > 0) {
    GetClientName(captain, captainName, sizeof(captainName));
  }
  Csgop_MessageToAll("{GREEN}%s{NORMAL} won the knife round!", g_TeamNames[t]);
  Csgop_MessageToAll("Captain {GREEN}%s{NORMAL}: type {GREEN}!stay{NORMAL}, {GREEN}!swap{NORMAL}, {GREEN}!ct{NORMAL} or {GREEN}!t{NORMAL} to choose your side.",
                    captainName);

  float decisionTime = g_KnifeDecisionTimeCvar.FloatValue;
  Csgop_MessageToAll("If no decision is made within {GREEN}%.0f{NORMAL} seconds, your team will {GREEN}stay{NORMAL}.",
                    decisionTime);
  DeleteTimerSafe(g_KnifeDecisionTimer);
  g_KnifeDecisionTimer = CreateTimer(decisionTime, Timer_KnifeDecisionExpired);

  char details[64];
  Format(details, sizeof(details), "\"winner\": \"team%d\"", t + 1);
  SendRemoteEvent("knife_round_won", details);
}

// Who wins a knife round that ran out of time.
ContTeam KnifeTiebreaker() {
  int aliveCT = 0, aliveT = 0, hpCT = 0, hpT = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsValidClient(i) && IsPlayerAlive(i)) {
      if (GetClientTeam(i) == CS_TEAM_CT) {
        aliveCT++;
        hpCT += GetClientHealth(i);
      } else if (GetClientTeam(i) == CS_TEAM_T) {
        aliveT++;
        hpT += GetClientHealth(i);
      }
    }
  }
  int winningSide;
  if (aliveCT != aliveT) {
    winningSide = (aliveCT > aliveT) ? CS_TEAM_CT : CS_TEAM_T;
  } else if (hpCT != hpT) {
    winningSide = (hpCT > hpT) ? CS_TEAM_CT : CS_TEAM_T;
  } else {
    // Full tie: coin flip.
    winningSide = (GetRandomInt(0, 1) == 0) ? CS_TEAM_CT : CS_TEAM_T;
  }
  ContTeam winner = CSTeamToMatchTeam(winningSide);
  return (winner == ContTeam_None) ? ContTeam_1 : winner;
}

int GetCaptainClient(ContTeam team) {
  if (team != ContTeam_1 && team != ContTeam_2) {
    return -1;
  }
  char auth[AUTH_LENGTH];
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i) && GetAuth(i, auth, sizeof(auth)) &&
        StrEqual(auth, g_TeamCaptainAuths[view_as<int>(team)])) {
      return i;
    }
  }
  return -1;
}

public Action Timer_KnifeDecisionExpired(Handle timer) {
  g_KnifeDecisionTimer = null;
  if (g_GameState == ContState_WaitingForKnifeRoundDecision) {
    // Documented fallback: staying on current sides.
    Csgop_MessageToAll("No decision from the captain — {GREEN}%s{NORMAL} will {GREEN}stay{NORMAL}.",
                      g_TeamNames[view_as<int>(g_KnifeWinnerTeam)]);
    ApplyKnifeDecision(false);
  }
  return Plugin_Handled;
}

// ---------------------------------------------------------------------------
// Side decision commands. Captain-only (the CS:GO Project customization).
// ---------------------------------------------------------------------------
public Action Command_Stay(int client, int args) {
  if (!CheckKnifeDecisionPermission(client)) {
    return Plugin_Handled;
  }
  ApplyKnifeDecision(false);
  return Plugin_Handled;
}

public Action Command_Swap(int client, int args) {
  if (!CheckKnifeDecisionPermission(client)) {
    return Plugin_Handled;
  }
  ApplyKnifeDecision(true);
  return Plugin_Handled;
}

public Action Command_Ct(int client, int args) {
  if (!CheckKnifeDecisionPermission(client)) {
    return Plugin_Handled;
  }
  // Swap only if the winner is not already CT.
  ApplyKnifeDecision(g_TeamSide[view_as<int>(g_KnifeWinnerTeam)] != CS_TEAM_CT);
  return Plugin_Handled;
}

public Action Command_T(int client, int args) {
  if (!CheckKnifeDecisionPermission(client)) {
    return Plugin_Handled;
  }
  ApplyKnifeDecision(g_TeamSide[view_as<int>(g_KnifeWinnerTeam)] != CS_TEAM_T);
  return Plugin_Handled;
}

/**
 * Gatekeeper for the side decision: match state must be
 * waiting_for_knife_decision, and the caller must be the WINNING TEAM'S
 * CAPTAIN (or a moderator overriding). Non-captain members of the winning
 * team are explicitly rejected with an explanation (Section 5).
 */
bool CheckKnifeDecisionPermission(int client) {
  if (g_GameState != ContState_WaitingForKnifeRoundDecision) {
    return false;
  }
  if (client == 0 || IsPlayerModerator(client)) {
    return true;  // Moderator override / console.
  }
  if (!IsValidClient(client)) {
    return false;
  }
  ContTeam team = GetClientMatchTeam(client);
  if (team != g_KnifeWinnerTeam) {
    Csgop_Message(client, "Only the {GREEN}%s{NORMAL} captain may pick a side.",
                 g_TeamNames[view_as<int>(g_KnifeWinnerTeam)]);
    return false;
  }
  if (!IsClientCaptainOfTeam(client, g_KnifeWinnerTeam)) {
    Csgop_Message(client, "Only your team's {GREEN}captain{NORMAL} may decide the side.");
    return false;
  }
  return true;
}

// Puts the teams on the sides the winner chose.
void ApplyKnifeDecision(bool swap) {
  DeleteTimerSafe(g_KnifeDecisionTimer);
  int t = view_as<int>(g_KnifeWinnerTeam);

  if (swap) {
    Csgop_MessageToAll("{GREEN}%s{NORMAL} elected to {GREEN}SWAP{NORMAL} sides.", g_TeamNames[t]);
    SwapTeamSides();
    for (int i = 1; i <= MaxClients; i++) {
      if (IsValidClient(i)) {
        CheckClientTeam(i);
      }
    }
  } else {
    Csgop_MessageToAll("{GREEN}%s{NORMAL} elected to {GREEN}STAY{NORMAL}.", g_TeamNames[t]);
  }

  Call_StartForward(g_OnKnifeRoundWon);
  Call_PushCell(g_KnifeWinnerTeam);
  Call_PushCell(swap);
  Call_Finish();

  char details[96];
  Format(details, sizeof(details), "\"winner\": \"team%d\", \"swapped\": %s",
         t + 1, swap ? "true" : "false");
  SendRemoteEvent("knife_round_decision", details);

  ServerCommand("mp_unpause_match");
  g_KnifeDecisionPauseOn = false;
  StartGoingLive();
}

void SwapTeamSides() {
  int temp = g_TeamSide[TEAM1];
  g_TeamSide[TEAM1] = g_TeamSide[TEAM2];
  g_TeamSide[TEAM2] = temp;
  // League team names and logos follow the team, not the side.
  Branding_ApplySides();
}
