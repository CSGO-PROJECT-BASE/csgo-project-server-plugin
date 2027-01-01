/**
 * =============================================================================
 * CS:GO Project — demos.sp
 *
 * Section 9: server-side GOTV demo recording.
 *
 * Every match is recorded. Recording starts the moment the match goes live
 * (never during warmup) and stops when the map is over, the series ends, the
 * match is force-ended or every player abandons it. If GOTV is not ready at
 * the instant the match goes live, the plugin keeps trying every few seconds
 * rather than giving up, so a demo is only ever missing if GOTV is disabled
 * on the server for the whole match — and that is logged loudly.
 *
 * Demo files are named
 *
 *     <map>_<date>_<time>.dem                       e.g. de_mirage_2026-09-20_21-05-13.dem
 *
 * The pattern is configurable through csgop_demo_name_format ({MAPNAME},
 * {DATE}, {TIME}, {MATCHID}, {MAPNUMBER}); Demos are written to the
 * folder named by csgop_demo_folder (default "demos", under the csgo
 * directory), which is created if it does not exist. The final path is logged
 * to console and pushed to the remote event backend for later retrieval.
 *
 * =============================================================================
 */

// How often, and for how long, to retry starting the recording when GOTV is
// not ready at the moment the match goes live (5 s x 36 = 3 minutes).
#define CSGOP_DEMO_START_RETRY_SECONDS 5.0
#define CSGOP_DEMO_START_MAX_ATTEMPTS 36

// Seconds the recording keeps running after the match is over (4 Oct 2026).
// Stopping on the very tick the last round is won left that round's final
// kill and its "round over" message out of the file, so the match analysis
// could not count the deciding round.
#define CSGOP_DEMO_STOP_DELAY 5
// The longest a recording is kept running for the players to go, in seconds
// (19 Dec 2026). They are sent off 30 seconds after the match, or the next map
// of a series loads after 18, so this is only reached if neither happens.
#define CSGOP_DEMO_STOP_LONGEST 40

ConVar g_DemoFolderCvar;
// 19 Dec 2026: closing a recording stops the whole server for about a second,
// because GOTV runs 105 seconds behind and everything it is holding back is
// written to the file in one go. Five seconds after the match everybody felt it
// as a freeze. With this on, the file of a map played to its end is closed once
// the players have gone, or just before the next map of a series loads.
// UNFINISHED, so it is commented out and stays off. What is missing: the match
// analysis reader (the recording reader) has to leave out everything after the
// last round first, or shots fired after the match count in the players' stats.
// To finish it: fix the reader, take the comment marks off the setting in
// CreateDemoConVars and use it in StopDemoRecording instead of this word.
#define DEMO_WAIT_FOR_PLAYERS false
// ConVar g_DemoWaitForPlayersCvar;

int g_DemoStartTick = 0;
int g_DemoStartAttempts = 0;
Handle g_DemoStartTimer = null;
// Running while a finished match's recording is given its last few seconds.
Handle g_DemoStopTimer = null;
int g_DemoStopSeconds = 0;        // how long it has been running on
bool g_DemoStopWaits = false;     // wait for the players to go before closing it
// The closed file still to be renamed; the old name is empty when there is none.


// ---------------------------------------------------------------------------
// Setup / per-map reset (called from csgo_project.sp)
// ---------------------------------------------------------------------------
void CreateDemoConVars() {
  g_DemoNameFormatCvar = CreateConVar("csgop_demo_name_format", "{MAPNAME}_{DATE}_{TIME}",
      "GOTV demo filename pattern. Supports {MAPNAME}, {DATE} (YYYY-MM-DD), {TIME} (HH-MM-SS), {MATCHID}, {MAPNUMBER}.");
  g_DemoFolderCvar = CreateConVar("csgop_demo_folder", "demos",
      "Folder under the csgo directory that GOTV match demos are written to. Created if missing. Empty = the csgo directory itself.");
  // UNFINISHED (see DEMO_WAIT_FOR_PLAYERS above):
  // g_DemoWaitForPlayersCvar = CreateConVar("csgop_demo_wait_for_players", "0",
  //     "If 1, the recording of a map played to its end is closed once the players have gone (or just before the next map of a series), so nobody feels the freeze it causes. Needs the match analysis reader that leaves out what comes after the match. 0 = closed after 5 seconds.",
  //     _, true, 0.0, true, 1.0);
}

