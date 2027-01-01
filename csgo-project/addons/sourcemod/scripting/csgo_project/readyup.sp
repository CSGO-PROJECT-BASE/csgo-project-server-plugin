/**
 * =============================================================================
 * CS:GO Project — readyup.sp
 *
 * Ready-up system (!ready/!r/!unready, csgop_forceready) plus the 5-minute
 * connect countdown before warmup/knife round may begin (Section 6).
 * =============================================================================
 */

#include "csgo_project/startrule.sp"

int g_MatchLoadedTime = 0;

// ---------------------------------------------------------------------------
// Why a matchmaking match could not start (22 Dec 2026).
//
// The servers' own logs for 11 to 22 Dec showed 85 real failed starts. At the
// deadline 1 to 3 players were usually missing, and in more than half a
// player had been on the server and dropped with "timed out" (game froze or
// crashed) or was still loading. Now:
//   * one extra wait (csgop_start_extra_wait, 120 s) is given when everyone
//     missing is still loading or coming back from a crash, and the match
//     starts as soon as all are in;
//   * during the 30 seconds before everyone is sent off, the match still
//     starts if everyone is in;
//   * the reason and the numbers are written to the log and sent to the host
//     with the "match failed to start" call;
//   * the saved series file is deleted, so a server restart no longer loads
//     the same failed match again (37 such repeats in those 12 days, each one
//     keeping a server busy).
// Matches loaded by hand (no abort_url) keep the old rules.
// ---------------------------------------------------------------------------
ConVar g_StartExtraWaitCvar;
static StringMap s_StartSeen;   // SteamID64 -> 1: was in the game during this connect window
static StringMap s_StartDrop;   // SteamID64 -> 1 timed out, 2 left, 3 removed by the server
static int s_StartWaitsUsed = 0;
static bool s_StartFailing = false;
// Review round 2: the 30 second send-off belongs to one match only.
static Handle s_SendOffTimer = null;
static char s_SendOffMatch[CSGOP_MATCH_ID_LENGTH];

/** Called by ResetMatchData: a cleared or replaced match has no send-off waiting. */
void ReadyUp_OnMatchReset() {
  DeleteTimerSafe(s_SendOffTimer);
  s_SendOffMatch[0] = '\0';
  s_StartFailing = StartRule_FailedMarkAfter(s_StartFailing, STARTRULE_EVENT_MATCH_RESET);
}

static void StartWatch_Reset() {
  if (s_StartSeen == null) {
    s_StartSeen = new StringMap();
    s_StartDrop = new StringMap();
  }
  s_StartSeen.Clear();
  s_StartDrop.Clear();
  s_StartWaitsUsed = 0;
  // Not cleared here: a map change while a dead match is loaded starts the
  // countdown again, and that match must still never start (review round 3).
  s_StartFailing = StartRule_FailedMarkAfter(s_StartFailing, STARTRULE_EVENT_COUNTDOWN);
}

static bool StartWatch_On() {
  return s_StartSeen != null && IsReadyStage() && IsMatchmakingMatch() && !s_StartFailing;
}

/** SteamID64 of a connected human once Steam has checked them, even while they are still loading. */
static bool StartWatch_Auth(int client, char[] auth, int maxlen) {
  return IsClientConnected(client) && !IsFakeClient(client) && IsClientAuthorized(client) &&
         GetClientAuthId(client, AuthId_SteamID64, auth, maxlen);
}

/** Writes down everyone in the game now (called every 15 seconds and at a drop). */
static void StartWatch_MarkSeen() {
  char auth[AUTH_LENGTH];
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientInGame(i) && StartWatch_Auth(i, auth, sizeof(auth))) {
      s_StartSeen.SetValue(auth, 1);
    }
  }
}

