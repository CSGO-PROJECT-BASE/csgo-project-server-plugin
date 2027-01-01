/**
 * =============================================================================
 * CS:GO Project — whitelist.sp
 *
 * Who may be on the server and which team they are on: the match whitelist, player
 * tiers (Moderator, Captain, Player), the permanent moderator list, and putting
 * players on their team.
 * =============================================================================
 */

#define MODERATORS_FILE "configs/csgo_project/moderators.cfg"

// ---------------------------------------------------------------------------
// Whitelist & tiers
// ---------------------------------------------------------------------------

/**
 * External integration point #2 (tier assignment).
 *
 * Resolves a client's CS:GO Project tier. Right now this is derived from:
 *  - the permanent moderator whitelist file / SourceMod admin flags,
 *  - the "captain" fields of the loaded match config.
 *
 * UNFINISHED: tiers do not come from a database yet. What is here works for
 * moderators and captains. To take tiers from your own database, only this
 * function has to change.
 */
ContTier GetPlayerTier(int client) {
  if (IsPlayerModerator(client)) {
    return ContTier_Moderator;
  }
  if (IsClientCaptain(client)) {
    return ContTier_Captain;
  }
  return ContTier_Player;  // Default per spec until backend wiring exists.
}

bool IsPlayerModerator(int client) {
  if (client == 0) {
    return true;  // Server console.
  }
  if (!IsValidClient(client) || IsFakeClient(client)) {
    return false;
  }
  // SourceMod admins with map-change rights count as moderators, mirroring
  // get5's admin checks.
  if (CheckCommandAccess(client, "csgop_moderator_override", ADMFLAG_CHANGEMAP)) {
    return true;
  }
  char auth[AUTH_LENGTH];
  return GetAuth(client, auth, sizeof(auth)) && IsAuthModerator(auth);
}

bool IsAuthModerator(const char[] steam64) {
  return g_ModeratorAuths.FindString(steam64) != -1;
}

bool IsClientCaptain(int client) {
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return false;
  }
  return StrEqual(auth, g_TeamCaptainAuths[TEAM1]) || StrEqual(auth, g_TeamCaptainAuths[TEAM2]);
}

bool IsClientCaptainOfTeam(int client, ContTeam team) {
  if (team != ContTeam_1 && team != ContTeam_2) {
    return false;
  }
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return false;
  }
  return StrEqual(auth, g_TeamCaptainAuths[view_as<int>(team)]);
}

/**
 * Returns which match team a whitelisted SteamID64 belongs to.
 */
ContTeam GetAuthMatchTeam(const char[] steam64) {
  if (g_GameState == ContState_None) {
    return ContTeam_None;
  }
  if (g_TeamAuths[TEAM1].FindString(steam64) != -1) {
    return ContTeam_1;
  }
  if (g_TeamAuths[TEAM2].FindString(steam64) != -1) {
    return ContTeam_2;
  }
  if (g_SpectatorAuths.FindString(steam64) != -1 || IsAuthModerator(steam64)) {
    return ContTeam_Spec;
  }
  return ContTeam_None;
}

ContTeam GetClientMatchTeam(int client) {
  char auth[AUTH_LENGTH];
  if (!GetAuth(client, auth, sizeof(auth))) {
    return ContTeam_None;
  }
  return GetAuthMatchTeam(auth);
}

/**
 * Returns the ContTeam currently playing the given CS side.
 */
ContTeam CSTeamToMatchTeam(int csTeam) {
  if (csTeam == g_TeamSide[TEAM1]) {
    return ContTeam_1;
  }
  if (csTeam == g_TeamSide[TEAM2]) {
    return ContTeam_2;
  }
  return ContTeam_None;
}

// ---------------------------------------------------------------------------
// The side a team really stands on (review round 3, 22 Dec 2026)
//
// Event_SideSwap (roundevents.sp) swaps g_TeamSide when the half-time break
// starts, but the game moves the players only when the break ends. Until then
// anything placing or checking a PERSON must use Sides_Real, never g_TeamSide.
// Scores and results keep using g_TeamSide as before.
// ---------------------------------------------------------------------------
static bool g_SideSwapPending = false;

/** Called by Event_SideSwap right after it swapped g_TeamSide at a half time. */
void Sides_OnHalftimeSwap() {
  g_SideSwapPending = true;
}

void Sides_Reset() {
  g_SideSwapPending = false;
}