void Demos_OnPluginStart() {
  AddCommandListener(Command_CloseDemoBeforeMap, "sm_map");
  AddCommandListener(Command_CloseDemoBeforeMap, "map");
  AddCommandListener(Command_CloseDemoBeforeMap, "changelevel");
}

void ResetDemoStateForMap() {
  g_IsDemoRecording = false;
  g_DemoStartTick = 0;
  g_DemoStartAttempts = 0;
}

bool IsMatchDemoRecording() {
  return g_IsDemoRecording || g_DemoStopTimer != null;
}

void GetMatchDemoName(char[] buffer, int maxlen) {
  strcopy(buffer, maxlen, IsMatchDemoRecording() ? g_DemoFileName : "");
}

/**
 * Closes a finished match's recording that is still running on, right now.
 * Called before a new recording starts, just before the plugin changes the
 * map, and when the map ends. Does nothing when no recording is waiting.
 */
void FinishPendingDemoStop() {
  if (g_DemoStopTimer != null) {
    DeleteTimerSafe(g_DemoStopTimer);
    CloseDemoNow();
  }
}

/**
 * A map change asked for by hand (sm_map, or map / changelevel on the server
 * console) while a finished match's recording is still running on. The file is
 * closed here, before the change, rather than left for the game to deal with.
 * The change itself is not touched.
 */
public Action Command_CloseDemoBeforeMap(int client, const char[] command, int argc) {
  if (g_DemoStopTimer != null && (client == 0 || CheckCommandAccess(client, "sm_map", ADMFLAG_CHANGEMAP))) {
    FinishPendingDemoStop();
  }
  return Plugin_Continue;
}

/** Closes the file. */
static void CloseDemoNow() {
  ServerCommand("tv_stoprecord");
}

/** Runs once a second from the end of the match until the file is closed. */
public Action Timer_StopDemoRecording(Handle timer) {
  g_DemoStopSeconds++;
  if (g_DemoStopSeconds < CSGOP_DEMO_STOP_DELAY) {
    return Plugin_Continue;
  }
  if (g_DemoStopWaits && g_DemoStopSeconds < CSGOP_DEMO_STOP_LONGEST &&
      g_GameState != ContState_None && IsAnyPlayerConnected()) {
    return Plugin_Continue;
  }
  g_DemoStopTimer = null;
  CloseDemoNow();
  return Plugin_Stop;
}

static bool IsAnyPlayerConnected() {
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientConnected(i) && !IsFakeClient(i)) {
      return true;
    }
  }
  return false;
}

/**
 * The plugin is being unloaded, which ends its timers: whatever is still to be
 * done to a finished recording is done now. The servers run Linux, where a
 * file can be renamed while it is still open.
 */
void Demos_OnPluginEnd() {
  if (g_DemoStopTimer != null) {
    DeleteTimerSafe(g_DemoStopTimer);
    ServerCommand("tv_stoprecord");
  }
}

int GetMatchDemoStartTick() {
  return g_DemoStartTick;
}

// ---------------------------------------------------------------------------
// Starting
// ---------------------------------------------------------------------------
static bool IsSourceTVConnected() {
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientConnected(i) && IsClientSourceTV(i)) {
      return true;
    }
  }
  return false;
}

/**
 * Called when the match goes live. Starts the recording now if GOTV is ready,
 * otherwise keeps retrying in the background until it is (or the retry budget
 * runs out). Safe to call repeatedly; it does nothing once recording.
 */
void StartDemoRecording() {
  if (g_IsDemoRecording || g_DemoStartTimer != null) {
    return;
  }
  g_DemoStartAttempts = 0;
  if (TryStartDemoRecording()) {
    return;
  }
  // Deleted in OnMapEnd like the plugin's other repeating timers.
  g_DemoStartTimer = CreateTimer(CSGOP_DEMO_START_RETRY_SECONDS, Timer_RetryDemoStart, _, TIMER_REPEAT);
}