// A player left during the warm-up of a match that is about to start.
public Action StartWatch_Event_Disconnect(Event event, const char[] name, bool dontBroadcast) {
  if (!StartWatch_On()) {
    return Plugin_Continue;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  char auth[AUTH_LENGTH];
  if (client <= 0 || !StartWatch_Auth(client, auth, sizeof(auth))) {
    return Plugin_Continue;
  }
  if (IsClientInGame(client)) {
    s_StartSeen.SetValue(auth, 1);
  }
  char reason[128];
  event.GetString("reason", reason, sizeof(reason));
  int kind = 2;  // left by themselves
  if (StrContains(reason, "timed out", false) != -1) {
    kind = 1;
  } else if (StrContains(reason, "[CS:GO Project]") != -1 || StrContains(reason, "CS:GO Project", false) != -1 ||
             StrContains(reason, "banned", false) != -1 || StrContains(reason, "kicked", false) != -1) {
    kind = 3;
  }
  s_StartDrop.SetValue(auth, kind);
  return Plugin_Continue;
}

/** Counts every match player by where they are now. */
static void StartWatch_Count(int &here, int &loading, int &crashed, int &left, int &kicked, int &neverCame, int &seenEver) {
  here = 0; loading = 0; crashed = 0; left = 0; kicked = 0; neverCame = 0; seenEver = 0;
  StringMap present = new StringMap();  // SteamID64 -> 1 in game, 2 still loading
  char auth[AUTH_LENGTH];
  int unnamed = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsClientConnected(i) || IsFakeClient(i) || IsClientSourceTV(i) || IsClientReplay(i)) {
      continue;
    }
    if (StartWatch_Auth(i, auth, sizeof(auth))) {
      present.SetValue(auth, IsClientInGame(i) ? 1 : 2);
    } else {
      unnamed++;  // still connecting: Steam has not said who they are yet
    }
  }
  for (int t = 0; t < 2; t++) {
    for (int k = 0; k < g_TeamAuths[t].Length; k++) {
      g_TeamAuths[t].GetString(k, auth, sizeof(auth));
      int where, kind, dummy;
      bool seen = s_StartSeen.GetValue(auth, dummy);
      if (present.GetValue(auth, where)) {
        if (where == 1) {
          here++;
          seen = true;
        } else {
          loading++;
        }
      } else if (s_StartDrop.GetValue(auth, kind)) {
        if (kind == 1) {
          crashed++;
        } else if (kind == 3) {
          kicked++;
        } else {
          left++;
        }
      } else {
        neverCame++;
      }
      if (seen) {
        seenEver++;
      }
    }
  }
  delete present;
  // Someone still connecting may be a missing match player.
  int missing = g_PlayersPerTeam * 2 - here;
  if (unnamed > 0 && missing > loading + crashed) {
    int add = unnamed < missing - loading - crashed ? unnamed : missing - loading - crashed;
    loading += add;
    neverCame = neverCame > add ? neverCame - add : 0;
  }
}

/** Ready everyone here and start (the countdown ran out, or everyone came in during a wait). */
static void StartWatch_StartNow(const char[] why) {
  g_CountdownTimer = null;
  Csgop_MessageToAll("%s", why);
  ReadyEveryoneConnected();
  OnAllPlayersReady();
}
// Alternates the 15s ready-stage prompt between the connect count and the ready count.
static bool s_ShowConnected = true;

// ---------------------------------------------------------------------------
// Ready-up split from connecting (25 Oct 2026).
//
// The numbers export for 28 Sep to 25 Oct showed 58 of the 137 cancelled 5v5
// matches had every game open the whole time: players sat on the server until
// the 5 minutes ran out because somebody never typed !ready. The same 5
// minutes had to cover getting in AND readying, and the last of the ten
// usually only gets in about two and a half minutes along.
//
// Now, for matches the matchmaking host sent (they carry an abort_url):
//   * a player on a team is readied automatically once they have been on the
//     server for csgop_auto_ready_seconds (60 by default, 0 turns it off);
//   * when the 5 minutes run out with every expected player connected, the
//     match starts instead of failing. Only a missing player fails it now.
// Matches loaded by hand (Major, scrims) are left exactly as they were.
// ---------------------------------------------------------------------------
ConVar g_AutoReadySecondsCvar;
Handle g_AutoReadyTimer = null;
static int s_AutoReadySeenAt[MAXPLAYERS + 1];
static int s_AutoReadyUserId[MAXPLAYERS + 1];
static bool s_AutoReadyTold[MAXPLAYERS + 1];

