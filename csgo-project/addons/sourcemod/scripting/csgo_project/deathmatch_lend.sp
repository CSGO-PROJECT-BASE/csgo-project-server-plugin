/**
 * =============================================================================
 * CS:GO Project — deathmatch_lend.sp
 *
 * Lending the deathmatch server out for one match when every match server is full
 * (csgop_dm_lend and csgop_dm_return). How it works is explained at the top of
 * deathmatch.sp.
 * =============================================================================
 */

// ---------------------------------------------------------------------------
// Lent out for a match (9 Dec 2026), see the top of deathmatch.sp
// ---------------------------------------------------------------------------

static void DM_RestoreDefault(const char[] name) {
  ConVar cv = FindConVar(name);
  if (cv != null) {
    cv.RestoreDefault();
  }
}

/**
 * Puts back what the deathmatch rules set and the competitive server cfg does
 * not set itself, so a match on the lent server plays like on any other.
 */
void DM_UndoRules() {
  g_DMWasOn = false;
  DM_SetInt("mp_teammates_are_enemies", 0);
  DM_SetInt("mp_randomspawn", 0);
  DM_SetInt("mp_respawn_on_death_ct", 0);
  DM_SetInt("mp_respawn_on_death_t", 0);
  DM_SetInt("mp_force_assign_teams", 0);
  DM_SetInt("mp_do_warmup_period", 1);
  DM_SetInt("sv_visiblemaxplayers", -1);
  DM_RestoreDefault("mp_roundtime_hostage");
  DM_RestoreDefault("bot_join_after_player");
  DM_RestoreDefault("mp_match_end_restart");
  LogMessage("[CS:GO Project] Deathmatch server lent for a match: deathmatch rules put back to normal.");
}

// Command from the host: this server is needed for a match.
public Action DM_Command_Lend(int args) {
  if (args < 1) {
    ReplyToCommand(0, "csgop_dm_lend: ready (this server is %s).",
                   DM_ModeIsDeathmatch() ? "running deathmatch" : "not running deathmatch");
    return Plugin_Handled;
  }
  char value[8];
  GetCmdArg(1, value, sizeof(value));
  if (StringToInt(value) != 1) {
    ReplyToCommand(0, "csgop_dm_lend: nothing to do (use 1).");
    return Plugin_Handled;
  }
  if (!DM_ModeIsDeathmatch()) {
    ReplyToCommand(0, "csgop_dm_lend: this server is not running deathmatch; nothing to do.");
    return Plugin_Handled;
  }
  g_DMLent = true;
  LogMessage("[CS:GO Project] Deathmatch server lent out for a match (every match server is full).");
  Csgop_MessageToAll("{GREEN}Every match server is full{NORMAL}, so a match is starting on this server.");
  Csgop_MessageToAll("Players in that match stay here. Deathmatch comes back when the match is over.");
  // No match after all (the config never arrived): deathmatch carries on.
  CreateTimer(90.0, DM_Timer_LendCheck, _, TIMER_FLAG_NO_MAPCHANGE);
  ReplyToCommand(0, "csgop_dm_lend: lent");
  return Plugin_Handled;
}

public Action DM_Timer_LendCheck(Handle timer) {
  if (g_DMLent && DM_ModeIsDeathmatch() && g_GameState == ContState_None) {
    g_DMLent = false;
    LogMessage("[CS:GO Project] Deathmatch server was lent out but no match arrived; deathmatch carries on.");
    Csgop_MessageToAll("The match went to another server. Deathmatch carries on here.");
    ServerName_Apply();
  }
  return Plugin_Stop;
}

// Command from the host: the match is over, back to deathmatch.
public Action DM_Command_Return(int args) {
  if (g_DMAutoCvar == null || !g_DMAutoCvar.BoolValue) {
    ReplyToCommand(0, "csgop_dm_return: csgop_dm_auto is 0 on this server; nothing done.");
    return Plugin_Handled;
  }
  if (g_GameState != ContState_None) {
    ReplyToCommand(0, "csgop_dm_return: busy - a match is still loaded (%s).",
                   g_StateNames[view_as<int>(g_GameState)]);
    return Plugin_Handled;
  }
  char map[PLATFORM_MAX_PATH];
  GetCmdArg(1, map, sizeof(map));
  TrimString(map);
  if (map[0] == '\0' || !IsMapValid(map)) {
    ArrayList pool = DM_MapPool();
    if (pool.Length > 0) {
      pool.GetString(0, map, sizeof(map));
    } else {
      GetCurrentMap(map, sizeof(map));
    }
    delete pool;
  }
  ConVar gameType = FindConVar("game_type");
  ConVar gameMode = FindConVar("game_mode");
  if (gameType != null) {
    gameType.SetInt(1);
  }
  if (gameMode != null) {
    gameMode.SetInt(2);
  }
  g_DMLent = false;
  strcopy(g_DMReturnMap, sizeof(g_DMReturnMap), map);
  ReplyToCommand(0, "csgop_dm_return: loading %s in deathmatch.", map);
  LogMessage("[CS:GO Project] Lent match over: back to deathmatch on %s.", map);
  // A moment later, so this answer reaches the host before the map change.
  CreateTimer(0.5, DM_Timer_Return, _, TIMER_FLAG_NO_MAPCHANGE);
  return Plugin_Handled;
}

public Action DM_Timer_Return(Handle timer) {
  if (g_DMReturnMap[0] != '\0' && g_GameState == ContState_None) {
    ForceChangeLevel(g_DMReturnMap, "CS:GO Project: back to deathmatch after a lent match");
  }
  return Plugin_Stop;
}
