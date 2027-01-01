/**
 * =============================================================================
 * CS:GO Project — pausing.sp
 *
 * Tactical timeouts (!timeout / .timeout / !pause / !tac — Section 4) and
 * technical pauses (!tech), modeled on get5's pause system:
 *  - Tactical timeouts: captains + moderators only, limited per team per
 *    regulation half (csgop_max_timeouts_per_half) and per overtime period
 *    (csgop_max_timeouts_per_overtime), fixed duration
 *    (csgop_timeout_length_seconds), auto-unpause when the timer runs out.
 *  - Technical pauses: any match player, one per team for the whole game
 *    (csgop_max_tech_pauses, halves and overtime included, 25 Oct 2026),
 *    unpaused when BOTH teams !unpause (or a moderator forces it).
 *  - Admins (26 Oct 2026): an admin who is PLAYING in the match (on team 1
 *    or team 2) is a player for every pause command, csgop_pause and
 *    csgop_unpause included. Their pause comes off their team's count and
 *    obeys the limits, and they unpause the way any player does. Only an
 *    admin who is not on either team (spectating) or the server console
 *    pauses for free and can end any pause alone.
 *  - Freeze time (11 Dec 2026): mp_pause_match only stops the game when the
 *    next round's freeze time begins, so a pause called mid-round used to
 *    start its countdown straight away and could run out before the game
 *    ever stopped. Now every pause waits: the round is played out, and the
 *    tactical timeout clock (and the technical pause's longest time) only
 *    starts once the game has really stopped in freeze time.
 * =============================================================================
 */

// True once the game has really stopped for the pause: a pause has been
// asked for (m_bMatchWaitingForResume) and the round is in freeze time.
bool Pause_GameIsHeld() {
  return GameRules_GetProp("m_bMatchWaitingForResume") != 0 &&
         GameRules_GetProp("m_bFreezePeriod") != 0;
}

// Whether the pause being waited on gets the technical pause's longest-time
// clock (csgop_max_tech_pause_duration) once it holds. Admin pauses do not.
static bool s_PauseUsesLongestClock = false;

bool Pause_InFreezeTimeNow() {
  return GameRules_GetProp("m_bFreezePeriod") != 0;
}

void ResetTacticalTimeouts() {
  g_TacticalTimeoutsUsed[TEAM1] = 0;
  g_TacticalTimeoutsUsed[TEAM2] = 0;
}

// In regulation the cap is per half; in overtime it is per OT period.
int GetMaxTacticalTimeouts() {
  return GetCurrentOvertimePeriod() > 0 ? g_MaxTimeoutsPerOvertimeCvar.IntValue
                                        : g_MaxTimeoutsPerHalfCvar.IntValue;
}

// ---------------------------------------------------------------------------
// Tactical timeout
// ---------------------------------------------------------------------------
public Action Command_TacticalPause(int client, int args) {
  if (g_GameState != ContState_Live) {
    if (IsValidClient(client)) {
      Csgop_Message(client, "Timeouts can only be called while the match is live.");
    }
    return Plugin_Handled;
  }
  if (g_IsPaused) {
    if (IsValidClient(client)) {
      Csgop_Message(client, "The match is already paused.");
    }
    return Plugin_Handled;
  }

  bool isModerator = IsPlayerModerator(client);
  ContTeam team = IsValidClient(client) ? GetClientMatchTeam(client) : ContTeam_None;
  // A moderator who is PLAYING in this match is a player for this purpose
  // (6 Oct 2026): they may still call the timeout whoever the captain is,
  // but it is their team's timeout and comes off their team's count. Only a
  // moderator who is not on either team (spectating, or the server console)
  // pauses for free.
  bool freeModerator = isModerator && team != ContTeam_1 && team != ContTeam_2;

  // Section 4: timeouts are callable by captains and moderators only.
  if (!freeModerator) {
    if (team != ContTeam_1 && team != ContTeam_2) {
      Csgop_Message(client, "You are not on a team in this match.");
      return Plugin_Handled;
    }
    if (!isModerator && !IsClientCaptainOfTeam(client, team)) {
      Csgop_Message(client, "Only your team's {GREEN}captain{NORMAL} (or a moderator) may call a timeout.");
      return Plugin_Handled;
    }
    int t = view_as<int>(team);
    if (g_TacticalTimeoutsUsed[t] >= GetMaxTacticalTimeouts()) {
      Csgop_Message(client, "Your team has no tactical timeouts left this %s.",
                   GetCurrentOvertimePeriod() > 0 ? "overtime" : "half");
      return Plugin_Handled;
    }
    g_TacticalTimeoutsUsed[t]++;
  }

  StartTacticalTimeout(team, freeModerator);
  return Plugin_Handled;
}