void CreateReadyUpConVars() {
  g_StartExtraWaitCvar = CreateConVar("csgop_start_extra_wait", "120",
      "Matchmaking matches only: when the connect countdown ends and everyone missing is still loading or coming back from a crash, wait this many more seconds, once (0 = off).",
      _, true, 0.0, true, float(STARTRULE_MAX_EXTRA_WAIT));
  HookEvent("player_disconnect", StartWatch_Event_Disconnect, EventHookMode_Pre);
  g_AutoReadySecondsCvar = CreateConVar("csgop_auto_ready_seconds", "60",
      "Matchmaking matches only: seconds a team player can be on the server before they are readied automatically (0 = off). "
      ... "When the connect countdown ends with everyone connected, the match starts instead of failing.");
}

// A match the matchmaking host sent. Only those have an abort_url; a Major or
// scrim config loaded by an admin does not, and keeps manual ready-up.
bool IsMatchmakingMatch() {
  return g_AbortUrl[0] != '\0';
}

bool AutoReadyActive() {
  return IsMatchmakingMatch() && g_AutoReadySecondsCvar != null && g_AutoReadySecondsCvar.IntValue > 0 &&
         g_GameState == ContState_Warmup;
}

void StartAutoReady() {
  DeleteTimerSafe(g_AutoReadyTimer);
  for (int i = 0; i <= MAXPLAYERS; i++) {
    s_AutoReadySeenAt[i] = 0;
    s_AutoReadyUserId[i] = 0;
    s_AutoReadyTold[i] = false;
  }
  if (!AutoReadyActive()) {
    return;
  }
  g_AutoReadyTimer = CreateTimer(5.0, Timer_AutoReady, _, TIMER_REPEAT);
}

// Makes players ready by themselves after a while.
public Action Timer_AutoReady(Handle timer) {
  if (!IsReadyStage() || !AutoReadyActive()) {
    g_AutoReadyTimer = null;
    return Plugin_Stop;
  }
  int now = GetTime();
  int wait = g_AutoReadySecondsCvar.IntValue;
  bool readiedSomeone = false;
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsAuthedPlayer(i)) {
      s_AutoReadySeenAt[i] = 0;
      s_AutoReadyUserId[i] = 0;
      s_AutoReadyTold[i] = false;
      continue;
    }
    ContTeam team = GetClientMatchTeam(i);
    if (team != ContTeam_1 && team != ContTeam_2) {
      continue;
    }
    // A different player in the same slot starts their own clock.
    int userId = GetClientUserId(i);
    if (s_AutoReadyUserId[i] != userId) {
      s_AutoReadyUserId[i] = userId;
      s_AutoReadySeenAt[i] = now;
      s_AutoReadyTold[i] = false;
    }
    if (g_ClientReady[i]) {
      continue;
    }
    if (!s_AutoReadyTold[i]) {
      s_AutoReadyTold[i] = true;
      Csgop_Message(i, "Type {GREEN}!ready{NORMAL} when you are set. You will be readied automatically in {GREEN}%d{NORMAL} seconds.",
                   wait - (now - s_AutoReadySeenAt[i]) > 0 ? wait - (now - s_AutoReadySeenAt[i]) : 0);
    }
    if (now - s_AutoReadySeenAt[i] >= wait) {
      g_ClientReady[i] = true;
      readiedSomeone = true;
      Csgop_MessageToAll("{GREEN}%N{NORMAL} was readied automatically. (%d/%d players ready)", i,
                        CountReadyPlayers(), CountConnectedMatchPlayers());
    }
  }
  if (readiedSomeone) {
    CheckAllReady();
  }
  return Plugin_Continue;
}

// The countdown ran out with everyone here: whoever is still not ready is
// readied now and the match goes ahead.
void ReadyEveryoneConnected() {
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsAuthedPlayer(i) || g_ClientReady[i]) {
      continue;
    }
    ContTeam team = GetClientMatchTeam(i);
    if (team == ContTeam_1 || team == ContTeam_2) {
      g_ClientReady[i] = true;
    }
  }
}

void ResetReadyStatus() {
  for (int i = 0; i <= MAXPLAYERS; i++) {
    g_ClientReady[i] = false;
  }
}