/** True while the side record is swapped but the game has not moved the players yet. */
bool Sides_SwapPending() {
  if (!g_SideSwapPending) {
    return false;
  }
  Sides_Real(TEAM1);  // ends the wait once the game has moved everyone
  return g_SideSwapPending;
}

/** The CS side (CS_TEAM_T or CS_TEAM_CT) the match team teamIndex (TEAM1 or TEAM2) stands on now. */
int Sides_Real(int teamIndex) {
  if (!g_SideSwapPending) {
    return g_TeamSide[teamIndex];
  }
  int agree = 0, disagree = 0;
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsValidClient(i) || IsFakeClient(i)) {
      continue;
    }
    if (HasEntProp(i, Prop_Send, "m_iCoachingTeam") && GetEntProp(i, Prop_Send, "m_iCoachingTeam") != 0) {
      continue;  // a coach is not a player
    }
    int cs = GetClientTeam(i);
    if (cs != CS_TEAM_T && cs != CS_TEAM_CT) {
      continue;
    }
    ContTeam team = GetClientMatchTeam(i);
    if (team != ContTeam_1 && team != ContTeam_2) {
      continue;
    }
    if (cs == g_TeamSide[view_as<int>(team)]) {
      agree++;
    } else {
      disagree++;
    }
  }
  bool halftimePhase = GameRules_GetProp("m_gamePhase") == 4;  // GAMEPHASE_HALFTIME
  bool done;
  int side = CoachRule_RealSide(g_TeamSide[teamIndex], agree, disagree, halftimePhase, done);
  if (done) {
    g_SideSwapPending = false;
  }
  return side;
}

/**
 * Places a connected client onto the correct CS side for their match team.
 * Moderators and match spectators go to spectate.
 */
void CheckClientTeam(int client) {
  if (!IsValidClient(client) || g_GameState == ContState_None) {
    return;
  }
  ContTeam team = GetClientMatchTeam(client);
  int csTeam;
  if ((team == ContTeam_1 || team == ContTeam_2) && SpecHold_IsHeld(client)) {
    // An admin put this player in spectate (csgop_holdspec, teamlock.sp).
    csTeam = CS_TEAM_SPECTATOR;
  } else if ((team == ContTeam_1 || team == ContTeam_2) && Coach_IsRemembered(client)) {
    // A coach goes back to coaching their own team, never onto it as a
    // sixth player (coach.sp).
    Coach_PutBack(client, Sides_Real(view_as<int>(team)));
    return;
  } else if (team == ContTeam_1 || team == ContTeam_2) {
    csTeam = Sides_Real(view_as<int>(team));  // the old side during the half-time break
  } else {
    csTeam = CS_TEAM_SPECTATOR;
  }
  if (GetClientTeam(client) != csTeam) {
    ChangeClientTeam(client, csTeam);
  }
}

void EnforceWhitelistOnConnectedPlayers() {
  for (int i = 1; i <= MaxClients; i++) {
    if (!IsAuthedPlayer(i)) {
      continue;
    }
    char auth[AUTH_LENGTH];
    if (!GetAuth(i, auth, sizeof(auth))) {
      continue;
    }
    if (GetAuthMatchTeam(auth) == ContTeam_None && !IsAuthModerator(auth)) {
      KickClientOffWhitelist(i, "You are not part of this match");
    }
  }
}

/**
 * Clears the per-match player whitelist. Called once the match concluded and
 * every non-moderator player has left the server (Section 2 requirement).
 * The permanent moderator whitelist is intentionally NOT touched.
 */
void ClearMatchWhitelist() {
  Sides_Reset();
  Coach_OnMatchReset();
  SpecHold_OnMatchReset();
  g_TeamAuths[TEAM1].Clear();
  g_TeamAuths[TEAM2].Clear();
  g_SpectatorAuths.Clear();
  g_TeamCaptainAuths[TEAM1][0] = '\0';
  g_TeamCaptainAuths[TEAM2][0] = '\0';
}

/**
 * Loads the permanent moderator whitelist from
 * addons/sourcemod/configs/csgo_project/moderators.cfg (one SteamID per
 * line, any format). Moderators may always join, forever, into spectator.
 */
void LoadModeratorsFile() {
  LoadSteamIdListFile(MODERATORS_FILE, g_ModeratorAuths, "permanent moderator");
}