// Starts a tactical pause.
void StartTacticalTimeout(ContTeam team, bool byModerator) {
  g_IsPaused = true;
  g_PauseIsTechnical = false;
  g_PausingTeam = team;
  g_PauseHolding = false;
  ServerCommand("mp_pause_match");

  // The clock does not start here: Timer_TacticalTimeoutTick only counts
  // down once the game has stopped in freeze time.
  int seconds = g_TimeoutLengthCvar.IntValue;
  g_PauseSecondsLeft = seconds;
  g_PauseEndTime = 0;

  if (byModerator && (team != ContTeam_1 && team != ContTeam_2)) {
    Csgop_MessageToAll("A {GREEN}moderator{NORMAL} called a timeout ({GREEN}%d{NORMAL} seconds).", seconds);
  } else {
    int t = view_as<int>(team);
    int used = g_TacticalTimeoutsUsed[t];
    int max = GetMaxTacticalTimeouts();
    Csgop_MessageToAll("{GREEN}%s{NORMAL} called a tactical timeout ({GREEN}%d{NORMAL} seconds). [%d/%d used this %s]",
                      g_TeamNames[t], seconds, used, max,
                      GetCurrentOvertimePeriod() > 0 ? "overtime" : "half");
  }
  if (!Pause_InFreezeTimeNow()) {
    Csgop_MessageToAll("The round plays out first: the timeout starts when the next {GREEN}freeze time{NORMAL} begins.");
  }

  DeleteTimerSafe(g_PauseTimer);
  g_PauseTimer = CreateTimer(1.0, Timer_TacticalTimeoutTick, _, TIMER_REPEAT);

  Call_StartForward(g_OnMatchPaused);
  Call_PushCell(team);
  Call_PushCell(false);
  Call_Finish();

  char details[64];
  Format(details, sizeof(details), "\"team\": \"team%d\", \"technical\": false",
         view_as<int>(team) + 1);
  SendRemoteEvent("match_paused", details);
}

// Counts a tactical pause down. Its time only runs once the round is over.
public Action Timer_TacticalTimeoutTick(Handle timer) {
  if (!g_IsPaused || g_PauseIsTechnical) {
    g_PauseTimer = null;
    return Plugin_Stop;
  }
  if (!g_PauseHolding) {
    if (!Pause_GameIsHeld()) {
      // The round is still being played (or is ending): the clock waits.
      return Plugin_Continue;
    }
    g_PauseHolding = true;
    Csgop_MessageToAll("The match is now paused for the timeout ({GREEN}%d{NORMAL} seconds).", g_PauseSecondsLeft);
    PrintHintTextToAll("[CS:GO Project] Timeout: %d seconds remaining", g_PauseSecondsLeft);
    return Plugin_Continue;
  }
  g_PauseSecondsLeft--;
  int remaining = g_PauseSecondsLeft;
  if (remaining <= 0) {
    g_PauseTimer = null;
    Unpause(ContTeam_None, "Timeout over — ");
    return Plugin_Stop;
  }
  if (remaining <= 5 || remaining % 10 == 0) {
    PrintHintTextToAll("[CS:GO Project] Timeout: %d seconds remaining", remaining);
  }
  return Plugin_Continue;
}