// ---------------------------------------------------------------------------
// Connect countdown (Section 6): all expected players get 5 minutes
// (csgop_time_to_start) to connect before the match may begin.
// ---------------------------------------------------------------------------
void StartConnectCountdown() {
  DeleteTimerSafe(g_CountdownTimer);
  g_MatchLoadedTime = GetTime();
  g_CountdownEndTime = GetTime() + g_TimeToStartCvar.IntValue;
  StartWatch_Reset();
  // The connect prompt is shown immediately below, so the first timer fire (in
  // 15s) shows the ready check; the two then alternate every 15 seconds.
  s_ShowConnected = false;
  g_CountdownTimer = CreateTimer(15.0, Timer_ReadyPrompt, _, TIMER_REPEAT);
  StartAutoReady();
  AnnounceConnectStatus();
}

/**
 * Runs every 15 seconds through the whole ready stage. It alternates between a
 * "how many connected" prompt and a "how many readied up" prompt (so in one
 * minute players see two of each), and enforces the connect deadline: if the
 * time runs out before the match has started, the start has failed and everyone
 * is force-disconnected after 30 seconds (see HandleFailedStart).
 */
public Action Timer_ReadyPrompt(Handle timer) {
  if (!IsReadyStage()) {
    g_CountdownTimer = null;
    return Plugin_Stop;
  }

  if (StartWatch_On()) {
    StartWatch_MarkSeen();
    // In the extra wait: start as soon as everyone is in.
    if (s_StartWaitsUsed > 0 && AllExpectedPlayersConnected()) {
      StartWatch_StartNow("Everyone is here now. Anyone not ready has been readied - starting.");
      return Plugin_Stop;
    }
  }

  if (GetTime() >= g_CountdownEndTime) {
    // Review round 3: a dead match (its start already failed and the host
    // told) that is still loaded after a map change never starts, and the
    // host is not told a second time.
    if (s_StartFailing) {
      g_CountdownTimer = null;
      return Plugin_Stop;
    }
    // 25 Oct 2026: on a matchmaking match, everyone being here is enough.
    // Nobody is cancelled for a missing !ready any more; only a missing
    // player fails the start.
    if (IsMatchmakingMatch() && AllExpectedPlayersConnected()) {
      // Straight to the start: the minimum warmup time (if any) has long
      // passed and every connected player is now ready.
      char line[160];
      Format(line, sizeof(line), "Time is up and all {GREEN}%d{NORMAL} players are here. Anyone not ready has been readied - starting.",
             g_PlayersPerTeam * 2);
      StartWatch_StartNow(line);
      return Plugin_Stop;
    }
    // 22 Dec 2026: one extra wait when everyone missing is still loading or
    // coming back from a crash (startrule.sp).
    if (StartWatch_On() && StartRule_ExtraWait(g_StartExtraWaitCvar.IntValue) > 0) {
      int here, loading, crashed, left, kicked, neverCame, seenEver;
      StartWatch_Count(here, loading, crashed, left, kicked, neverCame, seenEver);
      if (StartRule_AtDeadline(g_PlayersPerTeam * 2, here, loading, crashed, s_StartWaitsUsed) == STARTRULE_WAIT) {
        s_StartWaitsUsed++;
        int wait = StartRule_ExtraWait(g_StartExtraWaitCvar.IntValue);
        g_CountdownEndTime = GetTime() + wait;
        int missing = g_PlayersPerTeam * 2 - here;
        LogMessage("[CS:GO Project] Connect time is up with %d of %d in the game (%d loading, %d back from a time-out): waiting %d more seconds once.",
                   here, g_PlayersPerTeam * 2, loading, crashed, wait);
        Csgop_MessageToAll("%d player%s still loading or reconnecting. Waiting up to {GREEN}%d{NORMAL} more seconds - the match starts as soon as everyone is in.",
                          missing, missing == 1 ? " is" : "s are", wait);
        return Plugin_Continue;
      }
    }
    // The deadline passed without the match starting (all-connected + all-ready
    // would already have started it) -> failed start.
    g_CountdownTimer = null;
    HandleFailedStart();
    return Plugin_Stop;
  }

  if (s_ShowConnected) {
    AnnounceConnectStatus();
  } else {
    AnnounceReadyStatus();
  }
  s_ShowConnected = !s_ShowConnected;
  return Plugin_Continue;
}

