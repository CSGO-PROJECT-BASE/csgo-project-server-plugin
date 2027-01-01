/**
 * =============================================================================
 * CS:GO Project — gamemode.sp
 *
 * The game mode a match is played under, and every rule that changes with it.
 *
 * The mode is chosen by the launcher/host, not by the server: it is a single
 * "mode" key in the match config that gets pushed with csgop_loadmatch or
 * csgop_loadmatch_url (see matchconfig.sp). Everything else in the plugin asks
 * the accessors below instead of hardcoding round counts, so adding another
 * mode later only means adding a row to this file.
 *
 * Competitive (the default, 5v5)
 *   First to 16 of 30 rounds, halves of 15, sides decided by a knife round.
 *   Overtime: repeating 6-round periods, win a period 4 rounds to 2 or better.
 *
 * Wingman (2v2)
 *   First to 9 of 16 rounds, halves of 8, sides decided by a coin flip once
 *   both teams have connected and readied up (see coinflip.sp).
 *   Overtime: repeating 4-round periods, win a period 3 rounds to 1 or better,
 *   a 2-2 period repeats. Both teams start each overtime half with $7,000
 *   (competitive uses $10,000 over its longer periods).
 * =============================================================================
 */

// Mode names as they appear in match configs, the status output and the
// event stream. Indexed by ContMode.
char g_ModeNames[][16] = {"competitive", "wingman"};

/**
 * Reads a mode name from a match config. Accepts the spellings a launcher is
 * likely to send. Returns false when the name is not recognised, leaving the
 * caller to report the error rather than silently playing the wrong rules.
 */
bool ParseGameMode(const char[] text, ContMode &mode) {
  if (StrEqual(text, "competitive", false) || StrEqual(text, "comp", false) ||
      StrEqual(text, "5v5", false) || StrEqual(text, "matchmaking", false)) {
    mode = ContMode_Competitive;
    return true;
  }
  if (StrEqual(text, "wingman", false) || StrEqual(text, "2v2", false) ||
      StrEqual(text, "competitive2v2", false)) {
    mode = ContMode_Wingman;
    return true;
  }
  return false;
}

void GetGameModeName(ContMode mode, char[] buffer, int maxlen) {
  strcopy(buffer, maxlen, g_ModeNames[view_as<int>(mode)]);
}

bool IsWingman() {
  return g_MatchMode == ContMode_Wingman;
}

// ---------------------------------------------------------------------------
// Per-mode rules
// ---------------------------------------------------------------------------

/**
 * Players on each side when the match config does not say.
 */
int GetModeDefaultPlayersPerTeam() {
  return IsWingman() ? 2 : 5;
}

/**
 * Rounds played in regulation if nobody clinches (both halves together).
 */
int GetRegulationMaxRounds() {
  return IsWingman() ? 16 : 30;
}

/**
 * Rounds needed to win the map in regulation.
 */
int GetRoundsToWinRegulation() {
  return GetRegulationMaxRounds() / 2 + 1;
}

/**
 * Rounds in one regulation half (sides swap here).
 */
int GetRegulationHalfLength() {
  return GetRegulationMaxRounds() / 2;
}

/**
 * Rounds in one overtime period (sides swap halfway through it).
 */
int GetOvertimeRoundsPerPeriod() {
  return IsWingman() ? 4 : 6;
}

/**
 * Rounds needed to win an overtime period and with it the map.
 */
int GetOvertimeRoundsToWinPeriod() {
  return GetOvertimeRoundsPerPeriod() / 2 + 1;
}

/**
 * The score both teams reach for a period to be tied and repeat.
 */
int GetOvertimeTiedPeriodScore() {
  return GetOvertimeRoundsPerPeriod() / 2;
}

/**
 * Money both teams start each overtime half with. Wingman's overtime periods
 * are shorter, so its start money is lower than competitive's.
 */
int GetOvertimeStartMoney() {
  return IsWingman() ? 7000 : 10000;
}

/** Rounds played on this map so far. */
int GetMapScoreSum() {
  return CS_GetTeamScore(CS_TEAM_T) + CS_GetTeamScore(CS_TEAM_CT);
}

/**
 * True when the round that is starting began with the engine setting every
 * player's money to the start money: match start (after mp_restartgame),
 * the second half, and the start of every overtime half
 * (cs_gamerules.cpp RestartRound -> AssignStartingMoneyToAllPlayers).
 */
bool IsFreshMoneyRound() {
  int played = GetMapScoreSum();
  if (played == 0) {
    return true;
  }
  int regulation = GetRegulationMaxRounds();
  if (played == GetRegulationHalfLength()) {
    return true;
  }
  int otHalf = GetOvertimeRoundsPerPeriod() / 2;
  return played >= regulation && otHalf > 0 && (played - regulation) % otHalf == 0;
}

/**
 * True when sides are decided by a knife round. When false they are decided
 * by the coin flip in coinflip.sp instead.
 */
bool ModeUsesKnifeRound() {
  return !IsWingman();
}

/**
 * The config executed for warmup under the current mode.
 */
void GetModeWarmupCfg(char[] buffer, int maxlen) {
  if (IsWingman()) {
    g_WingmanWarmupCfgCvar.GetString(buffer, maxlen);
  } else {
    g_WarmupCfgCvar.GetString(buffer, maxlen);
  }
}

/**
 * The config executed when the match goes live under the current mode.
 */
void GetModeLiveCfg(char[] buffer, int maxlen) {
  if (IsWingman()) {
    g_WingmanLiveCfgCvar.GetString(buffer, maxlen);
  } else {
    g_LiveCfgCvar.GetString(buffer, maxlen);
  }
}

/**
 * Puts the server into the engine game mode this match needs, so that the
 * right gamemode_*_server.cfg is executed on the next map load and the
 * scoreboard, buy menu, spawn points and map group behave as that mode.
 * Competitive is game_type 0 / game_mode 1, Wingman is game_type 0 /
 * game_mode 2.
 *
 * This does nothing at all when the server is already in the right mode,
 * which is the normal case for competitive. That matters: re-executing the
 * server defaults would undo anything an operator or the launcher had set
 * over RCON since the map loaded.
 *
 * When the mode does change, the engine only applies it properly on the next
 * map load, so g_EngineModeNeedsMapReload is raised for GoToMapOrSetupWarmup
 * to act on (a match that starts on the map it is already on would otherwise
 * never get one).
 */
void ApplyEngineGameMode() {
  int wantedMode = IsWingman() ? 2 : 1;
  ConVar gameType = FindConVar("game_type");
  ConVar gameMode = FindConVar("game_mode");
  int currentType = (gameType != null) ? gameType.IntValue : 0;
  int currentMode = (gameMode != null) ? gameMode.IntValue : wantedMode;

  if (currentType == 0 && currentMode == wantedMode) {
    // Already in this mode: leave the server exactly as it is.
    g_EngineModeNeedsMapReload = false;
    return;
  }

  if (gameType != null) {
    gameType.SetInt(0);
  }
  if (gameMode != null) {
    gameMode.SetInt(wantedMode);
  }
  // The server-side defaults for the mode. The match stage configs
  // (warmup/live) are executed on top of this later, and the match config's
  // own "cvars" block after that.
  ExecuteMatchConfigCfg(IsWingman() ? "gamemode_competitive2v2_server.cfg"
                                    : "gamemode_competitive_server.cfg");
  g_EngineModeNeedsMapReload = true;
  LogMessage("[CS:GO Project] Server switched to game_type 0 / game_mode %d for this match; "
             ... "the map will be reloaded so the engine applies it.", wantedMode);
}
