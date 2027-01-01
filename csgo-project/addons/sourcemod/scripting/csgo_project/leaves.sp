/**
 * =============================================================================
 * CS:GO Project — leaves.sp
 *
 * Players leaving a live match (added 27 September 2026, plugin 2.11).
 *
 * Sends the event "player_left" with:
 *   steamid64, team ("team1" or "team2"),
 *   kind: vote_kicked, kicked, banned, timed_out, left or other,
 *   reason: the game's own disconnect text,
 *   map_number and round.
 * =============================================================================
 */

void Leaves_OnPluginStart() {
  HookEvent("player_disconnect", Leaves_Event_PlayerDisconnect, EventHookMode_Pre);
}

// A player left: starts the clock for coming back.
public Action Leaves_Event_PlayerDisconnect(Event event, const char[] name, bool dontBroadcast) {
  if (!IsMatchLive()) {
    return Plugin_Continue;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client)) {
    return Plugin_Continue;
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return Plugin_Continue;
  }
  ContTeam team = GetAuthMatchTeam(auth);
  if (team != ContTeam_1 && team != ContTeam_2) {
    return Plugin_Continue;
  }

  char reason[128];
  event.GetString("reason", reason, sizeof(reason));
  char kind[16];
  Leaves_Kind(reason, kind, sizeof(kind));
  char escReason[256];
  JsonEscape(reason, escReason, sizeof(escReason));
  int round = GameRules_GetProp("m_totalRoundsPlayed") + 1;

  char details[512];
  Format(details, sizeof(details),
         "\"steamid64\": \"%s\", \"team\": \"team%d\", \"kind\": \"%s\", \"reason\": \"%s\", "
         ... "\"map_number\": %d, \"round\": %d",
         auth, view_as<int>(team) + 1, kind, escReason, g_MapNumber, round);
  SendRemoteEvent("player_left", details);
  return Plugin_Continue;
}

// Sorts the game's disconnect text into one of a few kinds.
static void Leaves_Kind(const char[] reason, char[] kind, int maxlen) {
  if (StrContains(reason, "voted off", false) != -1 ||
      (StrContains(reason, "vote", false) != -1 && StrContains(reason, "kick", false) != -1)) {
    strcopy(kind, maxlen, "vote_kicked");
  } else if (StrContains(reason, "banned", false) != -1) {
    strcopy(kind, maxlen, "banned");
  } else if (StrContains(reason, "kick", false) != -1) {
    strcopy(kind, maxlen, "kicked");
  } else if (StrContains(reason, "timed out", false) != -1 || StrContains(reason, "timeout", false) != -1) {
    strcopy(kind, maxlen, "timed_out");
  } else if (StrContains(reason, "disconnect", false) != -1) {
    strcopy(kind, maxlen, "left");
  } else {
    strcopy(kind, maxlen, "other");
  }
}