/**
 * Called when the connect/ready deadline passes without the match starting.
 * Announces the failure and force-disconnects everyone after 30 seconds.
 */
void HandleFailedStart() {
  if (IsMatchmakingMatch()) {
    int here, loading, crashed, left, kicked, neverCame, seenEver;
    if (s_StartSeen != null) {
      StartWatch_Count(here, loading, crashed, left, kicked, neverCame, seenEver);
    } else {
      here = CountConnectedMatchPlayers();
    }
    // Nobody is named: the players here did nothing wrong, and a player
    // whose game crashed did not choose to leave.
    Csgop_MessageToAll("The match {LIGHT_RED}could not start{NORMAL}: only {GREEN}%d{NORMAL} of %d players got into the game in time.",
                      here, g_PlayersPerTeam * 2);
    if (StartRule_BackInQueue(g_MatchKind)) {
      Csgop_MessageToAll("Nobody here is at fault. You keep your place at the front of the queue for your next search.");
    } else {
      Csgop_MessageToAll("Nobody here is at fault. The organisers of this League, Cup or Major match will sort out what happens next.");
    }
  } else {
    Csgop_MessageToAll("The match {LIGHT_RED}failed to start{NORMAL} — not all players connected and readied up in time.");
  }
  Csgop_MessageToAll("All players will be {LIGHT_RED}disconnected{NORMAL} in {GREEN}30{NORMAL} seconds.");
  SendRemoteEvent("match_start_failed", "");
  // Review round 2: the send-off is tied to this match. If the host ends it
  // and loads a new lobby in the next 30 seconds, the send-off does nothing.
  strcopy(s_SendOffMatch, sizeof(s_SendOffMatch), g_MatchID);
  DeleteTimerSafe(s_SendOffTimer);
  s_SendOffTimer = CreateTimer(30.0, Timer_FailedStartKick);
}

public Action Timer_FailedStartKick(Handle timer) {
  // Only kick if the match still has not started (a moderator may have used
  // csgop_forceready during the 30-second grace period). Telling the coordinator
  // is done HERE, not when the deadline first passed, so that a grace-period
  // force-ready keeps the match AND its lobby alive.
  s_SendOffTimer = null;
  if (!StartRule_SendOffStillMine(s_SendOffMatch, g_MatchID, IsReadyStage())) {
    if (s_SendOffMatch[0] != '\0' && !StrEqual(s_SendOffMatch, g_MatchID)) {
      LogMessage("[CS:GO Project] Send-off for match %s dropped: match %s is loaded now.", s_SendOffMatch, g_MatchID);
    }
    s_SendOffMatch[0] = '\0';
    return Plugin_Handled;
  }
  s_SendOffMatch[0] = '\0';
  if (IsReadyStage()) {
    // 22 Dec 2026: everyone came in during these 30 seconds - start after all.
    if (IsMatchmakingMatch() && StartRule_MayStart(s_StartFailing, AllExpectedPlayersConnected())) {
      StartWatch_StartNow("Everyone is here after all. Anyone not ready has been readied - starting.");
      return Plugin_Handled;
    }
    if (!IsMatchmakingMatch()) {
      NotifyCoordinatorMatchFailed("");
      KickAllPlayers("Match failed to start (players did not connect / ready up in time).");
      return Plugin_Handled;
    }
    // Why, in numbers, for the log and the host (startrule.sp).
    int here, loading, crashed, left, kicked, neverCame, seenEver;
    if (s_StartSeen != null) {
      StartWatch_Count(here, loading, crashed, left, kicked, neverCame, seenEver);
    } else {
      here = CountConnectedMatchPlayers();
    }
    char code[24];
    StartRule_ReasonCode(g_PlayersPerTeam * 2, here, loading, crashed, left, kicked, neverCame, seenEver,
                         code, sizeof(code));
    char params[192];
    Format(params, sizeof(params),
           "reason=%s&expected=%d&here=%d&loading=%d&crashed=%d&left=%d&kicked=%d&never=%d&waited=%d",
           code, g_PlayersPerTeam * 2, here, loading, crashed, left, kicked, neverCame, s_StartWaitsUsed);
    LogMessage("[CS:GO Project] Match %s could not start: %s", g_MatchID, params);
    s_StartFailing = true;
    // A failed start is over: a server restart must not load it again. Not
    // in a best of 3 that has played a map: the file holds its score.
    if (StartRule_MayForgetSeries(g_MapNumber, g_TeamSeriesScore[TEAM1], g_TeamSeriesScore[TEAM2])) {
      DeleteSeriesStateFile();
    }
    NotifyCoordinatorMatchFailed(params);
    if (StartRule_BackInQueue(g_MatchKind)) {
      KickAllPlayers("The match could not start because not everyone got into the game in time. You keep your place at the front of the queue.");
    } else {
      KickAllPlayers("The match could not start because not everyone got into the game in time. The organisers will sort out what happens next.");
    }
  }
  return Plugin_Handled;
}

