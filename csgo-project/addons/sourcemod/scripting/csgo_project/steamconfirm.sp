/**
 * =============================================================================
 * CS:GO Project — steamconfirm.sp
 *
 * Players Steam has not confirmed (added 7 October 2026, plugin 2.21).
 *
 * When a player joins, the server asks Steam whether their pass is good.
 * Until Steam says yes the player is not "authorized": OnClientPostAdminCheck
 * never runs for them, so they are never put on their team. They sit in
 * spectator, cannot ready up, and in the end are kicked with "No Steam
 * logon".
 *
 * A player who is in the game but still not confirmed after
 * csgop_steam_retry_seconds (30) is told to rejoin by the server, with the
 * game's own "retry" command. Rejoining hands the server a fresh pass from
 * Steam, and the game does not have to be closed. Done at most
 * csgop_steam_retry_max (2) times for one player on one map; after that they
 * are told, once, to fully close the game, fully exit Steam, open Steam
 * again and press Connect once it is online.
 *
 * Every time it happens a line goes in the server log, starting
 * "Steam had not confirmed", so it can be counted.
 * =============================================================================
 */

ConVar g_SteamRetrySecondsCvar;
ConVar g_SteamRetryMaxCvar;
// How many times each player (by the Steam id the game gives before Steam
// has confirmed it) has been told to rejoin on this map.
StringMap g_SteamRetryCounts;

void SteamConfirm_OnPluginStart() {
  g_SteamRetrySecondsCvar = CreateConVar("csgop_steam_retry_seconds", "30",
      "Seconds a player may be in the game without Steam confirming them before the server tells their game to rejoin. 0 turns this off.",
      _, true, 0.0, true, 300.0);
  g_SteamRetryMaxCvar = CreateConVar("csgop_steam_retry_max", "2",
      "How many times one player is told to rejoin on one map when Steam has not confirmed them.",
      _, true, 0.0, true, 10.0);
  g_SteamRetryCounts = new StringMap();
}

void SteamConfirm_OnMapStart() {
  if (g_SteamRetryCounts != null) {
    g_SteamRetryCounts.Clear();
  }
}

void SteamConfirm_OnClientPutInServer(int client) {
  if (IsFakeClient(client) || g_SteamRetrySecondsCvar == null) {
    return;
  }
  float seconds = g_SteamRetrySecondsCvar.FloatValue;
  if (seconds <= 0.0) {
    return;
  }
  CreateTimer(seconds, Timer_SteamConfirmCheck, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

// Waits for Steam to say who a player is, and helps them when that does not
// come.
public Action Timer_SteamConfirmCheck(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client)) {
    return Plugin_Stop;
  }
  if (IsClientAuthorized(client)) {
    return Plugin_Stop;  // Steam confirmed them in time: nothing to do.
  }

  // The id the game has for them before Steam has confirmed it. Only used
  // to count; never trusted for anything else.
  char key[AUTH_LENGTH];
  if (!GetClientAuthId(client, AuthId_SteamID64, key, sizeof(key), false)) {
    Format(key, sizeof(key), "userid%d", userid);
  }
  int done = 0;
  g_SteamRetryCounts.GetValue(key, done);

  if (done >= g_SteamRetryMaxCvar.IntValue) {
    if (done == g_SteamRetryMaxCvar.IntValue) {
      g_SteamRetryCounts.SetValue(key, done + 1);
      LogMessage("Steam had not confirmed %L after %d rejoin(s); left as they are", client, done);
      // The fix that works, in the order it has to be done (owner, 7 Oct
      // 2026). Two lines so the game's chat does not cut it short.
      Csgop_Message(client,
          "Steam still has not confirmed you, so you cannot be put on your team.");
      Csgop_Message(client,
          "To fix it: fully close the game, fully exit Steam, open Steam again, and once it shows you as online press Connect in the launcher.");
    }
    return Plugin_Stop;
  }

  g_SteamRetryCounts.SetValue(key, done + 1);
  LogMessage("Steam had not confirmed %L after %d seconds; told their game to rejoin (time %d of %d)",
             client, g_SteamRetrySecondsCvar.IntValue, done + 1, g_SteamRetryMaxCvar.IntValue);
  Csgop_Message(client, "Steam has not confirmed you yet. Rejoining for you to get a fresh pass...");
  // A moment for the line above to be seen, then the rejoin.
  CreateTimer(2.0, Timer_SteamConfirmRetry, userid, TIMER_FLAG_NO_MAPCHANGE);
  return Plugin_Stop;
}

public Action Timer_SteamConfirmRetry(Handle timer, int userid) {
  int client = GetClientOfUserId(userid);
  if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client)) {
    return Plugin_Stop;
  }
  if (IsClientAuthorized(client)) {
    return Plugin_Stop;  // Confirmed in those two seconds.
  }
  ClientCommand(client, "retry");
  return Plugin_Stop;
}