// ---------------------------------------------------------------------------
// Technical pause
// ---------------------------------------------------------------------------
public Action Command_TechPause(int client, int args) {
  if (g_GameState != ContState_Live) {
    if (IsValidClient(client)) {
      Csgop_Message(client, "Technical pauses can only be called while the match is live.");
    }
    return Plugin_Handled;
  }
  if (g_IsPaused) {
    return Plugin_Handled;
  }

  ContTeam team = IsValidClient(client) ? GetClientMatchTeam(client) : ContTeam_None;
  bool isModerator = IsPlayerModerator(client);
  if (!isModerator && team != ContTeam_1 && team != ContTeam_2) {
    Csgop_Message(client, "You are not on a team in this match.");
    return Plugin_Handled;
  }

  // The same rule as tactical timeouts: a moderator playing in the match
  // uses their team's technical pauses like anyone else on it.
  if (team == ContTeam_1 || team == ContTeam_2) {
    int t = view_as<int>(team);
    int maxPauses = g_MaxTechPausesCvar.IntValue;
    if (maxPauses > 0 && g_TechPausesUsed[t] >= maxPauses) {
      Csgop_Message(client, "Your team has already used its {LIGHT_RED}technical pause{NORMAL} this game (%d per team per game).", maxPauses);
      return Plugin_Handled;
    }
    g_TechPausesUsed[t]++;
  }

  g_IsPaused = true;
  g_PauseIsTechnical = true;
  g_PausingTeam = team;
  g_TeamReadyForUnpause[TEAM1] = false;
  g_TeamReadyForUnpause[TEAM2] = false;
  // The longest-time clock starts when the game really stops (see
  // Timer_WaitForPauseToHold), not now.
  g_PauseEndTime = 0;
  g_PauseHolding = false;
  s_PauseUsesLongestClock = true;
  ServerCommand("mp_pause_match");
  StartWaitingForPauseToHold();

  if (team == ContTeam_1 || team == ContTeam_2) {
    int t = view_as<int>(team);
    int maxPauses = g_MaxTechPausesCvar.IntValue;
    if (maxPauses > 0) {
      Csgop_MessageToAll("{GREEN}%s{NORMAL} called a {LIGHT_RED}technical pause{NORMAL}. [%d/%d used this game]",
                        g_TeamNames[t], g_TechPausesUsed[t], maxPauses);
    } else {
      Csgop_MessageToAll("{GREEN}%s{NORMAL} called a {LIGHT_RED}technical pause{NORMAL}.", g_TeamNames[t]);
    }
  } else {
    Csgop_MessageToAll("A {GREEN}moderator{NORMAL} called a {LIGHT_RED}technical pause{NORMAL}.");
  }
  if (!Pause_InFreezeTimeNow()) {
    Csgop_MessageToAll("The round plays out first: the game stops when the next {GREEN}freeze time{NORMAL} begins.");
  }
  Csgop_MessageToAll("Both teams must type {GREEN}!unpause{NORMAL} to resume (moderators may force it).");

  Call_StartForward(g_OnMatchPaused);
  Call_PushCell(team);
  Call_PushCell(true);
  Call_Finish();

  char details[64];
  Format(details, sizeof(details), "\"team\": \"team%d\", \"technical\": true",
         view_as<int>(team) + 1);
  SendRemoteEvent("match_paused", details);
  return Plugin_Handled;
}

// Technical and admin pauses have no countdown, but the game still only
// stops at freeze time. This waits for that moment, says so in chat, and
// only then starts the technical pause's longest-time clock.
void StartWaitingForPauseToHold() {
  DeleteTimerSafe(g_PauseTimer);
  g_PauseTimer = CreateTimer(1.0, Timer_WaitForPauseToHold, _, TIMER_REPEAT);
}

public Action Timer_WaitForPauseToHold(Handle timer) {
  if (!g_IsPaused || !g_PauseIsTechnical) {
    g_PauseTimer = null;
    return Plugin_Stop;
  }
  if (!Pause_GameIsHeld()) {
    return Plugin_Continue;
  }
  g_PauseHolding = true;
  if (s_PauseUsesLongestClock) {
    int maxSeconds = g_MaxTechPauseDurationCvar.IntValue;
    g_PauseEndTime = (maxSeconds > 0) ? GetTime() + maxSeconds : 0;
  }
  Csgop_MessageToAll("The match is now {LIGHT_RED}paused{NORMAL}.");
  g_PauseTimer = null;
  return Plugin_Stop;
}

// ---------------------------------------------------------------------------
// Unpause
// ---------------------------------------------------------------------------
public Action Command_Unpause(int client, int args) {
  if (!g_IsPaused) {
    return Plugin_Handled;
  }

  // 26 Oct 2026: only a moderator who is NOT playing in the match (a
  // spectating admin, or the server console) can end a pause alone. An admin
  // on team 1 or team 2 unpauses like any other player below, so they can
  // never end the other team's technical pause by themselves.
  ContTeam callerTeam = IsValidClient(client) ? GetClientMatchTeam(client) : ContTeam_None;
  bool callerPlaying = (callerTeam == ContTeam_1 || callerTeam == ContTeam_2);
  if (IsPlayerModerator(client) && !callerPlaying) {
    Unpause(ContTeam_None, "A moderator unpaused the match — ");
    return Plugin_Handled;
  }

  if (!g_PauseIsTechnical) {
    // Tactical timeouts run their full timer; no early unpause by players.
    Csgop_Message(client, "The tactical timeout will end automatically.");
    return Plugin_Handled;
  }

  ContTeam team = callerTeam;
  if (team != ContTeam_1 && team != ContTeam_2) {
    return Plugin_Handled;
  }

  // If the max tech pause duration ran out, either team may single-handedly
  // unpause (get5 behavior).
  bool durationExceeded = g_PauseEndTime > 0 && GetTime() >= g_PauseEndTime;

  int t = view_as<int>(team);
  if (!g_TeamReadyForUnpause[t]) {
    g_TeamReadyForUnpause[t] = true;
    Csgop_MessageToAll("{GREEN}%s{NORMAL} wants to unpause.", g_TeamNames[t]);
  }

  if (durationExceeded || (g_TeamReadyForUnpause[TEAM1] && g_TeamReadyForUnpause[TEAM2])) {
    Unpause(team, "");
  } else {
    int other = (t == TEAM1) ? TEAM2 : TEAM1;
    Csgop_MessageToAll("Waiting for {GREEN}%s{NORMAL} to type {GREEN}!unpause{NORMAL}.", g_TeamNames[other]);
  }
  return Plugin_Handled;
}