/**
 * Prompt A: how many expected players have connected, plus the time left.
 */
void AnnounceConnectStatus() {
  int remaining = g_CountdownEndTime - GetTime();
  if (remaining < 0) {
    remaining = 0;
  }
  char timeStr[16];
  FormatTimeString(remaining, timeStr, sizeof(timeStr));
  int connected = CountConnectedMatchPlayers();
  int expected = g_PlayersPerTeam * 2;
  if (connected >= expected && IsMatchmakingMatch()) {
    Csgop_MessageToAll("All {GREEN}%d{NORMAL} players connected. Type {GREEN}!ready{NORMAL} - anyone not ready is readied automatically, so the match starts within {GREEN}%s{NORMAL} at most.",
                      expected, timeStr);
  } else if (connected >= expected) {
    Csgop_MessageToAll("All {GREEN}%d{NORMAL} players connected. Waiting for everyone to {GREEN}!ready{NORMAL} ({GREEN}%s{NORMAL} left).",
                      expected, timeStr);
  } else {
    Csgop_MessageToAll("Waiting for players to connect: {GREEN}%d{NORMAL}/%d connected ({GREEN}%s{NORMAL} left).",
                      connected, expected, timeStr);
  }
  PrintHintTextToAll("[CS:GO Project] %d/%d connected — %s left to start",
                     connected, expected, timeStr);
}

/**
 * Prompt B: how many connected players have readied up, and who has not.
 */
void AnnounceReadyStatus() {
  int ready = CountReadyPlayers();
  int connected = CountConnectedMatchPlayers();
  Csgop_MessageToAll("Ready check: {GREEN}%d{NORMAL}/%d connected players are ready. Type {GREEN}!ready{NORMAL}.",
                    ready, connected);
  char notReady[256];
  if (ListNotReadyNames(notReady, sizeof(notReady)) > 0) {
    Csgop_MessageToAll("Waiting on: {LIGHT_RED}%s{NORMAL}", notReady);
  }
}

/**
 * Builds a comma-separated list of connected team players who have NOT readied
 * up. Returns the number of such players.
 */
int ListNotReadyNames(char[] buffer, int maxlen) {
  buffer[0] = '\0';
  int n = 0;
  char name[MAX_NAME_LENGTH];
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsAuthedPlayer(i) || g_ClientReady[i]) {
      continue;
    }
    ContTeam team = GetClientMatchTeam(i);
    if (team != ContTeam_1 && team != ContTeam_2) {
      continue;  // Only actual team players ready up.
    }
    GetClientName(i, name, sizeof(name));
    if (n > 0) {
      StrCat(buffer, maxlen, ", ");
    }
    StrCat(buffer, maxlen, name);
    n++;
  }
  return n;
}

int CountConnectedMatchPlayers() {
  int count = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i)) {
      ContTeam team = GetClientMatchTeam(i);
      if (team == ContTeam_1 || team == ContTeam_2) {
        count++;
      }
    }
  }
  return count;
}

bool AllExpectedPlayersConnected() {
  return CountConnectedMatchPlayers() >= g_PlayersPerTeam * 2;
}

