/**
 * =============================================================================
 * CS:GO Project — veto.sp
 *
 * Captain-driven map veto (simplified from get5: alternating bans until the
 * number of remaining maps equals the series length; remaining maps are
 * played in list order). Map selection is normally handled by the external
 * matchmaking app (skip_veto 1), so this exists for manual/admin-run matches.
 * =============================================================================
 */

void StartVeto() {
  if (g_MapPoolList.Length <= g_NumberOfMapsInSeries) {
    // Nothing to ban; play the pool in order.
    FinishVeto();
    return;
  }
  ChangeState(ContState_Veto);
  g_VetoTurn = ContTeam_1;
  Csgop_MessageToAll("Map veto has begun! Captains alternate bans with {GREEN}!ban <mapname>{NORMAL}.");
  AnnounceVetoTurn();
}

void AnnounceVetoTurn() {
  int t = view_as<int>(g_VetoTurn);
  Csgop_MessageToAll("It is {GREEN}%s{NORMAL}'s turn to ban. Remaining maps:", g_TeamNames[t]);
  char mapName[PLATFORM_MAX_PATH];
  for (int i = 0; i < g_MapPoolList.Length; i++) {
    g_MapPoolList.GetString(i, mapName, sizeof(mapName));
    Csgop_MessageToAll("  {GREEN}%s{NORMAL}", mapName);
  }
}

// Command !ban: a captain bans a map.
public Action Command_VetoBan(int client, int args) {
  if (g_GameState != ContState_Veto || !IsValidClient(client)) {
    return Plugin_Handled;
  }
  if (!IsClientCaptainOfTeam(client, g_VetoTurn)) {
    Csgop_Message(client, "Only the {GREEN}%s{NORMAL} captain may ban right now.",
                 g_TeamNames[view_as<int>(g_VetoTurn)]);
    return Plugin_Handled;
  }

  char mapName[PLATFORM_MAX_PATH];
  GetCmdArgString(mapName, sizeof(mapName));
  TrimString(mapName);
  ReplaceString(mapName, sizeof(mapName), "\"", "");

  int index = FindMapInPool(mapName);
  if (index == -1) {
    Csgop_Message(client, "Map {LIGHT_RED}%s{NORMAL} is not in the remaining pool.", mapName);
    return Plugin_Handled;
  }

  g_MapPoolList.GetString(index, mapName, sizeof(mapName));
  g_MapPoolList.Erase(index);
  g_MapBans.PushString(mapName);
  Csgop_MessageToAll("{GREEN}%s{NORMAL} banned {LIGHT_RED}%s{NORMAL}.",
                    g_TeamNames[view_as<int>(g_VetoTurn)], mapName);

  char details[256], escaped[128];
  JsonEscape(mapName, escaped, sizeof(escaped));
  Format(details, sizeof(details), "\"team\": \"team%d\", \"map\": \"%s\"",
         view_as<int>(g_VetoTurn) + 1, escaped);
  SendRemoteEvent("map_vetoed", details);

  if (g_MapPoolList.Length <= g_NumberOfMapsInSeries) {
    FinishVeto();
  } else {
    g_VetoTurn = (g_VetoTurn == ContTeam_1) ? ContTeam_2 : ContTeam_1;
    AnnounceVetoTurn();
  }
  return Plugin_Handled;
}

/**
 * Supports partial matching ("mirage" -> "de_mirage"), mirroring get5's
 * lenient veto input handling.
 */
int FindMapInPool(const char[] input) {
  char mapName[PLATFORM_MAX_PATH];
  for (int i = 0; i < g_MapPoolList.Length; i++) {
    g_MapPoolList.GetString(i, mapName, sizeof(mapName));
    if (StrEqual(mapName, input, false)) {
      return i;
    }
  }
  for (int i = 0; i < g_MapPoolList.Length; i++) {
    g_MapPoolList.GetString(i, mapName, sizeof(mapName));
    if (StrContains(mapName, input, false) != -1) {
      return i;
    }
  }
  return -1;
}

void FinishVeto() {
  g_MapsToPlay.Clear();
  char mapName[PLATFORM_MAX_PATH];
  int count = g_NumberOfMapsInSeries;
  if (count > g_MapPoolList.Length) {
    count = g_MapPoolList.Length;
  }
  for (int i = 0; i < count; i++) {
    g_MapPoolList.GetString(i, mapName, sizeof(mapName));
    g_MapsToPlay.PushString(mapName);
    Csgop_MessageToAll("Map {GREEN}%d{NORMAL} of the series: {GREEN}%s{NORMAL}", i + 1, mapName);
  }
  ChangeState(ContState_Warmup);
  WriteSeriesStateFile();
  GoToMapOrSetupWarmup();
}