public Action Timer_RetryDemoStart(Handle timer) {
  if (g_IsDemoRecording || !IsMatchLive()) {
    // Either it started through another path or the match is over.
    g_DemoStartTimer = null;
    return Plugin_Stop;
  }
  if (TryStartDemoRecording()) {
    g_DemoStartTimer = null;
    return Plugin_Stop;
  }
  if (g_DemoStartAttempts >= CSGOP_DEMO_START_MAX_ATTEMPTS) {
    LogError("[CS:GO Project] Gave up starting the GOTV demo after %d attempts. THIS MATCH IS NOT BEING RECORDED. Start the server with +tv_enable 1.",
             g_DemoStartAttempts);
    // Moderators only (28 Sep 2026): the recording messages are for staff.
    Csgop_MessageToModerators("{LIGHT_RED}WARNING:{NORMAL} GOTV is not available, this match is NOT being recorded.");
    g_DemoStartTimer = null;
    return Plugin_Stop;
  }
  return Plugin_Continue;
}

static bool TryStartDemoRecording() {
  g_DemoStartAttempts++;

  // tv_enable 1 only takes effect at map load, so it belongs on the launch
  // line / in server.cfg (documented in the README).
  ConVar tvEnable = FindConVar("tv_enable");
  if (tvEnable == null || !tvEnable.BoolValue) {
    LogError("[CS:GO Project] Cannot record the match demo: tv_enable is 0 (attempt %d). Start the server with +tv_enable 1.",
             g_DemoStartAttempts);
    return false;
  }
  // tv_record does nothing unless the GOTV client is actually in the server.
  if (!IsSourceTVConnected()) {
    LogError("[CS:GO Project] Cannot record the match demo yet: the GOTV client is not connected (attempt %d). Retrying.",
             g_DemoStartAttempts);
    return false;
  }

  // A recording still getting its last few seconds is closed first.
  FinishPendingDemoStop();


  char folder[PLATFORM_MAX_PATH];
  g_DemoFolderCvar.GetString(folder, sizeof(folder));
  TrimString(folder);
  // Strip any trailing slash so the path joins cleanly.
  int folderLen = strlen(folder);
  while (folderLen > 0 && (folder[folderLen - 1] == '/' || folder[folderLen - 1] == '\\')) {
    folder[--folderLen] = '\0';
  }
  if (folderLen > 0 && !DirExists(folder)) {
    if (!CreateDirectory(folder, 511)) {
      LogError("[CS:GO Project] Could not create demo folder \"%s\"; recording into the csgo directory instead.", folder);
      folder[0] = '\0';
      folderLen = 0;
    }
  }

  char format[PLATFORM_MAX_PATH];
  g_DemoNameFormatCvar.GetString(format, sizeof(format));
  if (format[0] == '\0') {
    strcopy(format, sizeof(format), "{MAPNAME}_{DATE}_{TIME}");
  }

  char dateStamp[16], timeStamp[16], mapName[PLATFORM_MAX_PATH], mapNumber[8];
  FormatTime(dateStamp, sizeof(dateStamp), "%Y-%m-%d", GetTime());
  FormatTime(timeStamp, sizeof(timeStamp), "%H-%M-%S", GetTime());
  char rawMap[PLATFORM_MAX_PATH];
  GetCurrentMap(rawMap, sizeof(rawMap));
  // Workshop maps come through as "workshop/12345/de_map"; keep just the map.
  GetMapDisplayName(rawMap, mapName, sizeof(mapName));
  IntToString(g_MapNumber + 1, mapNumber, sizeof(mapNumber));

  char name[PLATFORM_MAX_PATH];
  strcopy(name, sizeof(name), format);
  ReplaceString(name, sizeof(name), "{MAPNAME}", mapName);
  ReplaceString(name, sizeof(name), "{DATE}", dateStamp);
  ReplaceString(name, sizeof(name), "{TIME}", timeStamp);
  ReplaceString(name, sizeof(name), "{MATCHID}", g_MatchID);
  ReplaceString(name, sizeof(name), "{MAPNUMBER}", mapNumber);
  SanitizeForFilename(name, sizeof(name), 0);
  if (name[0] == '\0') {
    FormatEx(name, sizeof(name), "%s_%s_%s", mapName, dateStamp, timeStamp);
  }

  if (folderLen > 0) {
    FormatEx(g_DemoFileName, sizeof(g_DemoFileName), "%s/%s.dem", folder, name);
  } else {
    FormatEx(g_DemoFileName, sizeof(g_DemoFileName), "%s.dem", name);
  }

  ServerCommand("tv_record \"%s\"", g_DemoFileName);
  g_IsDemoRecording = true;
  g_DemoStartTick = GetGameTickCount();

  LogMessage("[CS:GO Project] Recording GOTV demo to %s", g_DemoFileName);
  Csgop_MessageToModerators("GOTV is now recording: {GREEN}%s{NORMAL}", g_DemoFileName);
  return true;
}