void CheckCountdownAllPlayersConnected() {
  if (AllExpectedPlayersConnected() && g_CountdownTimer != null) {
    Csgop_MessageToAll("All players connected. Type {GREEN}!ready{NORMAL} to begin.");
  }
}

// ---------------------------------------------------------------------------
// Ready commands
// ---------------------------------------------------------------------------
public Action Command_Ready(int client, int args) {
  if (!IsReadyStage() || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  ContTeam team = GetClientMatchTeam(client);
  if (team != ContTeam_1 && team != ContTeam_2) {
    Csgop_Message(client, "Spectators cannot ready up.");
    return Plugin_Handled;
  }
  if (g_ClientReady[client]) {
    return Plugin_Handled;
  }
  g_ClientReady[client] = true;
  Csgop_MessageToAll("{GREEN}%N{NORMAL} is ready. (%d/%d players ready)", client,
                    CountReadyPlayers(), CountConnectedMatchPlayers());
  CheckAllReady();
  return Plugin_Handled;
}

public Action Command_NotReady(int client, int args) {
  if (!IsReadyStage() || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  if (g_ClientReady[client]) {
    g_ClientReady[client] = false;
    Csgop_MessageToAll("{LIGHT_RED}%N{NORMAL} is no longer ready.", client);
  }
  return Plugin_Handled;
}

bool IsReadyStage() {
  return g_GameState == ContState_Warmup || g_GameState == ContState_PreVeto;
}

int CountReadyPlayers() {
  int count = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (IsAuthedPlayer(i) && g_ClientReady[i]) {
      count++;
    }
  }
  return count;
}

/**
 * The match may begin when every connected match player is ready AND either
 * all expected players are connected or the connect countdown has expired
 * (documented assumption: after the countdown, absent players don't block).
 */
void CheckAllReady() {
  if (!IsReadyStage()) {
    return;
  }
  // Review round 2: after a failed start the host has cancelled the lobby,
  // so the match never starts, even if everyone comes back.
  if (s_StartFailing) {
    return;
  }
  if (g_MinimumReadyTimeCvar.IntValue > 0 &&
      GetTime() - g_MatchLoadedTime < g_MinimumReadyTimeCvar.IntValue) {
    return;
  }

  int connected = CountConnectedMatchPlayers();
  if (connected == 0 || CountReadyPlayers() < connected) {
    return;
  }

  // Requirement: every expected player must be CONNECTED before the match can
  // start. Being ready is not enough while any seat is still empty. (Moderators
  // can still override with csgop_forceready, which calls OnAllPlayersReady directly.)
  if (!AllExpectedPlayersConnected()) {
    int expected = g_PlayersPerTeam * 2;
    Csgop_MessageToAll("Everyone here is ready, but all {GREEN}%d{NORMAL} players must be connected before the match can start ({GREEN}%d{NORMAL}/%d connected).",
                      expected, connected, expected);
    return;
  }

  OnAllPlayersReady();
}

// Everybody is ready: knife round, or a coin flip in Wingman.
void OnAllPlayersReady() {
  DeleteTimerSafe(g_CountdownTimer);
  DeleteTimerSafe(g_AutoReadyTimer);

  if (g_GameState == ContState_PreVeto) {
    StartVeto();
    return;
  }

  // Warmup complete. Wingman decides sides with a coin flip here; competitive
  // plays a knife round unless the match config turned it off.
  if (!ModeUsesKnifeRound()) {
    StartCoinFlip();
    return;
  }
  if (g_SkipKnife) {
    Csgop_MessageToAll("Knife round is disabled; going live.");
    StartGoingLive();
  } else {
    StartKnifeRound();
  }
}

public Action Command_ForceReady(int client, int args) {
  if (!IsReadyStage()) {
    ReplyToCommand(client, "[CS:GO Project] Ready-up is not in progress.");
    return Plugin_Handled;
  }
  Csgop_MessageToAll("An admin has {GREEN}force-readied{NORMAL} the match.");
  DeleteTimerSafe(g_CountdownTimer);
  g_CountdownEndTime = 0;  // Treat the countdown as expired.
  OnAllPlayersReady();
  return Plugin_Handled;
}
