/**
 * =============================================================================
 * CS:GO Project — recordingnames.sp
 *
 * Every player's own match recording gets the full player list
 * (added 26 October 2026, plugin 2.29).
 *
 * WHY. The launcher records each match on the player's own PC for clips. The
 * game sometimes saves the start of that recording with its table list blank
 * (an engine fault; the reason is not known). Anything the player's game was
 * sent between connecting and the recording starting is then lost. That
 * includes the player list entry ("userinfo") of every player who joined
 * while this player was still connecting, and in matchmaking all ten connect
 * together, so that is nearly everybody. Those players have no name or Steam
 * id anywhere in the recording, so the clip reader could not tell who they
 * killed: a player's headshot-only Deagle ace on Cache (26 Oct 2026) read as
 * a 2k and no clip could be made.
 *
 * WHAT THIS DOES. A couple of seconds after each player finishes joining (by
 * which time their recording has started), the server is made to send every
 * player list entry again. Each entry is changed by one byte and put straight
 * back, in the same server frame, so its contents never change, but the game
 * counts it as changed and sends it to every client. Each player's recording
 * then has the whole list a moment after it starts. It is sent twice (2 and
 * 8 seconds after the join) in case a recording starts late.
 *
 * Nothing is changed for anybody: no name change, no chat line, no scoreboard
 * change. Bots are skipped as the trigger (their own entries are still sent).
 * About 4 KB goes to each player each time.
 *
 * Safety: the entry is only touched when SourceMod reads it back whole (the
 * byte count must match the entry's length), and it is checked against what
 * was read after it is put back. Anything else is skipped and logged once.
 *
 * csgop_recording_names 1 (default) turns it on, 0 off.
 * =============================================================================
 */

ConVar g_RecordingNamesCvar;
static float g_RecordingNamesLastSend = -100.0;
static bool g_RecordingNamesWarned = false;

void RecordingNames_OnPluginStart() {
  g_RecordingNamesCvar = CreateConVar("csgop_recording_names", "1",
      "Send every player list entry again shortly after each player joins, so recordings saved with a blank "
      ... "table list still name every player (1 = on).", _, true, 0.0, true, 1.0);
  HookEvent("player_connect_full", RecordingNames_Event_ConnectFull, EventHookMode_Post);
}

public void RecordingNames_Event_ConnectFull(Event event, const char[] name, bool dontBroadcast) {
  if (!g_RecordingNamesCvar.BoolValue) {
    return;
  }
  int client = GetClientOfUserId(event.GetInt("userid"));
  if (client <= 0 || client > MaxClients || !IsClientConnected(client) || IsFakeClient(client)) {
    return;
  }
  CreateTimer(2.0, RecordingNames_Timer_Send, _, TIMER_FLAG_NO_MAPCHANGE);
  CreateTimer(8.0, RecordingNames_Timer_Send, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action RecordingNames_Timer_Send(Handle timer) {
  // Ten players joining together would ask for twenty sends; one a second is plenty.
  float now = GetEngineTime();
  if (now - g_RecordingNamesLastSend < 1.0) {
    return Plugin_Stop;
  }
  g_RecordingNamesLastSend = now;
  RecordingNames_SendAll();
  return Plugin_Stop;
}

// Writes every player's name into the recording, so it can be read back later.
void RecordingNames_SendAll() {
  int table = FindStringTable("userinfo");
  if (table == INVALID_STRING_TABLE) {
    return;
  }
  // The entries are numbered by player slot.
  int count = GetStringTableNumStrings(table);
  if (count > MaxClients + 1) {
    count = MaxClients + 1;
  }
  char data[1024];
  char check[1024];
  bool wasLocked = LockStringTables(false);
  for (int i = 0; i < count; i++) {
    int length = GetStringTableDataLength(table, i);
    if (length <= 0 || length >= sizeof(data)) {
      continue;  // an empty slot
    }
    int got = GetStringTableData(table, i, data, sizeof(data));
    if (got < length) {
      RecordingNames_WarnOnce("SourceMod did not read a player list entry whole; nothing was changed");
      break;
    }
    int last = length - 1;
    int original = data[last];
    data[last] = (original == 0) ? 1 : 0;
    SetStringTableData(table, i, data, length);
    data[last] = original;
    SetStringTableData(table, i, data, length);
    // It must read back exactly as it was.
    if (GetStringTableData(table, i, check, sizeof(check)) < length) {
      RecordingNames_WarnOnce("a player list entry did not read back whole after it was sent again");
      continue;
    }
    for (int b = 0; b < length; b++) {
      if (check[b] != data[b]) {
        RecordingNames_WarnOnce("a player list entry read back different after it was sent again");
        break;
      }
    }
  }
  LockStringTables(wasLocked);
}

static void RecordingNames_WarnOnce(const char[] what) {
  if (g_RecordingNamesWarned) {
    return;
  }
  g_RecordingNamesWarned = true;
  LogError("[recordingnames] %s (csgop_recording_names)", what);
}