/**
 * Reduces a string to characters that are safe in a filename on both Windows
 * and Linux: letters, digits, '-' and '_'. Everything else (spaces, colons,
 * punctuation, non-ASCII bytes) becomes '_', runs of '_' are collapsed and
 * leading/trailing '_' are dropped. maxChars > 0 also caps the length.
 */
static void SanitizeForFilename(char[] text, int maxlen, int maxChars) {
  int out = 0;
  bool lastWasUnderscore = true;  // drops leading underscores
  for (int i = 0; text[i] != '\0' && out < maxlen - 1; i++) {
    int c = text[i];
    bool keep = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                (c >= '0' && c <= '9') || c == '-';
    if (keep) {
      text[out++] = c;
      lastWasUnderscore = false;
    } else if (!lastWasUnderscore) {
      text[out++] = '_';
      lastWasUnderscore = true;
    }
    if (maxChars > 0 && out >= maxChars) {
      break;
    }
  }
  // Trailing underscore.
  while (out > 0 && text[out - 1] == '_') {
    out--;
  }
  text[out] = '\0';
}

// ---------------------------------------------------------------------------
// Stopping
// ---------------------------------------------------------------------------
/**
 * @param waitForPlayers  true for a map played to its end: the file is closed
 *                        once nobody is there to feel it. Everything else
 *                        closes after 5 seconds; after a forfeit the players
 *                        can still play on, and that must not be recorded.
 */
void StopDemoRecording(bool waitForPlayers = false) {
  // If we were still waiting for GOTV, stop waiting: the match is over.
  DeleteTimerSafe(g_DemoStartTimer);

  if (!g_IsDemoRecording) {
    return;
  }
  // The file is closed a few seconds from now, not on this tick, so the end
  // of the last round is in it (see CSGOP_DEMO_STOP_DELAY). Everything else
  // below - the final name, the message to the host - happens now, as before.
  DeleteTimerSafe(g_DemoStopTimer);
  g_DemoStopSeconds = 0;
  g_DemoStopWaits = waitForPlayers && DEMO_WAIT_FOR_PLAYERS;
  g_DemoStopTimer = CreateTimer(1.0, Timer_StopDemoRecording, _, TIMER_REPEAT);
  g_IsDemoRecording = false;

  LogMessage("[CS:GO Project] GOTV demo saved: %s", g_DemoFileName);
  Csgop_MessageToModerators("GOTV demo saved: {GREEN}%s{NORMAL}", g_DemoFileName);

  Call_StartForward(g_OnDemoFinished);
  Call_PushString(g_DemoFileName);
  Call_Finish();

  // Tell the backend the demo's name so it can fetch or archive the file later.
  char details[1024], escaped[512];
  JsonEscape(g_DemoFileName, escaped, sizeof(escaped));
  Format(details, sizeof(details), "\"filename\": \"%s\", \"map_number\": %d", escaped, g_MapNumber);
  SendRemoteEvent("demo_finished", details);

}
