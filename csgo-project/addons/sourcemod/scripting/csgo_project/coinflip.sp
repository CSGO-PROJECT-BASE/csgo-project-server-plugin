/**
 * =============================================================================
 * CS:GO Project — coinflip.sp
 *
 * The Wingman side decision. Where competitive plays a knife round and lets
 * the winning captain choose, Wingman decides starting sides with a coin flip
 * the moment both teams have connected and readied up. Nobody chooses and
 * nobody can contest it, so there is no decision window and no captain
 * command: the flip is announced to everyone, players are moved onto their
 * sides, and the match goes live.
 *
 * The result is also pushed to the event stream as a "coin_flip" event so the
 * launcher and the coordinator can show the same thing the players saw.
 * =============================================================================
 */

// Seconds between the flip being announced and the result, and between the
// result and the match going live. Purely for readability in chat.
#define COIN_FLIP_SUSPENSE_TIME 3.0
#define COIN_FLIP_TO_LIVE_TIME 3.0

/**
 * Entry point from readyup.sp, in place of StartKnifeRound() for modes that
 * do not use a knife round.
 */
void StartCoinFlip() {
  ChangeState(ContState_CoinFlip);
  Csgop_MessageToAll("Both teams are ready — flipping a {GREEN}coin{NORMAL} for starting sides...");
  PrintHintTextToAll("[CS:GO Project] Coin flip for starting sides...");
  SendRemoteEvent("coin_flip_started", "");
  CreateTimer(COIN_FLIP_SUSPENSE_TIME, Timer_CoinFlipResult);
}

// The coin has fallen: puts everybody on their side.
public Action Timer_CoinFlipResult(Handle timer) {
  if (g_GameState != ContState_CoinFlip) {
    return Plugin_Handled;
  }

  bool team1StartsCT = (GetRandomInt(0, 1) == 0);
  g_TeamSide[TEAM1] = team1StartsCT ? CS_TEAM_CT : CS_TEAM_T;
  g_TeamSide[TEAM2] = team1StartsCT ? CS_TEAM_T : CS_TEAM_CT;

  // Move everyone onto the side their team just drew.
  for (int i = 1; i <= MaxClients; i++) {
    if (IsValidClient(i)) {
      CheckClientTeam(i);
    }
  }

  int ctTeam = team1StartsCT ? TEAM1 : TEAM2;
  int tTeam = team1StartsCT ? TEAM2 : TEAM1;

  Csgop_MessageToAll("{GREEN}COIN FLIP{NORMAL}: {GREEN}%s{NORMAL} start as {GREEN}Counter-Terrorists{NORMAL}.",
                    g_TeamNames[ctTeam]);
  Csgop_MessageToAll("{GREEN}%s{NORMAL} start as {GREEN}Terrorists{NORMAL}. Sides swap at halftime.",
                    g_TeamNames[tTeam]);
  PrintHintTextToAll("[CS:GO Project] %s start CT — %s start T",
                     g_TeamNames[ctTeam], g_TeamNames[tTeam]);

  char details[512], ct[128], t[128];
  JsonEscape(g_TeamNames[ctTeam], ct, sizeof(ct));
  JsonEscape(g_TeamNames[tTeam], t, sizeof(t));
  Format(details, sizeof(details),
         "\"ct_team\": \"team%d\", \"t_team\": \"team%d\", \"ct_team_name\": \"%s\", \"t_team_name\": \"%s\"",
         ctTeam + 1, tTeam + 1, ct, t);
  SendRemoteEvent("coin_flip", details);

  Call_StartForward(g_OnCoinFlip);
  Call_PushCell(team1StartsCT ? ContTeam_1 : ContTeam_2);
  Call_Finish();

  CreateTimer(COIN_FLIP_TO_LIVE_TIME, Timer_CoinFlipGoLive);
  return Plugin_Handled;
}

public Action Timer_CoinFlipGoLive(Handle timer) {
  if (g_GameState != ContState_CoinFlip) {
    return Plugin_Handled;
  }
  StartGoingLive();
  return Plugin_Handled;
}