// Ends a pause.
void Unpause(ContTeam unpausingTeam, const char[] messagePrefix) {
  bool wasHolding = g_PauseHolding;
  g_PauseHolding = false;
  g_PauseSecondsLeft = 0;
  g_IsPaused = false;
  g_PauseIsTechnical = false;
  g_PausingTeam = ContTeam_None;
  g_TeamReadyForUnpause[TEAM1] = false;
  g_TeamReadyForUnpause[TEAM2] = false;
  DeleteTimerSafe(g_PauseTimer);
  ServerCommand("mp_unpause_match");
  if (wasHolding) {
    Csgop_MessageToAll("%sthe match is {GREEN}resuming{NORMAL}!", messagePrefix);
  } else {
    // Unpaused before freeze time came round: the game never stopped.
    Csgop_MessageToAll("%sthe pause is {GREEN}called off{NORMAL}, the match carries on.", messagePrefix);
  }

  Call_StartForward(g_OnMatchUnpaused);
  Call_PushCell(unpausingTeam);
  Call_Finish();

  SendRemoteEvent("match_unpaused", "");
}

// ---------------------------------------------------------------------------
// Admin pause/unpause console commands (get5 parity)
// ---------------------------------------------------------------------------
public Action Command_AdminPause(int client, int args) {
  if (g_GameState != ContState_Live) {
    ReplyToCommand(client, "[CS:GO Project] The match is not live.");
    return Plugin_Handled;
  }
  if (g_IsPaused) {
    ReplyToCommand(client, "[CS:GO Project] The match is already paused.");
    return Plugin_Handled;
  }
  // 26 Oct 2026, the owner's rule: an admin who is playing in the match uses
  // their team's technical pause like anyone else, so it counts against
  // their team and is refused (with a chat message) when the team has none
  // left. Only a spectating admin or the server console gets the free admin
  // pause below.
  ContTeam adminTeam = IsValidClient(client) ? GetClientMatchTeam(client) : ContTeam_None;
  if (adminTeam == ContTeam_1 || adminTeam == ContTeam_2) {
    return Command_TechPause(client, args);
  }
  g_IsPaused = true;
  g_PauseIsTechnical = true;  // Admin pauses behave like tech pauses (no timer).
  g_PausingTeam = ContTeam_None;
  g_PauseEndTime = 0;
  g_PauseHolding = false;
  s_PauseUsesLongestClock = false;
  ServerCommand("mp_pause_match");
  StartWaitingForPauseToHold();
  if (Pause_InFreezeTimeNow()) {
    Csgop_MessageToAll("A {GREEN}moderator{NORMAL} paused the match.");
  } else {
    Csgop_MessageToAll("A {GREEN}moderator{NORMAL} paused the match. The round plays out first: the game stops when the next {GREEN}freeze time{NORMAL} begins.");
  }
  SendRemoteEvent("match_paused", "\"team\": \"admin\", \"technical\": true");
  return Plugin_Handled;
}

public Action Command_AdminUnpause(int client, int args) {
  if (!g_IsPaused) {
    ReplyToCommand(client, "[CS:GO Project] The match is not paused.");
    return Plugin_Handled;
  }
  // 26 Oct 2026: an admin playing in the match unpauses the way a player
  // does (both teams type !unpause for a technical pause; a tactical timeout
  // runs its time), the same as sm_unpause.
  ContTeam adminTeam = IsValidClient(client) ? GetClientMatchTeam(client) : ContTeam_None;
  if (adminTeam == ContTeam_1 || adminTeam == ContTeam_2) {
    return Command_Unpause(client, args);
  }
  Unpause(ContTeam_None, "A moderator unpaused the match — ");
  return Plugin_Handled;
}
