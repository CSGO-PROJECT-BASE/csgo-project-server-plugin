/**
 * =============================================================================
 * CS:GO Project — mapchange.sp
 *
 * Moving the server to the match map: the map change itself, and the guard that
 * refuses any map change the plugin did not ask for while a match is loaded.
 * =============================================================================
 */

/**
 * Moves the server to the current series map, or sets up warmup if we are
 * already on it.
 */
void GoToMapOrSetupWarmup() {
  char mapName[PLATFORM_MAX_PATH];
  char currentMap[PLATFORM_MAX_PATH];
  GetCurrentMap(currentMap, sizeof(currentMap));
  // A series whose map list is shorter than num_maps (or a restored series
  // state pointing past the end of it) used to read past the end of the list
  // here: a native error that left the server in warmup with no countdown
  // and the whitelist still up. Play the map on the current map instead.
  if (g_MapNumber < 0 || g_MapNumber >= g_MapsToPlay.Length) {
    LogError("[CS:GO Project] Map %d of the series is missing from the map list (%d map(s) listed); "
             ... "playing it on %s.", g_MapNumber + 1, g_MapsToPlay.Length, currentMap);
    strcopy(mapName, sizeof(mapName), currentMap);
  } else {
    g_MapsToPlay.GetString(g_MapNumber, mapName, sizeof(mapName));
  }

  if (!StrEqual(mapName, currentMap)) {
    Csgop_MessageToAll("Changing map to {GREEN}%s{NORMAL}...", mapName);
    DataPack pack;
    CreateDataTimer(MapChangeDelay(), Timer_ChangeMap, pack);
    pack.WriteString(mapName);
  } else if (g_SeriesMapNeedsReload) {
    // 24 Nov 2026: the next map of a series is the one already loaded (the
    // Weekly Cup final is the night's map three times). The last map ended in
    // the game's "match over" state, which warmup alone does not undo: players
    // who stayed sat on the end screen and anyone who reconnected was frozen.
    // A fresh load of the same map starts it clean.
    Csgop_MessageToAll("Loading {GREEN}%s{NORMAL} for map %d of the series...", mapName, g_MapNumber + 1);
    DataPack pack;
    CreateDataTimer(MapChangeDelay(), Timer_ChangeMap, pack);
    pack.WriteString(mapName);
  } else if (g_EngineModeNeedsMapReload) {
    // Already on the match map, but the server has just been switched between
    // competitive and Wingman. The engine only picks that up on a map load,
    // so reload the same map rather than running the match with the previous
    // mode's spawn points, buy menu and scoreboard.
    Csgop_MessageToAll("Reloading {GREEN}%s{NORMAL} to apply the match's game mode...", mapName);
    DataPack pack;
    CreateDataTimer(MapChangeDelay(), Timer_ChangeMap, pack);
    pack.WriteString(mapName);
  } else {
    SetupWarmupStage();
  }
}

/**
 * How long to wait before the map change (8 Nov 2026).
 *
 * The 3 seconds are there so the people on the server can read "Changing map
 * to...". A matchmaking server is picked because nobody is on it, so then
 * nobody is there to read it and the wait only holds up the players waiting
 * for CONNECT. Half a second still lets this frame's commands finish first.
 */
float MapChangeDelay() {
  for (int i = 1; i <= MaxClients; i++) {
    if (IsClientConnected(i) && !IsFakeClient(i)) {
      return 3.0;
    }
  }
  return 0.5;
}

public Action Timer_ChangeMap(Handle timer, DataPack pack) {
  char mapName[PLATFORM_MAX_PATH];
  pack.Reset();
  pack.ReadString(mapName, sizeof(mapName));
  // The map load is what applies a game mode change, so the flag is spent here.
  g_EngineModeNeedsMapReload = false;
  g_SeriesMapNeedsReload = false;
  // Tell the guard below that this one is ours.
  strcopy(g_ExpectedMapChange, sizeof(g_ExpectedMapChange), mapName);
  g_ExpectedMapChangeAt = GetEngineTime();
  // A finished map's recording is closed first, so the moment it takes is
  // part of the map load (demos.sp). Commands run in order.
  FinishPendingDemoStop();
  ServerCommand("changelevel %s", mapName);
  return Plugin_Handled;
}

/**
 * Refuses a map change nobody asked for while a match is loaded.
 *
 * What it is for: the server logs of 6 Oct 2026 show every match map being
 * loaded twice. The plugin loads it, tells the host the server is ready, the
 * host unlocks CONNECT - and about 25 seconds later, as the first player
 * arrives, the map is loaded again (once it was a different map, de_dust2).
 * The server answers nobody for the 20 to 35 seconds a load takes, so the
 * players who pressed CONNECT in that time get "failed after 30 retries".
 * Nothing in the plugin or the host asks for that second load. It is the
 * engine: the first player to reach an empty server hands over their own
 * game's settings and the engine runs "map <name> reserved" to apply them.
 *
 * The plugin's own change (Timer_ChangeMap) is let through by name. Admin
 * map changes through SourceMod (sm_map) do not come through here at all.
 * Every refusal is logged with the full command, so the log shows who asked.
 */
public Action Command_MapChangeGuard(int client, const char[] command, int argc) {
  // Only the server console and the engine itself; players cannot run these.
  if (client != 0) {
    return Plugin_Continue;
  }
  char target[PLATFORM_MAX_PATH];
  GetCmdArg(1, target, sizeof(target));
  if (g_ExpectedMapChange[0] != '\0' && StrEqual(target, g_ExpectedMapChange, false)) {
    bool fresh = GetEngineTime() - g_ExpectedMapChangeAt < 15.0;
    g_ExpectedMapChange[0] = '\0';
    if (fresh) {
      return Plugin_Continue;
    }
  }
  if (g_GameState == ContState_None || g_GameState == ContState_PostGame) {
    return Plugin_Continue;
  }
  if (g_BlockMapChangeInMatchCvar == null || !g_BlockMapChangeInMatchCvar.BoolValue) {
    return Plugin_Continue;
  }
  char args[256];
  GetCmdArgString(args, sizeof(args));
  char currentMap[PLATFORM_MAX_PATH];
  GetCurrentMap(currentMap, sizeof(currentMap));
  LogMessage("[CS:GO Project] Refused \"%s %s\" while match %s is loaded on %s: the plugin did not "
             ... "ask for this map change. (csgop_block_map_change_in_match 0 turns this off.)",
             command, args, g_MatchID, currentMap);
  // Whatever asked for the map may have changed the game mode with it.
  RequestFrame(Frame_KeepEngineGameMode);
  return Plugin_Stop;
}

public void Frame_KeepEngineGameMode(any data) {
  if (g_GameState == ContState_None || g_GameState == ContState_PostGame) {
    return;
  }
  int wantedMode = IsWingman() ? 2 : 1;
  ConVar gameType = FindConVar("game_type");
  ConVar gameMode = FindConVar("game_mode");
  if (gameType != null && gameType.IntValue != 0) {
    LogMessage("[CS:GO Project] game_type had been changed to %d; put back to 0.", gameType.IntValue);
    gameType.SetInt(0);
  }
  if (gameMode != null && gameMode.IntValue != wantedMode) {
    LogMessage("[CS:GO Project] game_mode had been changed to %d; put back to %d.",
               gameMode.IntValue, wantedMode);
    gameMode.SetInt(wantedMode);
  }
}
